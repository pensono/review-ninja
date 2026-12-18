import AppKit
import Foundation
import WebKit

struct RenderedMermaid {
    let image: NSImage
    let svg: Data
    let dataURL: String
}

enum MermaidCacheEntry {
    case rendered(RenderedMermaid)
    case failed
}

/// Text attachment holding a rendered Mermaid diagram along with its SVG file wrapper,
/// so text selection runs seamlessly through the diagram and copying carries the SVG image.
final class MermaidAttachment: NSTextAttachment {
    let diagram: RenderedMermaid
    let source: String

    init(diagram: RenderedMermaid, source: String, cardSize: CGSize, imageSize: CGSize) {
        self.diagram = diagram
        self.source = source
        super.init(data: diagram.svg, ofType: "public.svg-image")
        let wrapper = FileWrapper(regularFileWithContents: diagram.svg)
        wrapper.preferredFilename = "diagram.svg"
        self.fileWrapper = wrapper
        self.attachmentCell = MermaidAttachmentCell(image: diagram.image, cardSize: cardSize, imageSize: imageSize)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

private final class MermaidAttachmentCell: NSTextAttachmentCell {
    private let renderedImage: NSImage
    private let cardSize: CGSize
    private let imageSize: CGSize

    init(image: NSImage, cardSize: CGSize, imageSize: CGSize) {
        self.renderedImage = image
        self.cardSize = cardSize
        self.imageSize = imageSize
        super.init(imageCell: image)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func cellSize() -> NSSize {
        cardSize
    }

    override func cellBaselineOffset() -> NSPoint {
        .zero
    }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?) {
        NSGraphicsContext.saveGraphicsState()

        let cardRect = cellFrame.insetBy(dx: 0.25, dy: 0.25)
        let cardPath = NSBezierPath(roundedRect: cardRect, xRadius: 8, yRadius: 8)
        NSColor.labelColor.withAlphaComponent(0.03).setFill()
        cardPath.fill()
        NSColor.labelColor.withAlphaComponent(0.1).setStroke()
        cardPath.lineWidth = 0.5
        cardPath.stroke()

        let imageRect = NSRect(
            x: cellFrame.midX - imageSize.width / 2,
            y: cellFrame.midY - imageSize.height / 2,
            width: imageSize.width,
            height: imageSize.height
        ).integral
        NSGraphicsContext.current?.imageInterpolation = .high
        renderedImage.draw(
            in: imageRect,
            from: .zero,
            operation: .sourceOver,
            fraction: 1.0,
            respectFlipped: true,
            hints: nil
        )

        NSGraphicsContext.restoreGraphicsState()
    }

    override func highlight(_ flag: Bool, withFrame cellFrame: NSRect, in controlView: NSView?) {
        draw(withFrame: cellFrame, in: controlView)
        guard flag else { return }
        NSGraphicsContext.saveGraphicsState()
        NSColor.selectedTextBackgroundColor.withAlphaComponent(0.35).setFill()
        NSBezierPath(roundedRect: cellFrame.insetBy(dx: 0.25, dy: 0.25), xRadius: 8, yRadius: 8).fill()
        NSGraphicsContext.restoreGraphicsState()
    }
}

/// Renders Mermaid diagram source to crisp Retina `NSImage` + standalone SVG XML using a single
/// shared offscreen `WKWebView` loaded with the bundled `mermaid.min.js`.
@MainActor
final class MermaidRenderer: NSObject, WKNavigationDelegate {
    static let shared = MermaidRenderer()

    enum RenderError: Error {
        case bundleMissing
        case renderFailed(String)
    }

    private static let maxCachedEntries = 250
    private static let idleTeardownDelay: Duration = .seconds(15)

    private struct CacheRecord {
        let entry: MermaidCacheEntry
        var tick: UInt64
    }

    private var cache: [String: CacheRecord] = [:]
    private var accessTick: UInt64 = 0

    private var window: NSWindow?
    private var webView: WKWebView?
    private var surfaceSize: CGSize = .zero
    private var ready = false
    private var loadContinuations: [CheckedContinuation<Void, Error>] = []
    private var lastTask: Task<Void, Never>?
    private var activeRenders = 0
    private var idleTeardownTask: Task<Void, Never>?

    private override init() {
        super.init()
    }

    private func cacheKey(source: String, dark: Bool) -> String {
        "\(dark ? "d" : "l")\0\(source)"
    }

    func entry(source: String, dark: Bool) -> MermaidCacheEntry? {
        let key = cacheKey(source: source, dark: dark)
        guard var record = cache[key] else { return nil }
        accessTick &+= 1
        record.tick = accessTick
        cache[key] = record
        return record.entry
    }

    private func store(_ entry: MermaidCacheEntry, forKey key: String) {
        accessTick &+= 1
        cache[key] = CacheRecord(entry: entry, tick: accessTick)
        if cache.count > Self.maxCachedEntries {
            let overflow = cache.count - Self.maxCachedEntries
            for (evictKey, _) in cache.sorted(by: { $0.value.tick < $1.value.tick }).prefix(overflow) {
                cache.removeValue(forKey: evictKey)
            }
        }
    }

    func render(sources: [String], dark: Bool) async {
        for source in sources {
            _ = await render(source: source, dark: dark)
        }
    }

    @discardableResult
    func render(source: String, dark: Bool) async -> MermaidCacheEntry {
        let key = cacheKey(source: source, dark: dark)
        if let hit = entry(source: source, dark: dark) { return hit }

        idleTeardownTask?.cancel()
        idleTeardownTask = nil
        activeRenders += 1

        // Serialize renders because the shared WKWebView mutates global Mermaid config and `#stage`.
        let previous = lastTask
        let work = Task<MermaidCacheEntry, Never> { @MainActor in
            defer {
                self.activeRenders -= 1
                self.scheduleIdleTeardownIfNeeded()
            }
            await previous?.value
            if let hit = self.entry(source: source, dark: dark) { return hit }
            do {
                let diagram = try await self.performRender(source: source, dark: dark)
                let entry = MermaidCacheEntry.rendered(diagram)
                self.store(entry, forKey: key)
                return entry
            } catch {
                let entry = MermaidCacheEntry.failed
                self.store(entry, forKey: key)
                return entry
            }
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
        if webView == nil {
            try setupWebView()
        }
        if ready, let webView { return webView }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            loadContinuations.append(continuation)
        }
        guard let webView else { throw RenderError.bundleMissing }
        return webView
    }

    private func locateMermaidScript() -> URL? {
        if let url = Bundle.main.url(forResource: "mermaid.min", withExtension: "js") {
            return url
        }
        // Fallback when running unbundled during local development (`swift run`).
        var dir = Bundle.main.bundleURL
        for _ in 0..<6 {
            let candidate = dir.appendingPathComponent("Resources/mermaid.min.js")
            if FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
            dir.deleteLastPathComponent()
        }
        return nil
    }

    private func setupWebView() throws {
        guard let scriptURL = locateMermaidScript(),
              let scriptSource = try? String(contentsOf: scriptURL, encoding: .utf8)
        else {
            throw RenderError.bundleMissing
        }

        let userController = WKUserContentController()
        let userScript = WKUserScript(
            source: scriptSource,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        )
        userController.addUserScript(userScript)

        let config = WKWebViewConfiguration()
        config.userContentController = userController
        config.websiteDataStore = .nonPersistent()

        let initialRect = NSRect(x: 0, y: 0, width: 900, height: 600)
        let webView = WKWebView(frame: initialRect, configuration: config)
        webView.navigationDelegate = self
        webView.setValue(false, forKey: "drawsBackground")

        // Host in an invisible offscreen window so WebKit always has a real backing store for snapshots.
        let window = NSWindow(
            contentRect: NSRect(x: -16000, y: -16000, width: 900, height: 600),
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
        self.surfaceSize = initialRect.size

        let html = """
        <!doctype html>
        <html>
        <head>
        <meta charset="utf-8">
        <style>
          html, body {
            margin: 0;
            padding: 0;
            background: transparent;
            overflow: hidden;
            font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", system-ui, sans-serif;
          }
          #stage {
            display: inline-block;
            padding: 4px;
            margin: 0;
            background: transparent;
          }
          #stage svg {
            display: block;
          }
        </style>
        </head>
        <body>
        <div id="stage"></div>
        <script>
          window.__rnCounter = 0;
          window.__rnRenderMermaid = async function(source, dark) {
            const fontFamily = '-apple-system, BlinkMacSystemFont, "SF Pro Text", system-ui, sans-serif';
            const themeVariables = dark ? {
              darkMode: true,
              background: '#212124',
              primaryColor: '#2c2c30',
              primaryTextColor: '#f2f2f4',
              primaryBorderColor: '#4c4c54',
              secondaryColor: '#27272b',
              secondaryTextColor: '#f2f2f4',
              secondaryBorderColor: '#44444c',
              tertiaryColor: '#1c1c1f',
              tertiaryTextColor: '#f2f2f4',
              tertiaryBorderColor: '#3e3e46',
              lineColor: '#a4a4ad',
              textColor: '#f2f2f4',
              mainBkg: '#2c2c30',
              nodeBorder: '#4c4c54',
              clusterBkg: '#27272b',
              clusterBorder: '#44444c',
              titleColor: '#f2f2f4',
              edgeLabelBackground: '#212124',
              actorBkg: '#2c2c30',
              actorBorder: '#4c4c54',
              actorTextColor: '#f2f2f4',
              actorLineColor: '#6c6c75',
              signalColor: '#a4a4ad',
              signalTextColor: '#f2f2f4',
              labelBoxBkgColor: '#27272b',
              labelBoxBorderColor: '#44444c',
              labelTextColor: '#f2f2f4',
              noteBkgColor: '#2f2a1d',
              noteBorderColor: '#66562a',
              noteTextColor: '#f2f2f4',
              activationBkgColor: '#343b48',
              activationBorderColor: '#4c9aff',
              fontFamily,
              fontSize: '13px',
            } : {
              darkMode: false,
              background: '#f7f7f8',
              primaryColor: '#ffffff',
              primaryTextColor: '#1d1d1f',
              primaryBorderColor: '#c8c8d0',
              secondaryColor: '#efeff1',
              secondaryTextColor: '#1d1d1f',
              secondaryBorderColor: '#d0d0d8',
              tertiaryColor: '#f7f7f8',
              tertiaryTextColor: '#1d1d1f',
              tertiaryBorderColor: '#d6d6de',
              lineColor: '#62626a',
              textColor: '#1d1d1f',
              mainBkg: '#ffffff',
              nodeBorder: '#c8c8d0',
              clusterBkg: '#efeff1',
              clusterBorder: '#d0d0d8',
              titleColor: '#1d1d1f',
              edgeLabelBackground: '#f7f7f8',
              actorBkg: '#ffffff',
              actorBorder: '#c8c8d0',
              actorTextColor: '#1d1d1f',
              actorLineColor: '#9a9aa2',
              signalColor: '#62626a',
              signalTextColor: '#1d1d1f',
              labelBoxBkgColor: '#efeff1',
              labelBoxBorderColor: '#d0d0d8',
              labelTextColor: '#1d1d1f',
              noteBkgColor: '#fff8c5',
              noteBorderColor: '#d4a72c',
              noteTextColor: '#1d1d1f',
              activationBkgColor: '#e8f1ff',
              activationBorderColor: '#0a6cff',
              fontFamily,
              fontSize: '13px',
            };

            window.mermaid.initialize({
              startOnLoad: false,
              securityLevel: 'strict',
              suppressErrorRendering: true,
              theme: 'base',
              fontFamily,
              themeVariables,
            });

            const id = 'rn_m_' + (++window.__rnCounter);
            const stage = document.getElementById('stage');
            try {
              const { svg } = await window.mermaid.render(id, source);
              stage.innerHTML = svg;
              const el = stage.querySelector('svg');
              if (!el) throw new Error('Mermaid produced no SVG');

              const vb = el.viewBox && el.viewBox.baseVal;
              const rect = el.getBoundingClientRect();
              let w = Math.ceil((vb && vb.width > 0 ? vb.width : rect.width) || 300);
              let h = Math.ceil((vb && vb.height > 0 ? vb.height : rect.height) || 150);

              const maxDim = 2200;
              if (w > maxDim || h > maxDim) {
                const scale = Math.min(maxDim / w, maxDim / h);
                w = Math.max(1, Math.ceil(w * scale));
                h = Math.max(1, Math.ceil(h * scale));
              }

              el.setAttribute('xmlns', 'http://www.w3.org/2000/svg');
              if (!el.getAttribute('xmlns:xlink')) {
                el.setAttribute('xmlns:xlink', 'http://www.w3.org/1999/xlink');
              }
              el.style.maxWidth = 'none';
              el.setAttribute('width', String(w));
              el.setAttribute('height', String(h));

              const xml = new XMLSerializer().serializeToString(el);
              return { width: w + 8, height: h + 8, svg: xml, dataURL: 'data:image/svg+xml;charset=utf-8,' + encodeURIComponent(xml) };
            } finally {
              const errEl = document.getElementById('d' + id);
              if (errEl) errEl.remove();
            }
          };
        </script>
        </body>
        </html>
        """
        webView.loadHTMLString(html, baseURL: nil)
    }

    private func performRender(source: String, dark: Bool) async throws -> RenderedMermaid {
        let webView = try await ensureLoaded()

        // Ensure a generous viewport while Mermaid measures text boxes.
        ensureSurfaceFits(CGSize(width: 1200, height: 800))

        let result = try await webView.callAsyncJavaScript(
            "return await window.__rnRenderMermaid(source, dark);",
            arguments: ["source": source, "dark": dark],
            in: nil,
            contentWorld: .page
        )

        guard let dict = result as? [String: Any],
              let width = (dict["width"] as? NSNumber)?.doubleValue,
              let height = (dict["height"] as? NSNumber)?.doubleValue,
              let svgString = dict["svg"] as? String,
              let dataURL = dict["dataURL"] as? String,
              width > 0, height > 0
        else {
            throw RenderError.renderFailed("Invalid diagram dimensions")
        }

        let size = CGSize(width: ceil(width), height: ceil(height))
        if ensureSurfaceFits(size) {
            window?.layoutIfNeeded()
            webView.layoutSubtreeIfNeeded()
            _ = try? await webView.callAsyncJavaScript(
                "return document.getElementById('stage')?.getBoundingClientRect().height || 0;",
                in: nil,
                contentWorld: .page
            )
        }

        // Note: do NOT await requestAnimationFrame here — WebKit pauses rAF in invisible offscreen windows.
        // `afterScreenUpdates = true` flushes WebKit's layout and paint synchronously for the snapshot.
        // Offscreen windows sit off-display at 1x backing scale; scale `snapshotWidth` so Retina displays stay sharp.
        let backingScale = max(NSScreen.main?.backingScaleFactor ?? 2, 1)
        let windowScale = max(window?.backingScaleFactor ?? 1, 1)
        let snapshotWidth = min(max(ceil(size.width * backingScale) / windowScale, 1), 4096)

        let snapConfig = WKSnapshotConfiguration()
        snapConfig.rect = CGRect(origin: .zero, size: size)
        snapConfig.snapshotWidth = NSNumber(value: Double(snapshotWidth))
        snapConfig.afterScreenUpdates = true

        let image = try await webView.takeSnapshot(configuration: snapConfig)
        image.size = size
        return RenderedMermaid(image: image, svg: Data(svgString.utf8), dataURL: dataURL)
    }

    @discardableResult
    private func ensureSurfaceFits(_ needed: CGSize) -> Bool {
        let target = CGSize(
            width: max(surfaceSize.width, needed.width, 1),
            height: max(surfaceSize.height, needed.height, 1)
        )
        guard target != surfaceSize else { return false }
        let frame = NSRect(origin: NSPoint(x: -16000, y: -16000), size: target)
        window?.setFrame(frame, display: false)
        webView?.frame = NSRect(origin: .zero, size: target)
        surfaceSize = target
        return true
    }

    // MARK: - WKNavigationDelegate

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
        for continuation in continuations {
            continuation.resume()
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        let continuations = loadContinuations
        loadContinuations.removeAll()
        for continuation in continuations {
            continuation.resume(throwing: error)
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let continuations = loadContinuations
        loadContinuations.removeAll()
        for continuation in continuations {
            continuation.resume(throwing: error)
        }
    }
}
