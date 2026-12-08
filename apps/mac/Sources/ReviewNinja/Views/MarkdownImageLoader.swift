import AppKit
import Foundation
import ReviewCore
import WebKit

struct LoadedMarkdownImage {
    let image: NSImage
    let data: Data
    let isSVG: Bool
}

enum MarkdownImageCacheEntry {
    case loaded(LoadedMarkdownImage)
    case failed
}

/// Text attachment for a Markdown image (`![alt](url)` or `<img ...>`), supporting inline badges
/// and width-fitted rounded content images while keeping continuous text selection intact.
final class MarkdownImageAttachment: NSTextAttachment {
    let url: URL
    let linkURL: URL?
    let loaded: LoadedMarkdownImage
    let alt: String
    let isInline: Bool

    init(
        url: URL,
        linkURL: URL? = nil,
        loaded: LoadedMarkdownImage,
        alt: String,
        displaySize: CGSize,
        isInline: Bool,
        baselineOffset: CGFloat
    ) {
        self.url = url
        self.linkURL = linkURL
        self.loaded = loaded
        self.alt = alt
        self.isInline = isInline
        let uti = loaded.isSVG ? "public.svg-image" : "public.png"
        super.init(data: loaded.data, ofType: uti)
        let wrapper = FileWrapper(regularFileWithContents: loaded.data)
        wrapper.preferredFilename = loaded.isSVG ? "image.svg" : (url.lastPathComponent.isEmpty ? "image.png" : url.lastPathComponent)
        self.fileWrapper = wrapper
        self.attachmentCell = MarkdownImageAttachmentCell(
            image: loaded.image,
            displaySize: displaySize,
            isInline: isInline,
            baselineOffset: baselineOffset
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

private final class MarkdownImageAttachmentCell: NSTextAttachmentCell {
    private let renderedImage: NSImage
    private let displaySize: CGSize
    private let isInline: Bool
    private let baseline: CGFloat

    init(image: NSImage, displaySize: CGSize, isInline: Bool, baselineOffset: CGFloat) {
        self.renderedImage = image
        self.displaySize = displaySize
        self.isInline = isInline
        self.baseline = baselineOffset
        super.init(imageCell: image)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func cellSize() -> NSSize {
        displaySize
    }

    override func cellBaselineOffset() -> NSPoint {
        NSPoint(x: 0, y: baseline)
    }

    override func cellFrame(
        for textContainer: NSTextContainer,
        proposedLineFragment lineFrag: NSRect,
        glyphPosition position: NSPoint,
        characterIndex charIndex: Int
    ) -> NSRect {
        var size = displaySize
        if !isInline, lineFrag.width > 0, size.width > lineFrag.width, size.width > 0 {
            let scale = lineFrag.width / size.width
            size = NSSize(width: floor(size.width * scale), height: max(floor(size.height * scale), 1))
        }
        return NSRect(origin: NSPoint(x: 0, y: baseline), size: size)
    }

    private func fittedRect(in cellFrame: NSRect) -> NSRect {
        guard displaySize.width > 0, displaySize.height > 0,
              cellFrame.width > 0, cellFrame.height > 0
        else { return cellFrame }
        let targetAspect = displaySize.width / displaySize.height
        let frameAspect = cellFrame.width / cellFrame.height
        if abs(targetAspect - frameAspect) < 0.01 { return cellFrame }
        if frameAspect < targetAspect {
            let height = max(floor(cellFrame.width / targetAspect), 1)
            return NSRect(x: cellFrame.minX, y: cellFrame.minY, width: cellFrame.width, height: height)
        }
        let width = max(floor(cellFrame.height * targetAspect), 1)
        return NSRect(x: cellFrame.minX, y: cellFrame.minY, width: width, height: cellFrame.height)
    }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?) {
        let drawFrame = fittedRect(in: cellFrame)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current?.imageInterpolation = .high

        if isInline {
            renderedImage.draw(
                in: drawFrame,
                from: .zero,
                operation: .sourceOver,
                fraction: 1.0,
                respectFlipped: true,
                hints: nil
            )
        } else {
            let clip = NSBezierPath(roundedRect: drawFrame, xRadius: 6, yRadius: 6)
            clip.addClip()
            renderedImage.draw(
                in: drawFrame,
                from: .zero,
                operation: .sourceOver,
                fraction: 1.0,
                respectFlipped: true,
                hints: nil
            )
            let border = NSBezierPath(roundedRect: drawFrame.insetBy(dx: 0.25, dy: 0.25), xRadius: 6, yRadius: 6)
            NSColor.labelColor.withAlphaComponent(0.1).setStroke()
            border.lineWidth = 0.5
            border.stroke()
        }

        NSGraphicsContext.restoreGraphicsState()
    }

    override func highlight(_ flag: Bool, withFrame cellFrame: NSRect, in controlView: NSView?) {
        draw(withFrame: cellFrame, in: controlView)
        guard flag else { return }
        let drawFrame = fittedRect(in: cellFrame)
        NSGraphicsContext.saveGraphicsState()
        NSColor.selectedTextBackgroundColor.withAlphaComponent(0.35).setFill()
        let radius: CGFloat = isInline ? 3 : 6
        NSBezierPath(roundedRect: drawFrame, xRadius: radius, yRadius: radius).fill()
        NSGraphicsContext.restoreGraphicsState()
    }
}

/// Downloads and caches remote Markdown images (including SVG badges via an offscreen WebView).
@MainActor
final class MarkdownImageLoader {
    static let shared = MarkdownImageLoader()

    private static let maxBytes = 15 * 1024 * 1024
    private static let maxCachedEntries = 1000
    private static let maxCachedBytes = 128 * 1024 * 1024

    private struct CacheRecord {
        let entry: MarkdownImageCacheEntry
        let bytes: Int
        var tick: UInt64
    }

    private var cache: [String: CacheRecord] = [:]
    private var cachedBytes = 0
    private var accessTick: UInt64 = 0

    private var inFlight: [String: Task<MarkdownImageCacheEntry, Never>] = [:]
    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 20
        return URLSession(configuration: config)
    }()

    private init() {}

    func entry(for url: URL) -> MarkdownImageCacheEntry? {
        let key = url.absoluteString
        guard var record = cache[key] else { return nil }
        accessTick &+= 1
        record.tick = accessTick
        cache[key] = record
        return record.entry
    }

    private func store(_ entry: MarkdownImageCacheEntry, forKey key: String) {
        let bytes: Int
        switch entry {
        case .loaded(let loaded):
            let pixelBytes = Int(ceil(loaded.image.size.width * loaded.image.size.height)) * 4
            bytes = max(loaded.data.count, pixelBytes, 1024)
        case .failed:
            bytes = 256
        }
        if let existing = cache.removeValue(forKey: key) {
            cachedBytes -= existing.bytes
        }
        accessTick &+= 1
        cache[key] = CacheRecord(entry: entry, bytes: bytes, tick: accessTick)
        cachedBytes += bytes
        evictIfNeeded()
    }

    private func evictIfNeeded() {
        guard cache.count > Self.maxCachedEntries || cachedBytes > Self.maxCachedBytes else { return }
        let ordered = cache.sorted { $0.value.tick < $1.value.tick }
        for (key, record) in ordered {
            guard cache.count > Self.maxCachedEntries || cachedBytes > Self.maxCachedBytes else { break }
            cache.removeValue(forKey: key)
            cachedBytes -= record.bytes
        }
    }

    func load(urls: [URL]) async {
        var unique: [URL] = []
        var seen = Set<String>()
        for url in urls where seen.insert(url.absoluteString).inserted {
            unique.append(url)
        }
        await withTaskGroup(of: Void.self) { group in
            for url in unique {
                group.addTask { @MainActor in
                    _ = await self.load(url: url)
                }
            }
        }
    }

    @discardableResult
    func load(url: URL) async -> MarkdownImageCacheEntry {
        let key = url.absoluteString
        if let hit = entry(for: url) { return hit }
        if let existing = inFlight[key] { return await existing.value }

        let task = Task<MarkdownImageCacheEntry, Never> { @MainActor in
            let entry = await self.fetch(url: url)
            self.store(entry, forKey: key)
            self.inFlight[key] = nil
            return entry
        }
        inFlight[key] = task
        return await task.value
    }

    /// Rasterizes raw SVG bytes at a specific target pixel width (for crisp full-size/zoomed lightbox rendering).
    func rasterizeSVG(_ data: Data, targetPixelWidth: CGFloat) async -> NSImage? {
        await SVGRasterizer.shared.rasterize(data, targetPixelWidth: targetPixelWidth)
    }

    private func fetch(url: URL) async -> MarkdownImageCacheEntry {
        let resolved = MarkdownImageMap.shared.resolvedURL(for: url)
        guard let scheme = resolved.scheme?.lowercased(), scheme == "https" || scheme == "http" else {
            return .failed
        }

        var request = URLRequest(url: resolved)
        request.setValue("image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  !data.isEmpty, data.count <= Self.maxBytes
            else {
                return .failed
            }

            let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
            if Self.looksLikeSVG(data: data, contentType: contentType, url: resolved) {
                if let image = await SVGRasterizer.shared.rasterize(data) {
                    return .loaded(LoadedMarkdownImage(image: image, data: data, isSVG: true))
                }
                return .failed
            }

            guard let image = NSImage(data: data), image.size.width > 0, image.size.height > 0 else {
                return .failed
            }
            return .loaded(LoadedMarkdownImage(image: image, data: data, isSVG: false))
        } catch {
            return .failed
        }
    }

    private static func looksLikeSVG(data: Data, contentType: String, url: URL) -> Bool {
        if contentType.contains("image/svg") { return true }
        let prefix = String(decoding: data.prefix(512), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if prefix.hasPrefix("<svg") { return true }
        if prefix.hasPrefix("<?xml") && prefix.localizedCaseInsensitiveContains("<svg") { return true }
        return url.pathExtension.lowercased() == "svg" && prefix.localizedCaseInsensitiveContains("<svg")
    }
}

/// Lightweight offscreen WebKit rasterizer for remote SVG badges and images (no external loads or scripts).
@MainActor
private final class SVGRasterizer: NSObject, WKNavigationDelegate {
    static let shared = SVGRasterizer()

    private static let idleTeardownDelay: Duration = .seconds(15)
    private static let maxCachedSVGs = 500
    private static let initialSize = CGSize(width: 800, height: 600)

    private struct CachedSVG {
        let image: NSImage
        var tick: UInt64
    }

    private var window: NSWindow?
    private var webView: WKWebView?
    private var surfaceSize: CGSize = .zero
    private var ready = false
    private var loadContinuations: [CheckedContinuation<Void, Error>] = []
    private var lastTask: Task<Void, Never>?
    private var activeRenders = 0
    private var idleTeardownTask: Task<Void, Never>?
    private var svgCache: [String: CachedSVG] = [:]
    private var svgTick: UInt64 = 0

    private override init() {
        super.init()
    }

    func rasterize(_ data: Data, targetPixelWidth: CGFloat? = nil) async -> NSImage? {
        let svg = String(decoding: data, as: UTF8.self)
        let quantizedWidth = targetPixelWidth.map { Int(min(max(($0 / 64).rounded(.up) * 64, 64), 4096)) }
        let cacheKey = quantizedWidth.map { "\($0)\0\(svg)" } ?? svg
        if var hit = svgCache[cacheKey] {
            svgTick &+= 1
            hit.tick = svgTick
            svgCache[cacheKey] = hit
            return hit.image
        }

        idleTeardownTask?.cancel()
        idleTeardownTask = nil
        activeRenders += 1

        let previous = lastTask
        let work = Task<NSImage?, Never> { @MainActor in
            defer {
                self.activeRenders -= 1
                self.scheduleIdleTeardownIfNeeded()
            }
            await previous?.value
            if var hit = self.svgCache[cacheKey] {
                self.svgTick &+= 1
                hit.tick = self.svgTick
                self.svgCache[cacheKey] = hit
                return hit.image
            }
            guard let image = try? await self.performRasterize(svg, targetPixelWidth: quantizedWidth.map(CGFloat.init))
            else { return nil }
            self.svgTick &+= 1
            self.svgCache[cacheKey] = CachedSVG(image: image, tick: self.svgTick)
            if self.svgCache.count > Self.maxCachedSVGs {
                let overflow = self.svgCache.count - Self.maxCachedSVGs
                for (key, _) in self.svgCache.sorted(by: { $0.value.tick < $1.value.tick }).prefix(overflow) {
                    self.svgCache.removeValue(forKey: key)
                }
            }
            return image
        }
        lastTask = Task { _ = await work.value }
        return await work.value
    }

    private func scheduleIdleTeardownIfNeeded() {
        guard activeRenders == 0 else { return }
        idleTeardownTask?.cancel()
        idleTeardownTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.idleTeardownDelay)
            guard !Task.isCancelled else { return }
            self?.teardownWebView()
        }
    }

    private func teardownWebView() {
        guard activeRenders == 0, loadContinuations.isEmpty else { return }
        webView?.navigationDelegate = nil
        webView?.stopLoading()
        window?.contentView = nil
        window?.close()
        webView = nil
        window = nil
        ready = false
        surfaceSize = .zero
    }

    private func ensureLoaded() async throws -> WKWebView {
        if ready, let webView { return webView }
        if webView == nil { setupWebView() }
        if ready, let webView { return webView }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            loadContinuations.append(continuation)
        }
        guard let webView else { throw URLError(.cannotDecodeContentData) }
        return webView
    }

    private func setupWebView() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()

        let webView = WKWebView(frame: NSRect(origin: .zero, size: Self.initialSize), configuration: config)
        webView.navigationDelegate = self
        webView.setValue(false, forKey: "drawsBackground")

        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -16000, y: -16000), size: Self.initialSize),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isOpaque = false
        window.backgroundColor = .clear
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.ignoresCycle, .stationary, .transient]
        window.contentView = webView
        window.orderBack(nil)

        self.window = window
        self.webView = webView
        self.surfaceSize = Self.initialSize

        let html = """
        <!doctype html>
        <html>
        <head>
        <meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:; script-src 'unsafe-inline';">
        <style>
          html, body { margin: 0; padding: 0; background: transparent; overflow: hidden; }
          #stage { display: inline-block; background: transparent; }
          #stage svg { display: block; }
        </style>
        </head>
        <body>
        <div id="stage"></div>
        <script>
          window.__rnRenderSVG = function(raw) {
            const parser = new DOMParser();
            const doc = parser.parseFromString(raw, 'image/svg+xml');
            const svg = doc.querySelector('svg');
            if (!svg) return null;
            // Strip any scripts or event handlers before inserting.
            svg.querySelectorAll('script, foreignObject').forEach(el => {
              if (el.tagName.toLowerCase() === 'script') el.remove();
            });
            for (const node of [svg, ...svg.querySelectorAll('*')]) {
              for (const attr of [...node.attributes]) {
                if (attr.name.toLowerCase().startsWith('on')) node.removeAttribute(attr.name);
              }
            }
            const stage = document.getElementById('stage');
            stage.innerHTML = '';
            const imported = document.importNode(svg, true);
            stage.appendChild(imported);

            const vb = imported.viewBox && imported.viewBox.baseVal;
            const rect = imported.getBoundingClientRect();
            const attrW = parseFloat(imported.getAttribute('width') || '');
            const attrH = parseFloat(imported.getAttribute('height') || '');
            let w = (Number.isFinite(attrW) && attrW > 0 && !String(imported.getAttribute('width')).includes('%'))
              ? attrW : ((vb && vb.width > 0) ? vb.width : rect.width);
            let h = (Number.isFinite(attrH) && attrH > 0 && !String(imported.getAttribute('height')).includes('%'))
              ? attrH : ((vb && vb.height > 0) ? vb.height : rect.height);
            if (!w || !h) return null;

            const maxDim = 1600;
            if (w > maxDim || h > maxDim) {
              const s = Math.min(maxDim / w, maxDim / h);
              w = Math.max(1, Math.ceil(w * s));
              h = Math.max(1, Math.ceil(h * s));
            }
            w = Math.ceil(w);
            h = Math.ceil(h);
            imported.setAttribute('width', String(w));
            imported.setAttribute('height', String(h));
            return { width: w, height: h };
          };
        </script>
        </body>
        </html>
        """
        webView.loadHTMLString(html, baseURL: nil)
    }

    private func performRasterize(_ svg: String, targetPixelWidth: CGFloat? = nil) async throws -> NSImage? {
        let webView = try await ensureLoaded()
        ensureSurfaceFits(Self.initialSize)

        let result = try await webView.callAsyncJavaScript(
            "return window.__rnRenderSVG(raw);",
            arguments: ["raw": svg],
            in: nil,
            contentWorld: .page
        )
        guard let dict = result as? [String: Any],
              let width = (dict["width"] as? NSNumber)?.doubleValue,
              let height = (dict["height"] as? NSNumber)?.doubleValue,
              width > 0, height > 0
        else { return nil }

        let size = CGSize(width: ceil(width), height: ceil(height))
        ensureSurfaceFits(size)

        // Offscreen windows sit off-display at 1x backing scale; scale `snapshotWidth` so Retina displays stay sharp.
        let backingScale = max(NSScreen.main?.backingScaleFactor ?? 2, 1)
        let windowScale = max(window?.backingScaleFactor ?? 1, 1)
        let desiredPixels = targetPixelWidth ?? ceil(size.width * backingScale)
        let snapshotWidth = min(max(desiredPixels / windowScale, 1), 4096)

        let snap = WKSnapshotConfiguration()
        snap.rect = CGRect(origin: .zero, size: size)
        snap.snapshotWidth = NSNumber(value: Double(snapshotWidth))
        snap.afterScreenUpdates = true

        let image = try await webView.takeSnapshot(configuration: snap)
        image.size = size
        return image
    }

    private func ensureSurfaceFits(_ needed: CGSize) {
        let target = CGSize(
            width: max(surfaceSize.width, needed.width, 1),
            height: max(surfaceSize.height, needed.height, 1)
        )
        guard target != surfaceSize else { return }
        let frame = NSRect(origin: NSPoint(x: -16000, y: -16000), size: target)
        window?.setFrame(frame, display: false)
        webView?.frame = NSRect(origin: .zero, size: target)
        surfaceSize = target
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        let url = navigationAction.request.url?.absoluteString
        if url == nil || url == "about:blank" {
            decisionHandler(.allow)
        } else {
            decisionHandler(.cancel)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        ready = true
        let continuations = loadContinuations
        loadContinuations.removeAll()
        for c in continuations { c.resume() }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        let continuations = loadContinuations
        loadContinuations.removeAll()
        for c in continuations { c.resume(throwing: error) }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let continuations = loadContinuations
        loadContinuations.removeAll()
        for c in continuations { c.resume(throwing: error) }
    }
}
