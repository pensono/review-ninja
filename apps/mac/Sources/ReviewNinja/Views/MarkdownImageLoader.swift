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

private final class ImageCacheBox {
    let entry: MarkdownImageCacheEntry
    init(_ entry: MarkdownImageCacheEntry) { self.entry = entry }
}

/// Text attachment for a Markdown image (`![alt](url)` or `<img ...>`), supporting inline badges
/// and width-fitted rounded content images while keeping continuous text selection intact.
final class MarkdownImageAttachment: NSTextAttachment {
    let url: URL
    let loaded: LoadedMarkdownImage
    let alt: String
    let isInline: Bool

    init(
        url: URL,
        loaded: LoadedMarkdownImage,
        alt: String,
        displaySize: CGSize,
        isInline: Bool,
        baselineOffset: CGFloat
    ) {
        self.url = url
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

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current?.imageInterpolation = .high

        if isInline {
            renderedImage.draw(
                in: cellFrame,
                from: .zero,
                operation: .sourceOver,
                fraction: 1.0,
                respectFlipped: true,
                hints: nil
            )
        } else {
            let clip = NSBezierPath(roundedRect: cellFrame, xRadius: 6, yRadius: 6)
            clip.addClip()
            renderedImage.draw(
                in: cellFrame,
                from: .zero,
                operation: .sourceOver,
                fraction: 1.0,
                respectFlipped: true,
                hints: nil
            )
            let border = NSBezierPath(roundedRect: cellFrame.insetBy(dx: 0.25, dy: 0.25), xRadius: 6, yRadius: 6)
            NSColor.labelColor.withAlphaComponent(0.1).setStroke()
            border.lineWidth = 0.5
            border.stroke()
        }

        NSGraphicsContext.restoreGraphicsState()
    }

    override func highlight(_ flag: Bool, withFrame cellFrame: NSRect, in controlView: NSView?) {
        draw(withFrame: cellFrame, in: controlView)
        guard flag else { return }
        NSGraphicsContext.saveGraphicsState()
        NSColor.selectedTextBackgroundColor.withAlphaComponent(0.35).setFill()
        let radius: CGFloat = isInline ? 3 : 6
        NSBezierPath(roundedRect: cellFrame, xRadius: radius, yRadius: radius).fill()
        NSGraphicsContext.restoreGraphicsState()
    }
}

/// Downloads and caches remote Markdown images (including SVG badges via an offscreen WebView).
@MainActor
final class MarkdownImageLoader {
    static let shared = MarkdownImageLoader()

    private static let maxBytes = 15 * 1024 * 1024

    private let cache: NSCache<NSString, ImageCacheBox> = {
        let cache = NSCache<NSString, ImageCacheBox>()
        cache.countLimit = 200
        return cache
    }()

    private var inFlight: [String: Task<MarkdownImageCacheEntry, Never>] = [:]
    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 20
        return URLSession(configuration: config)
    }()

    private init() {}

    func entry(for url: URL) -> MarkdownImageCacheEntry? {
        cache.object(forKey: url.absoluteString as NSString)?.entry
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
        if let hit = cache.object(forKey: key as NSString) { return hit.entry }
        if let existing = inFlight[key] { return await existing.value }

        let task = Task<MarkdownImageCacheEntry, Never> { @MainActor in
            let entry = await self.fetch(url: url)
            self.cache.setObject(ImageCacheBox(entry), forKey: key as NSString)
            self.inFlight[key] = nil
            return entry
        }
        inFlight[key] = task
        return await task.value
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

    private var window: NSWindow?
    private var webView: WKWebView?
    private var ready = false
    private var loadContinuations: [CheckedContinuation<Void, Error>] = []
    private var lastTask: Task<Void, Never>?

    private override init() {
        super.init()
    }

    func rasterize(_ data: Data) async -> NSImage? {
        let svg = String(decoding: data, as: UTF8.self)
        let previous = lastTask
        let work = Task<NSImage?, Never> { @MainActor in
            await previous?.value
            return try? await self.performRasterize(svg)
        }
        lastTask = Task { _ = await work.value }
        return await work.value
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

        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: config)
        webView.navigationDelegate = self
        webView.setValue(false, forKey: "drawsBackground")

        let window = NSWindow(
            contentRect: NSRect(x: -16000, y: -16000, width: 800, height: 600),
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

    private func performRasterize(_ svg: String) async throws -> NSImage? {
        let webView = try await ensureLoaded()
        resizeSurface(to: CGSize(width: 800, height: 600))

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
        resizeSurface(to: size)

        let snap = WKSnapshotConfiguration()
        snap.rect = CGRect(origin: .zero, size: size)
        snap.snapshotWidth = NSNumber(value: Double(size.width))
        snap.afterScreenUpdates = true

        let image = try await webView.takeSnapshot(configuration: snap)
        image.size = size
        return image
    }

    private func resizeSurface(to size: CGSize) {
        let frame = NSRect(x: -16000, y: -16000, width: max(size.width, 1), height: max(size.height, 1))
        window?.setFrame(frame, display: false)
        webView?.frame = NSRect(origin: .zero, size: frame.size)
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
