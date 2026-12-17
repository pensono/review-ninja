import ReviewCore
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// One file downloaded (or currently downloading) from a preview browser tab.
@MainActor
@Observable
final class PreviewDownload: NSObject, Identifiable, WKDownloadDelegate {
    enum State: Equatable {
        case downloading
        case completed(URL)
        case failed(String)
        case cancelled
    }

    let id = UUID()
    private(set) var filename: String
    private(set) var destinationURL: URL?
    private(set) var state: State = .downloading
    private(set) var fractionCompleted: Double = 0
    private(set) var bytesReceived: Int64 = 0
    private(set) var bytesExpected: Int64 = -1
    let startedAt = Date()
    private(set) var finishedAt: Date?

    @ObservationIgnored private var wkDownload: WKDownload?
    @ObservationIgnored private var progressObservations: [NSKeyValueObservation] = []
    @ObservationIgnored private var wasCancelled = false
    @ObservationIgnored private weak var store: PreviewDownloads?

    init(download: WKDownload, store: PreviewDownloads) {
        let initialName = download.originalRequest?.url?.lastPathComponent ?? ""
        self.filename = initialName.isEmpty || initialName == "/"
            ? "Downloading…"
            : PreviewDownloadFilename.sanitize(initialName)
        self.wkDownload = download
        self.store = store
        super.init()
        download.delegate = self
        let progress = download.progress
        progressObservations = [
            progress.observe(\.fractionCompleted, options: [.new]) { [weak self] progress, _ in
                MainActor.assumeIsolated {
                    self?.fractionCompleted = progress.fractionCompleted
                }
            },
            progress.observe(\.completedUnitCount, options: [.new]) { [weak self] progress, _ in
                MainActor.assumeIsolated {
                    self?.bytesReceived = progress.completedUnitCount
                }
            },
            progress.observe(\.totalUnitCount, options: [.new]) { [weak self] progress, _ in
                MainActor.assumeIsolated {
                    self?.bytesExpected = progress.totalUnitCount
                }
            },
        ]
    }

    var fileIcon: NSImage {
        if case .completed(let url) = state, FileManager.default.fileExists(atPath: url.path) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        let ext = PreviewDownloadFilename.splitExtension(filename).ext
        let type = ext.isEmpty ? UTType.data : (UTType(filenameExtension: ext) ?? .data)
        return NSWorkspace.shared.icon(for: type)
    }

    func cancel() {
        guard state == .downloading else { return }
        wasCancelled = true
        let download = wkDownload
        finishTracking()
        state = .cancelled
        finishedAt = .now
        download?.cancel { _ in }
    }

    func download(
        _ download: WKDownload,
        decideDestinationUsing response: URLResponse,
        suggestedFilename: String
    ) async -> URL? {
        let url = store?.allocateDestinationURL(suggestedFilename: suggestedFilename)
            ?? PreviewDownloadFilename.uniqueURL(
                in: FileManager.default.temporaryDirectory,
                suggestedFilename: suggestedFilename
            )
        destinationURL = url
        filename = url.lastPathComponent
        if response.expectedContentLength > 0 {
            bytesExpected = response.expectedContentLength
        }
        return url
    }

    func downloadDidFinish(_ download: WKDownload) {
        let url = destinationURL
        finishTracking()
        guard let url else {
            state = .failed("Could not locate downloaded file.")
            finishedAt = .now
            return
        }
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
            let size = attrs[.size] as? NSNumber
        {
            bytesReceived = size.int64Value
            bytesExpected = size.int64Value
        }
        fractionCompleted = 1
        state = .completed(url)
        finishedAt = .now
        store?.noteCompleted()
    }

    func download(_ download: WKDownload, didFailWithError error: any Error, resumeData: Data?) {
        finishTracking()
        if wasCancelled || (error as NSError).code == NSURLErrorCancelled {
            state = .cancelled
        } else {
            state = .failed(error.localizedDescription)
        }
        finishedAt = .now
    }

    private func finishTracking() {
        if let path = destinationURL?.path {
            store?.releaseDestinationPath(path)
        }
        progressObservations.removeAll()
        wkDownload?.delegate = nil
        wkDownload = nil
    }
}

/// Tracks files downloaded across preview browser tabs.
@MainActor
@Observable
final class PreviewDownloads {
    private(set) var items: [PreviewDownload] = []
    var hasUnseenCompletion = false
    @ObservationIgnored var isPopoverOpen = false
    @ObservationIgnored private var reservedPaths: Set<String> = []

    var hasActiveDownloads: Bool {
        items.contains { $0.state == .downloading }
    }

    var aggregateProgress: Double? {
        let active = items.filter { $0.state == .downloading && $0.bytesExpected > 0 }
        guard !active.isEmpty else { return nil }
        let total = active.reduce(0.0) { $0 + min(max($1.fractionCompleted, 0), 1) }
        return total / Double(active.count)
    }

    var canClear: Bool {
        items.contains { $0.state != .downloading }
    }

    func track(_ download: WKDownload) {
        let item = PreviewDownload(download: download, store: self)
        items.insert(item, at: 0)
    }

    func clearCompleted() {
        items.removeAll { $0.state != .downloading }
        hasUnseenCompletion = false
    }

    func noteCompleted() {
        if !isPopoverOpen {
            hasUnseenCompletion = true
        }
    }

    fileprivate func allocateDestinationURL(suggestedFilename: String) -> URL {
        let directory = destinationDirectory()
        let url = PreviewDownloadFilename.uniqueURL(
            in: directory,
            suggestedFilename: suggestedFilename,
            exists: { [reservedPaths] candidate in
                FileManager.default.fileExists(atPath: candidate.path) || reservedPaths.contains(candidate.path)
            }
        )
        reservedPaths.insert(url.path)
        return url
    }

    fileprivate func releaseDestinationPath(_ path: String) {
        reservedPaths.remove(path)
    }

    private func destinationDirectory() -> URL {
        let fm = FileManager.default
        if let downloads = fm.urls(for: .downloadsDirectory, in: .userDomainMask).first {
            try? fm.createDirectory(at: downloads, withIntermediateDirectories: true)
            if fm.isWritableFile(atPath: downloads.path) {
                return downloads
            }
        }
        return fm.temporaryDirectory
    }
}

/// The web view of one of a pull request's preview tabs, with what its toolbar shows.
@MainActor
@Observable
final class PreviewBrowser: NSObject, WKNavigationDelegate, WKUIDelegate {
    let webView: WKWebView
    let isPopup: Bool
    /// The page showing, or the one asked for until it starts to load.
    private(set) var url: URL?
    private(set) var title: String?
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    private(set) var isLoading = false
    private(set) var progress = 0.0
    private(set) var failure: (url: URL, message: String)?
    private(set) var isInspectorOpen = false
    private(set) var vercelInfo: VercelResponseInfo?
    private(set) var vercelProbe: VercelResponseInfo?
    /// Popup sub-tabs opened by this tab (or nested inside one of its popups).
    private(set) var popups: [PreviewBrowser] = []
    /// Index into `popups` currently shown full-screen, or `nil` when showing the main tab.
    private(set) var activePopupIndex: Int?
    @ObservationIgnored private var knownDeploymentDates: [String: Date] = [:]
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var inspectorPollTask: Task<Void, Never>?
    @ObservationIgnored private var started = false
    /// Whether this tab has loaded a page into its web view yet.
    var isLoaded: Bool { started }
    /// The browser currently visible for this tab (either an active popup sub-tab or the main tab).
    var displayedBrowser: PreviewBrowser {
        if let activePopupIndex, popups.indices.contains(activePopupIndex) {
            return popups[activePopupIndex]
        }
        return self
    }
    /// Called when the page showing changes.
    @ObservationIgnored var onNavigate: (() -> Void)?
    /// Called when a popup calls `window.close()` via `webViewDidClose(_:)`.
    @ObservationIgnored var onRequestClose: (() -> Void)?
    /// Delegates nested `window.open` calls from a popup back to its root tab.
    @ObservationIgnored var onOpenPopup: ((WKWebViewConfiguration, URL?) -> PreviewBrowser)?
    @ObservationIgnored private let downloads: PreviewDownloads
    @ObservationIgnored private var appearanceSetting: PreviewAppearance
    @ObservationIgnored private var localization: PreviewLocalization
    @ObservationIgnored let mcpBridge: MCPPageBridge

    /// Loads nothing until `start`, so that tabs in the background cost nothing until they are shown.
    init(
        url: URL,
        appearance: PreviewAppearance = .system,
        localization: PreviewLocalization = .default,
        downloads: PreviewDownloads
    ) {
        self.isPopup = false
        self.url = url
        self.appearanceSetting = appearance
        self.localization = localization
        self.downloads = downloads
        let bridge = MCPPageBridge()
        self.mcpBridge = bridge
        let configuration = WKWebViewConfiguration()
        // Persistent, so that signing in to Vercel once lasts.
        configuration.websiteDataStore = .default()
        // Enables WebKit's built-in Web Inspector (DevTools) and right-click Inspect Element.
        configuration.preferences.setValue(true, forKey: "developerExtrasEnabled")
        // Allow async window.open() flows (such as OAuth popups opened after a fetch).
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        // Serve the embedded MCP console for any `mcp://<url>` tab and bridge it to local fx.
        configuration.setURLSchemeHandler(MCPURLSchemeHandler(), forURLScheme: "mcp")
        configuration.userContentController.addScriptMessageHandler(
            bridge, contentWorld: .page, name: MCPPageBridge.handlerName
        )
        if let source = localization.userScriptSource() {
            configuration.userContentController.addUserScript(
                WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: false)
            )
        }
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        bridge.ownerBrowser = self
        configureWebView(appearance: appearance)
    }

    /// Creates a popup sub-tab using the `WKWebViewConfiguration` WebKit provides so `window.opener`,
    /// `postMessage`, cookies, and `window.close()` stay linked to the opener tab.
    init(
        popupConfiguration configuration: WKWebViewConfiguration,
        initialURL: URL?,
        appearance: PreviewAppearance,
        localization: PreviewLocalization,
        downloads: PreviewDownloads
    ) {
        self.isPopup = true
        self.url = initialURL
        self.appearanceSetting = appearance
        self.localization = localization
        self.downloads = downloads
        self.mcpBridge = MCPPageBridge()
        self.started = true
        configuration.preferences.setValue(true, forKey: "developerExtrasEnabled")
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        configureWebView(appearance: appearance)
    }

    private func configureWebView(appearance: PreviewAppearance) {
        webView.appearance = appearance.nsAppearance
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.isInspectable = true
        observations = [
            webView.observe(\.url) { [weak self] webView, _ in
                MainActor.assumeIsolated {
                    guard let self, let url = webView.url, url != self.url else { return }
                    self.url = url
                    self.onNavigate?()
                }
            },
            webView.observe(\.title) { [weak self] webView, _ in
                MainActor.assumeIsolated { self?.title = webView.title.flatMap { $0.isEmpty ? nil : $0 } }
            },
            webView.observe(\.canGoBack) { [weak self] webView, _ in
                MainActor.assumeIsolated { self?.canGoBack = webView.canGoBack }
            },
            webView.observe(\.canGoForward) { [weak self] webView, _ in
                MainActor.assumeIsolated { self?.canGoForward = webView.canGoForward }
            },
            webView.observe(\.isLoading) { [weak self] webView, _ in
                MainActor.assumeIsolated { self?.isLoading = webView.isLoading }
            },
            webView.observe(\.estimatedProgress) { [weak self] webView, _ in
                MainActor.assumeIsolated { self?.progress = webView.estimatedProgress }
            },
        ]
    }

    /// Opens a popup sub-tab owned by this tab and switches focus to it immediately.
    @discardableResult
    func openPopup(configuration: WKWebViewConfiguration, initialURL: URL?) -> PreviewBrowser {
        let popup = PreviewBrowser(
            popupConfiguration: configuration,
            initialURL: initialURL,
            appearance: appearanceSetting,
            localization: localization,
            downloads: downloads
        )
        popup.onRequestClose = { [weak self, weak popup] in
            guard let self, let popup else { return }
            self.closePopup(popup)
        }
        popup.onOpenPopup = { [weak self] nestedConfig, nestedURL in
            guard let self else {
                return PreviewBrowser(
                    popupConfiguration: nestedConfig,
                    initialURL: nestedURL,
                    appearance: .system,
                    localization: .default,
                    downloads: PreviewDownloads()
                )
            }
            return self.openPopup(configuration: nestedConfig, initialURL: nestedURL)
        }
        popups.append(popup)
        activePopupIndex = popups.count - 1
        return popup
    }

    func selectMain() {
        activePopupIndex = nil
    }

    func selectPopup(_ index: Int) {
        guard popups.indices.contains(index) else { return }
        activePopupIndex = index
    }

    func closePopup(at index: Int) {
        guard popups.indices.contains(index) else { return }
        let removed = popups.remove(at: index)
        removed.tearDown()
        if let active = activePopupIndex {
            if active == index {
                activePopupIndex = popups.isEmpty ? nil : (index > 0 ? index - 1 : nil)
            } else if index < active {
                activePopupIndex = active - 1
            }
        }
    }

    func closePopup(_ popup: PreviewBrowser) {
        guard let index = popups.firstIndex(where: { $0 === popup }) else { return }
        closePopup(at: index)
    }

    /// Closes the currently visible popup sub-tab if one is active, returning to the main tab.
    @discardableResult
    func closeActivePopup() -> Bool {
        guard let index = activePopupIndex else { return false }
        closePopup(at: index)
        return true
    }

    func start() {
        guard !started, let url else { return }
        load(url)
    }

    private func makeRequest(
        for url: URL,
        cachePolicy: URLRequest.CachePolicy = .useProtocolCachePolicy
    ) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: cachePolicy)
        for (header, value) in localization.requestHeaders(for: url) {
            request.setValue(value, forHTTPHeaderField: header)
        }
        return request
    }

    func load(_ url: URL) {
        started = true
        let moved = url != self.url
        self.url = url
        failure = nil
        webView.load(makeRequest(for: url))
        if moved { onNavigate?() }
    }

    func reload() {
        if let failure {
            load(failure.url)
        } else if let target = webView.url ?? url, !localization.requestHeaders(for: target).isEmpty {
            webView.load(makeRequest(for: target, cachePolicy: .reloadRevalidatingCacheData))
        } else {
            webView.reload()
        }
    }

    /// Hard-reloads the current page, bypassing local and CDN caches to fetch a fresh deployment.
    func hardReload() {
        vercelProbe = nil
        if let failure {
            var request = makeRequest(for: failure.url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData)
            request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
            request.setValue("no-cache", forHTTPHeaderField: "Pragma")
            started = true
            self.url = failure.url
            self.failure = nil
            webView.load(request)
        } else if let target = webView.url ?? url, !localization.requestHeaders(for: target).isEmpty {
            var request = makeRequest(for: target, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData)
            request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
            request.setValue("no-cache", forHTTPHeaderField: "Pragma")
            webView.load(request)
        } else {
            webView.reloadFromOrigin()
        }
    }

    func recordKnownDeployments(from pages: [PreviewPage]) {
        for page in pages {
            if let id = page.deploymentID, let date = page.deployedAt {
                knownDeploymentDates[id] = date
            }
        }
    }

    func deploymentStatus(matching pages: [PreviewPage]) -> VercelDeploymentStatus? {
        guard let loaded = vercelInfo else { return nil }
        let currentHost = (webView.url ?? url)?.host()?.lowercased()
        let matched = currentHost.flatMap { host in
            pages.first { $0.url.host()?.lowercased() == host }
        }
        return VercelDeploymentStatus.resolve(
            loaded: loaded,
            latestPage: matched,
            probe: vercelProbe,
            knownDeploymentDates: knownDeploymentDates
        )
    }

    /// Probes the current Vercel page's headers in-place (carrying the web view's session cookies)
    /// to detect when a newer deployment has shipped before the PR metadata refreshes.
    func checkForNewDeployment() async {
        guard vercelInfo != nil, !isLoading,
              let currentURL = webView.url ?? url,
              currentURL.scheme?.lowercased() == "https"
        else { return }
        let script = """
            const res = await fetch(window.location.href, {
              method: 'HEAD',
              cache: 'no-store',
              credentials: 'same-origin'
            });
            const headers = {};
            res.headers.forEach((value, key) => { headers[key] = value; });
            return headers;
            """
        guard let raw = try? await webView.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page),
              let headers = raw as? [String: String],
              (webView.url ?? url) == currentURL,
              let probed = VercelResponseInfo.parse(headers: headers)
        else { return }
        vercelProbe = probed
    }

    func setAppearance(_ appearance: PreviewAppearance) {
        appearanceSetting = appearance
        webView.appearance = appearance.nsAppearance
        for popup in popups { popup.setAppearance(appearance) }
    }

    func setLocalization(_ newLocalization: PreviewLocalization) {
        guard newLocalization != localization else { return }
        localization = newLocalization
        if !isPopup {
            let controller = webView.configuration.userContentController
            controller.removeAllUserScripts()
            if let source = localization.userScriptSource() {
                controller.addUserScript(
                    WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: false)
                )
            }
        }
        for popup in popups { popup.setLocalization(newLocalization) }
        guard started else { return }
        if let failure {
            load(failure.url)
        } else if let target = webView.url ?? url {
            webView.load(makeRequest(for: target, cachePolicy: .reloadRevalidatingCacheData))
        } else {
            webView.reload()
        }
    }

    private var inspector: NSObject? {
        let selector = NSSelectorFromString("_inspector")
        guard webView.responds(to: selector) else { return nil }
        return webView.perform(selector)?.takeUnretainedValue() as? NSObject
    }

    private var isInspectorConnected: Bool {
        guard let inspector else { return false }
        let isConnected = (inspector.value(forKey: "isConnected") as? Bool) ?? false
        let isVisible = (inspector.value(forKey: "isVisible") as? Bool) ?? false
        return isConnected || isVisible
    }

    var canToggleInspector: Bool {
        guard let inspector else { return false }
        return inspector.responds(to: NSSelectorFromString("show"))
            && inspector.responds(to: NSSelectorFromString("close"))
    }

    func toggleInspector() {
        guard let inspector else { return }
        let open = isInspectorConnected
        let selector = NSSelectorFromString(open ? "close" : "show")
        guard inspector.responds(to: selector) else { return }
        _ = inspector.perform(selector)
        isInspectorOpen = !open
        if isInspectorOpen {
            startInspectorSync()
        } else {
            inspectorPollTask?.cancel()
            inspectorPollTask = nil
        }
    }

    /// Clears the active button highlight if the user closes Web Inspector with its own close button.
    private func startInspectorSync() {
        inspectorPollTask?.cancel()
        inspectorPollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self, !Task.isCancelled else { return }
                if !self.isInspectorConnected {
                    self.isInspectorOpen = false
                    self.inspectorPollTask = nil
                    return
                }
            }
        }
    }

    func tearDown() {
        for popup in popups { popup.tearDown() }
        popups.removeAll()
        activePopupIndex = nil
        mcpBridge.tearDown()
        if !isPopup {
            webView.configuration.userContentController.removeScriptMessageHandler(forName: MCPPageBridge.handlerName)
        }
        inspectorPollTask?.cancel()
        inspectorPollTask = nil
        if isInspectorConnected, let inspector {
            let close = NSSelectorFromString("close")
            if inspector.responds(to: close) { _ = inspector.perform(close) }
        }
        isInspectorOpen = false
        onNavigate = nil
        onRequestClose = nil
        onOpenPopup = nil
        observations.removeAll()
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.removeFromSuperview()
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        failure = nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        fail(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        fail(error)
    }

    private func fail(_ error: Error) {
        let error = error as NSError
        // Cancelled by a newer navigation, or turned into a download.
        if error.code == NSURLErrorCancelled || (error.domain == "WebKitErrorDomain" && error.code == 102) { return }
        let url = (error.userInfo[NSURLErrorFailingURLErrorKey] as? URL) ?? url
        if let url { failure = (url, error.localizedDescription) }
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        preferences: WKWebpagePreferences
    ) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
        if navigationAction.shouldPerformDownload {
            return (.download, preferences)
        }
        if navigationAction.navigationType == .linkActivated,
            navigationAction.targetFrame?.isMainFrame == true,
            (navigationAction.request.httpMethod ?? "GET").uppercased() == "GET",
            let url = navigationAction.request.url
        {
            let desired = localization.requestHeaders(for: url)
            if !desired.isEmpty,
                desired.contains(where: { navigationAction.request.value(forHTTPHeaderField: $0.key) != $0.value })
            {
                var request = navigationAction.request
                for (header, value) in desired {
                    request.setValue(value, forHTTPHeaderField: header)
                }
                webView.load(request)
                return (.cancel, preferences)
            }
        }
        return (.allow, preferences)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse
    ) async -> WKNavigationResponsePolicy {
        if navigationResponse.isForMainFrame, let http = navigationResponse.response as? HTTPURLResponse {
            let host = http.url?.host()?.lowercased() ?? ""
            // Skip Vercel's SSO interstitial so signing in doesn't mask the preview deployment's headers.
            if host != "vercel.com" && host != "www.vercel.com" {
                vercelInfo = VercelResponseInfo.parse(headers: http.allHeaderFields)
                vercelProbe = nil
            }
        }
        let disposition = (navigationResponse.response as? HTTPURLResponse)?
            .value(forHTTPHeaderField: "Content-Disposition")
        if !navigationResponse.canShowMIMEType
            || PreviewDownloadFilename.isAttachmentContentDisposition(disposition)
        {
            return .download
        }
        return .allow
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard vercelInfo != nil, vercelInfo?.deploymentID == nil else { return }
        let expectedURL = webView.url
        let script = """
            (() => {
              const d = document.documentElement?.getAttribute('data-dpl-id');
              if (d) return d;
              const nodes = document.querySelectorAll('script[src*="dpl="], link[href*="dpl="]');
              for (const el of nodes) {
                const raw = el.getAttribute('src') || el.getAttribute('href') || '';
                const match = /[?&]dpl=(dpl_[A-Za-z0-9_-]+)/.exec(raw);
                if (match) return match[1];
              }
              return null;
            })()
            """
        Task { @MainActor [weak self] in
            guard let self,
                  let id = (try? await webView.evaluateJavaScript(script)) as? String,
                  webView.url == expectedURL
            else { return }
            self.vercelInfo = self.vercelInfo?.withDeploymentID(id)
        }
    }

    func webView(
        _ webView: WKWebView,
        navigationAction: WKNavigationAction,
        didBecome download: WKDownload
    ) {
        downloads.track(download)
    }

    func webView(
        _ webView: WKWebView,
        navigationResponse: WKNavigationResponse,
        didBecome download: WKDownload
    ) {
        downloads.track(download)
    }

    /// Opens popup windows (`window.open` / `target="_blank"`) as a split sub-tab attached to the parent tab,
    /// preserving `window.opener`, `postMessage`, cookies, and `window.close()`.
    func webView(
        _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if navigationAction.shouldPerformDownload {
            webView.startDownload(using: navigationAction.request) { [weak self] download in
                MainActor.assumeIsolated { self?.downloads.track(download) }
            }
            return nil
        }
        let popup = onOpenPopup?(configuration, navigationAction.request.url)
            ?? openPopup(configuration: configuration, initialURL: navigationAction.request.url)
        return popup.webView
    }

    /// Closes the popup sub-tab when the page calls `window.close()`.
    func webViewDidClose(_ webView: WKWebView) {
        onRequestClose?()
    }

    static func makeOpenPanel(allowsMultipleSelection: Bool, allowsDirectories: Bool) -> NSOpenPanel {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = allowsMultipleSelection
        panel.canChooseDirectories = allowsDirectories
        panel.canChooseFiles = !allowsDirectories
        return panel
    }

    /// Presents a native file browser for `<input type="file">` controls inside the preview.
    func webView(
        _ webView: WKWebView,
        runOpenPanelWith parameters: WKOpenPanelParameters,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor ([URL]?) -> Void
    ) {
        let panel = Self.makeOpenPanel(
            allowsMultipleSelection: parameters.allowsMultipleSelection,
            allowsDirectories: parameters.allowsDirectories
        )
        let finish: (NSApplication.ModalResponse) -> Void = { response in
            completionHandler(response == .OK ? panel.urls : nil)
        }
        if let window = webView.window {
            panel.beginSheetModal(for: window, completionHandler: finish)
        } else {
            panel.begin(completionHandler: finish)
        }
    }
}

enum PreviewViewport: String, CaseIterable {
    case desktop
    case mobile
}

/// Overrides the preview browser's `prefers-color-scheme` appearance, or follows the macOS system default.
enum PreviewAppearance: String, CaseIterable, Hashable {
    case system
    case light
    case dark

    var nsAppearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }

    var symbol: String {
        switch self {
        case .system: "circle.lefthalf.filled"
        case .light: "sun.max"
        case .dark: "moon"
        }
    }
}

struct PreviewDevice: Identifiable, Hashable {
    let id: String
    let name: String
    let width: CGFloat
    let height: CGFloat

    static let presets: [PreviewDevice] = [
        PreviewDevice(id: "iphone-se", name: "iPhone SE", width: 375, height: 667),
        PreviewDevice(id: "iphone-16", name: "iPhone 16", width: 393, height: 852),
        PreviewDevice(id: "iphone-16-pro-max", name: "iPhone 16 Pro Max", width: 440, height: 956),
        PreviewDevice(id: "pixel-9", name: "Pixel 9", width: 412, height: 915),
        PreviewDevice(id: "ipad-mini", name: "iPad Mini", width: 768, height: 1024),
    ]

    static let defaultPreset = presets[1]
}

/// The Preview tab's own tabs, each a browser of its own.
@MainActor
@Observable
final class PreviewTabs {
    private(set) var browsers: [PreviewBrowser] = []
    private(set) var active = 0
    /// Counts the new tabs, whose address is selected, ready to type over.
    private(set) var added = 0
    /// Whether the preview fills the pane or renders at a phone-sized viewport.
    var viewport: PreviewViewport = .desktop
    /// The selected device size when `viewport == .mobile`.
    var device: PreviewDevice = .defaultPreset
    /// Whether the mobile viewport is rotated to landscape orientation.
    var landscape = false
    /// Browser color scheme override; defaults to the system appearance.
    var appearance: PreviewAppearance = .system {
        didSet {
            guard appearance != oldValue else { return }
            for browser in browsers { browser.setAppearance(appearance) }
        }
    }
    /// Browser localization overrides; defaults to system language, timezone, direction, and clock format.
    var localization: PreviewLocalization = .default {
        didSet {
            guard localization != oldValue else { return }
            for browser in browsers { browser.setLocalization(localization) }
        }
    }

    /// Screenshot-comment flow driven from the Preview tab's top-bar toolbar button.
    var showCommentPopover = false
    var isSelectingScreenshotRegion = false
    var isCapturingScreenshot = false
    var pendingScreenshot: PreviewScreenshot?
    var screenshotError: String?

    var viewportLabel: String? {
        guard viewport == .mobile else { return nil }
        return landscape ? "\(device.name) Landscape" : device.name
    }

    var mobileSize: CGSize {
        landscape
            ? CGSize(width: device.height, height: device.width)
            : CGSize(width: device.width, height: device.height)
    }
    /// Where new tabs open: the pull request's first deployment.
    @ObservationIgnored var home: URL
    /// Downloads shared across preview tabs.
    let downloads: PreviewDownloads
    /// Passive anchor spanning the `PreviewView` pane so pointer/focus checks know when the preview is targeted.
    @ObservationIgnored weak var containerView: NSView?
    /// Called with what to restore next time, whenever a tab is opened, closed, chosen, or moves to another page.
    @ObservationIgnored var onChange: ((AppModel.PullPlace.Preview) -> Void)?
    /// Live checkout folder and preview pages exposed to `mcp://` tabs.
    @ObservationIgnored var mcpFolderProvider: (() -> String?)?
    @ObservationIgnored var mcpPagesProvider: (() -> [PreviewPage])?

    init(urls: [URL], active: Int, home: URL, downloads: PreviewDownloads) {
        self.home = home
        self.downloads = downloads
        browsers = (urls.isEmpty ? [home] : urls).map(makeBrowser)
        self.active = min(max(active, 0), browsers.count - 1)
        current.start()
    }

    var activeRoot: PreviewBrowser { browsers[active] }

    var current: PreviewBrowser { browsers[active].displayedBrowser }

    var loadedTabCount: Int {
        browsers.reduce(0) { count, browser in
            count + (browser.isLoaded ? 1 : 0) + browser.popups.filter(\.isLoaded).count
        }
    }

    func selectMain(at index: Int) {
        guard browsers.indices.contains(index) else { return }
        browsers[index].selectMain()
        select(index)
    }

    func selectPopup(_ popupIndex: Int, in tabIndex: Int) {
        guard browsers.indices.contains(tabIndex) else { return }
        browsers[tabIndex].selectPopup(popupIndex)
        select(tabIndex)
    }

    func closePopup(_ popupIndex: Int, in tabIndex: Int) {
        guard browsers.indices.contains(tabIndex) else { return }
        browsers[tabIndex].closePopup(at: popupIndex)
    }

    var estimatedMemoryBytes: UInt64 {
        UInt64(loadedTabCount) * PreviewTabCache<PullRef, PreviewTabs>.estimatedBytesPerLoadedTab
    }

    func add() {
        browsers.append(makeBrowser(home))
        added += 1
        select(browsers.count - 1)
    }

    /// Opens `url` in an existing tab already showing it, or in a new preview tab.
    func open(_ url: URL) {
        if let existing = browsers.firstIndex(where: { samePage($0.url, url) }) {
            select(existing)
            return
        }
        browsers.append(makeBrowser(url))
        select(browsers.count - 1)
    }

    /// Always opens and selects a new preview tab for `url`.
    func openNew(_ url: URL) {
        browsers.append(makeBrowser(url))
        select(browsers.count - 1)
    }

    /// Opens a fresh browser tab (for OAuth or site sign-in) and returns it so the caller can close it when done.
    func openTemporaryTab(_ url: URL) -> PreviewBrowser {
        let browser = makeBrowser(url)
        browsers.append(browser)
        select(browsers.count - 1)
        return browser
    }

    func selectBrowser(_ browser: PreviewBrowser) {
        guard let index = browsers.firstIndex(where: { $0 === browser }) else { return }
        select(index)
    }

    func closeBrowser(_ browser: PreviewBrowser) {
        guard let index = browsers.firstIndex(where: { $0 === browser }) else { return }
        close(index)
    }

    func findBrowser(matchingOrigin origin: URL) -> PreviewBrowser? {
        browsers.first { tab in
            guard let url = tab.url, !MCPURL.isMCP(url) else { return false }
            return url.scheme?.lowercased() == origin.scheme?.lowercased()
                && url.host?.lowercased() == origin.host?.lowercased()
                && url.port == origin.port
        }
    }

    func select(_ index: Int) {
        active = index
        current.start()
        changed()
    }

    func close(_ index: Int) {
        guard browsers.count > 1, browsers.indices.contains(index) else { return }
        let removed = browsers.remove(at: index)
        removed.tearDown()
        if index < active || active == browsers.count { active -= 1 }
        current.start()
        changed()
    }

    func closeOthers(_ index: Int) {
        guard browsers.count > 1, browsers.indices.contains(index) else { return }
        let kept = browsers[index]
        for (i, browser) in browsers.enumerated() where i != index {
            browser.tearDown()
        }
        browsers = [kept]
        active = 0
        current.start()
        changed()
    }

    func closeToLeft(_ index: Int) {
        guard index > 0, browsers.indices.contains(index) else { return }
        for browser in browsers[..<index] {
            browser.tearDown()
        }
        browsers.removeSubrange(..<index)
        active = active < index ? 0 : active - index
        current.start()
        changed()
    }

    func closeToRight(_ index: Int) {
        guard browsers.indices.contains(index), index < browsers.count - 1 else { return }
        for browser in browsers[(index + 1)...] {
            browser.tearDown()
        }
        browsers.removeSubrange((index + 1)...)
        if active > index { active = index }
        current.start()
        changed()
    }

    func tearDown() {
        onChange = nil
        for browser in browsers { browser.tearDown() }
        browsers.removeAll()
    }

    private func makeBrowser(_ url: URL) -> PreviewBrowser {
        let browser = PreviewBrowser(
            url: url,
            appearance: appearance,
            localization: localization,
            downloads: downloads
        )
        browser.mcpBridge.tabs = self
        browser.onNavigate = { [weak self] in self?.changed() }
        return browser
    }

    private func changed() {
        onChange?(.init(urls: browsers.compactMap(\.url), active: active))
    }
}

/// The URL typed in the address bar, with `https://` assumed and a path taken as one on the page showing; nil if
/// it isn't one.
private func addressURL(_ text: String, base: URL?) -> URL? {
    let trimmed = text.trimmingCharacters(in: .whitespaces)
    guard !trimmed.isEmpty else { return nil }
    if let mcp = MCPURL.normalizeAddress(trimmed) { return mcp }
    if trimmed.hasPrefix("/"), let base, !MCPURL.isMCP(base) {
        return URL(string: trimmed, relativeTo: base)?.absoluteURL
    }
    guard let url = URL(string: trimmed.contains("://") ? trimmed : "https://\(trimmed)"), url.host() != nil else {
        return nil
    }
    return url
}

private func samePage(_ a: URL?, _ b: URL) -> Bool {
    guard let a else { return false }
    let key = { (url: URL) in url.absoluteString.lowercased().replacing(#/\/+$/#, with: "") }
    return key(a) == key(b)
}

/// Hosts the browser's web view, which outlives any one appearance of the tab.
struct WebViewHost: NSViewRepresentable {
    let webView: WKWebView

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ container: NSView, context: Context) {
        guard webView.superview !== container else { return }
        // Another tab's web view, which stays alive with its tab.
        for view in container.subviews { view.removeFromSuperview() }
        webView.removeFromSuperview()
        webView.frame = container.bounds
        webView.autoresizingMask = [.width, .height]
        container.addSubview(webView)
    }
}

final class PassiveAnchorNSView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

struct PreviewContainerAnchor: NSViewRepresentable {
    let onAttach: (NSView) -> Void

    func makeNSView(context: Context) -> PassiveAnchorNSView {
        let view = PassiveAnchorNSView()
        onAttach(view)
        return view
    }

    func updateNSView(_ nsView: PassiveAnchorNSView, context: Context) {
        onAttach(nsView)
    }
}

/// A tab's title: the page's own, or its path, or its host at the root.
@MainActor
private func tabTitle(_ browser: PreviewBrowser) -> String {
    if let url = browser.url, MCPURL.isMCP(url) {
        return browser.title ?? MCPURL.title(for: url)
    }
    if let title = browser.title { return title }
    guard let url = browser.url else { return browser.isPopup ? "Popup" : "New Tab" }
    if browser.isPopup, url.scheme == "about" { return "Popup" }
    let path = url.path(percentEncoded: false)
    return path.isEmpty || path == "/" ? url.host() ?? url.absoluteString : path
}

/// A tab pill split into the main page and its open popup sub-tab(s) so you can swap between them full-screen.
struct PreviewSplitTabButton: View {
    let tab: PreviewBrowser
    let tabActive: Bool
    let selectMain: () -> Void
    let selectPopup: (Int) -> Void
    let closePopup: (Int) -> Void
    var close: (() -> Void)?
    var closeOthers: (() -> Void)?
    var closeToLeft: (() -> Void)?
    var closeToRight: (() -> Void)?

    @State private var hoveringMain = false
    @State private var hoveringPopupID: ObjectIdentifier?

    var body: some View {
        let mainActive = tabActive && tab.activePopupIndex == nil
        HStack(spacing: 0) {
            HStack(spacing: 4) {
                Text(tabTitle(tab))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let close {
                    Button(action: close) {
                        Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).frame(width: 14, height: 14)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .opacity(mainActive || hoveringMain ? 1 : 0)
                    .help("Close Tab (⌘W)")
                    .accessibilityLabel("Close Tab")
                }
            }
            .foregroundStyle(mainActive ? .primary : .secondary)
            .padding(.leading, 8)
            .padding(.trailing, close == nil ? 8 : 4)
            .frame(width: 116, height: 22)
            .background(Color.primary.opacity(mainActive ? 0.1 : hoveringMain ? 0.05 : 0))
            .contentShape(Rectangle())
            .onTapGesture(perform: selectMain)
            .onHover { hoveringMain = $0 }
            .contextMenu {
                Button("Close Tab") { close?() }
                    .disabled(close == nil)
                Divider()
                Button("Close Other Tabs") { closeOthers?() }
                    .disabled(closeOthers == nil)
                Button("Close Tabs to the Left") { closeToLeft?() }
                    .disabled(closeToLeft == nil)
                Button("Close Tabs to the Right") { closeToRight?() }
                    .disabled(closeToRight == nil)
            }
            .help(tab.url?.absoluteString ?? "")
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(mainActive ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction(.default, selectMain)

            ForEach(Array(tab.popups.enumerated()), id: \.element) { popupIndex, popup in
                let popupID = ObjectIdentifier(popup)
                let popupActive = tabActive && tab.activePopupIndex == popupIndex
                let hoveringPopup = hoveringPopupID == popupID

                Rectangle()
                    .fill(Color(nsColor: .separatorColor))
                    .frame(width: 1, height: 14)

                HStack(spacing: 4) {
                    Text(tabTitle(popup))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        closePopup(popupIndex)
                    } label: {
                        Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).frame(width: 14, height: 14)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .opacity(popupActive || hoveringPopup ? 1 : 0)
                    .help("Close Popup (⌘W)")
                    .accessibilityLabel("Close Popup")
                }
                .foregroundStyle(popupActive ? .primary : .secondary)
                .padding(.leading, 8)
                .padding(.trailing, 4)
                .frame(width: 116, height: 22)
                .background(Color.primary.opacity(popupActive ? 0.1 : hoveringPopup ? 0.05 : 0))
                .contentShape(Rectangle())
                .onTapGesture { selectPopup(popupIndex) }
                .onHover { hovering in
                    if hovering {
                        hoveringPopupID = popupID
                    } else if hoveringPopupID == popupID {
                        hoveringPopupID = nil
                    }
                }
                .contextMenu {
                    Button("Close Popup") { closePopup(popupIndex) }
                    if let close {
                        Divider()
                        Button("Close Tab", action: close)
                    }
                }
                .help(popup.url?.absoluteString ?? "Popup")
                .accessibilityElement(children: .contain)
                .accessibilityAddTraits(popupActive ? [.isButton, .isSelected] : .isButton)
                .accessibilityAction(.default) { selectPopup(popupIndex) }
            }
        }
        .font(.system(size: 11.5))
        .background(Color.primary.opacity(0.03))
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .overlay {
            RoundedRectangle(cornerRadius: 5)
                .strokeBorder(Color.primary.opacity(tabActive ? 0.14 : 0.08), lineWidth: 1)
        }
    }
}

private struct PreviewTabButton: View {
    let title: String
    let help: String
    let active: Bool
    let select: () -> Void
    var close: (() -> Void)?
    var closeOthers: (() -> Void)?
    var closeToLeft: (() -> Void)?
    var closeToRight: (() -> Void)?
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 4) {
            Text(title)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let close {
                Button(action: close) {
                    Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).frame(width: 14, height: 14)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .opacity(active || hovering ? 1 : 0)
                .help("Close Tab (⌘W)")
                .accessibilityLabel("Close Tab")
            }
        }
        .font(.system(size: 11.5))
        .foregroundStyle(active ? .primary : .secondary)
        .padding(.leading, 9)
        .padding(.trailing, close == nil ? 9 : 4)
        .frame(width: 140)
        .frame(height: 22)
        .background(
            Color.primary.opacity(active ? 0.1 : hovering ? 0.05 : 0), in: RoundedRectangle(cornerRadius: 5))
        .contentShape(Rectangle())
        .onTapGesture(perform: select)
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Close Tab") { close?() }
                .disabled(close == nil)
            Divider()
            Button("Close Other Tabs") { closeOthers?() }
                .disabled(closeOthers == nil)
            Button("Close Tabs to the Left") { closeToLeft?() }
                .disabled(closeToLeft == nil)
            Button("Close Tabs to the Right") { closeToRight?() }
                .disabled(closeToRight == nil)
        }
        .help(help)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(active ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default, select)
    }
}

private struct VercelTriangle: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.midX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

/// Interactive Vercel deployment pill in the preview address bar.
/// Hovering (or clicking when up to date) opens a tooltip card explaining the deployment status
/// with an action to open the Vercel deployment in a new preview browser tab; clicking when out of date
/// immediately hard-refreshes the page.
private struct VercelDeploymentBadge: View {
    let status: VercelDeploymentStatus
    let currentURL: URL?
    let onOpenInNewTab: (URL) -> Void
    let onHardReload: () -> Void

    @State private var showPopover = false
    @State private var hoveringBadge = false
    @State private var hoveringPopover = false
    @State private var hoverTask: Task<Void, Never>?

    private var openTargetURL: URL? {
        status.deploymentURL ?? currentURL
    }

    var body: some View {
        Button {
            if status.isOutOfDate {
                dismissPopover()
                onHardReload()
            } else {
                hoverTask?.cancel()
                showPopover.toggle()
            }
        } label: {
            HStack(spacing: 3.5) {
                if status.isOutOfDate {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 9.5, weight: .semibold))
                }
                VercelTriangle()
                    .fill(status.isOutOfDate ? Color.orange : Color.secondary)
                    .frame(width: 8.5, height: 7.5)
                if let timestamp = status.timestamp {
                    Ago(timestamp, phrase: true) { text in
                        Text(text)
                            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    }
                } else {
                    Text(status.isOutOfDate ? "Outdated" : "Vercel")
                        .font(.system(size: 10.5, weight: .medium))
                }
            }
            .foregroundStyle(status.isOutOfDate ? Color.orange : Color.secondary)
            .padding(.horizontal, 6)
            .frame(height: 18)
            .background(
                status.isOutOfDate
                    ? Color.orange.opacity(hoveringBadge ? 0.22 : 0.15)
                    : Color.primary.opacity(hoveringBadge ? 0.1 : 0.06),
                in: RoundedRectangle(cornerRadius: 4)
            )
            .overlay {
                if status.isOutOfDate {
                    RoundedRectangle(cornerRadius: 4)
                        .strokeBorder(Color.orange.opacity(0.45), lineWidth: 0.75)
                }
            }
        }
        .buttonStyle(.plain)
        .fixedSize()
        .onHover { hovering in
            hoveringBadge = hovering
            updateHoverPopover()
        }
        .onDisappear {
            hoverTask?.cancel()
            hoverTask = nil
        }
        .popover(isPresented: $showPopover, arrowEdge: .bottom) {
            popoverContent
                .onHover { hovering in
                    hoveringPopover = hovering
                    updateHoverPopover()
                }
        }
        .accessibilityLabel(status.isOutOfDate ? "Outdated Vercel deployment" : "Vercel deployment")
    }

    private var popoverContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if status.isOutOfDate {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Color.orange)
                    Text("Outdated deployment")
                        .font(.system(size: 12, weight: .semibold))
                } else {
                    VercelTriangle()
                        .fill(Color.primary)
                        .frame(width: 10, height: 9)
                    Text("Vercel deployment")
                        .font(.system(size: 12, weight: .semibold))
                }
                Spacer(minLength: 8)
                Text(status.isOutOfDate ? "Out of date" : "Up to date")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(status.isOutOfDate ? Color.orange : Color.green)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        (status.isOutOfDate ? Color.orange : Color.green).opacity(0.14),
                        in: Capsule()
                    )
            }

            if status.isOutOfDate {
                if let latestTimestamp = status.latestTimestamp {
                    Ago(latestTimestamp, phrase: true) { phrase in
                        Text("Newer deployment ready \(phrase).")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text("A newer deployment is available.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 8) {
                if let target = openTargetURL {
                    Button {
                        dismissPopover()
                        onOpenInNewTab(target)
                    } label: {
                        Label("Open deployment in new tab", systemImage: "plus.square.on.square")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                if status.isOutOfDate {
                    Spacer(minLength: 0)
                    Button {
                        dismissPopover()
                        onHardReload()
                    } label: {
                        Label("Hard refresh", systemImage: "arrow.clockwise")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(.orange)
                }
            }
        }
        .padding(10)
        .fixedSize()
    }

    private func updateHoverPopover() {
        hoverTask?.cancel()
        if hoveringBadge || hoveringPopover {
            guard !showPopover else { return }
            hoverTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled, hoveringBadge || hoveringPopover else { return }
                showPopover = true
            }
        } else {
            guard showPopover else { return }
            hoverTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(220))
                guard !Task.isCancelled, !hoveringBadge, !hoveringPopover else { return }
                showPopover = false
            }
        }
    }

    private func dismissPopover() {
        hoverTask?.cancel()
        hoverTask = nil
        hoveringBadge = false
        hoveringPopover = false
        showPopover = false
    }
}

/// The pull request's deployments in web views, one per tab, with an address bar and the pages worth visiting.
struct PreviewView: View {
    let tabs: PreviewTabs
    let pages: [PreviewPage]
    let model: PullModel
    @Environment(\.colorScheme) private var systemColorScheme
    @State private var address = ""
    @State private var showDownloads = false
    @State private var showLocalization = false
    @FocusState private var addressFocused: Bool

    private var browser: PreviewBrowser { tabs.current }

    private var systemSchemeName: String { systemColorScheme == .dark ? "Dark" : "Light" }

    private var appearanceDescription: String {
        switch tabs.appearance {
        case .system: "System (\(systemSchemeName))"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(Array(tabs.browsers.enumerated()), id: \.element) { index, tab in
                            if tab.popups.isEmpty {
                                PreviewTabButton(
                                    title: tabTitle(tab), help: tab.url?.absoluteString ?? "",
                                    active: index == tabs.active,
                                    select: { tabs.select(index) },
                                    close: tabs.browsers.count > 1 ? { tabs.close(index) } : nil,
                                    closeOthers: tabs.browsers.count > 1 ? { tabs.closeOthers(index) } : nil,
                                    closeToLeft: index > 0 ? { tabs.closeToLeft(index) } : nil,
                                    closeToRight: index < tabs.browsers.count - 1 ? { tabs.closeToRight(index) } : nil)
                            } else {
                                PreviewSplitTabButton(
                                    tab: tab,
                                    tabActive: index == tabs.active,
                                    selectMain: { tabs.selectMain(at: index) },
                                    selectPopup: { popupIndex in tabs.selectPopup(popupIndex, in: index) },
                                    closePopup: { popupIndex in tabs.closePopup(popupIndex, in: index) },
                                    close: tabs.browsers.count > 1 ? { tabs.close(index) } : nil,
                                    closeOthers: tabs.browsers.count > 1 ? { tabs.closeOthers(index) } : nil,
                                    closeToLeft: index > 0 ? { tabs.closeToLeft(index) } : nil,
                                    closeToRight: index < tabs.browsers.count - 1 ? { tabs.closeToRight(index) } : nil)
                            }
                        }
                        Button {
                            tabs.add()
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 11, weight: .medium))
                                .frame(width: 22, height: 22)
                                .foregroundStyle(.secondary)
                                .contentShape(RoundedRectangle(cornerRadius: 5))
                        }
                        .buttonStyle(.plain)
                        .help("New Tab (⌘T)")
                        .accessibilityLabel("New Tab")
                        .handCursor()
                    }
                    .padding(.vertical, 1)
                }

                mcpButton
            }
            .padding(.horizontal, 10)
            .padding(.top, 6)
            toolbar
            if !pages.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(pages, id: \.url) { chip($0) }
                    }
                    .padding(.horizontal, 10)
                    .padding(.top, 0)
                    .padding(.bottom, 6)
                }
            }
            Divider()
            browserContent
        }
        .background {
            PreviewContainerAnchor { tabs.containerView = $0 }
        }
        .onAppear {
            tabs.mcpFolderProvider = { [weak model] in model?.previewFolder }
            tabs.mcpPagesProvider = { [weak model] in model?.previewPages ?? [] }
            address = browser.url?.absoluteString ?? ""
            browser.recordKnownDeployments(from: pages)
        }
        .onChange(of: pages) { _, updated in
            for tab in tabs.browsers {
                tab.recordKnownDeployments(from: updated)
            }
        }
        .onChange(of: browser.url) { _, url in
            if !addressFocused { address = url?.absoluteString ?? "" }
        }
        .onChange(of: ObjectIdentifier(browser)) {
            address = browser.url?.absoluteString ?? ""
            browser.recordKnownDeployments(from: pages)
        }
        .onChange(of: tabs.added) {
            address = browser.url?.absoluteString ?? ""
            addressFocused = true
        }
        .task(id: ObjectIdentifier(browser)) {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled else { return }
                await browser.checkForNewDeployment()
            }
        }
    }

    private var browserContent: some View {
        ZStack {
            if tabs.viewport == .mobile {
                Color(nsColor: .underPageBackgroundColor)
            }
            WebViewHost(webView: browser.webView)
                .overlay { if let failure = browser.failure { failed(failure.message) } }
                .overlay {
                    if tabs.isSelectingScreenshotRegion {
                        PreviewScreenshotRegionOverlay(
                            onSelect: { rect in
                                tabs.isSelectingScreenshotRegion = false
                                Task {
                                    await tabs.captureScreenshot(rect: rect)
                                    tabs.showCommentPopover = true
                                }
                            },
                            onCancel: {
                                tabs.isSelectingScreenshotRegion = false
                                if tabs.pendingScreenshot != nil {
                                    tabs.showCommentPopover = true
                                }
                            }
                        )
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: tabs.viewport == .mobile ? 12 : 0))
                .overlay {
                    if tabs.viewport == .mobile {
                        RoundedRectangle(cornerRadius: 12)
                            .strokeBorder(Color(nsColor: .separatorColor))
                    }
                }
                .shadow(color: tabs.viewport == .mobile ? .black.opacity(0.14) : .clear, radius: 12, y: 4)
                .frame(
                    maxWidth: tabs.viewport == .mobile ? tabs.mobileSize.width : .infinity,
                    maxHeight: tabs.viewport == .mobile ? tabs.mobileSize.height : .infinity)
                .padding(tabs.viewport == .mobile ? 16 : 0)
                .animation(.easeInOut(duration: 0.22), value: tabs.mobileSize)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .top) {
            if browser.isLoading, browser.progress > 0, browser.progress < 1 {
                GeometryReader { geometry in
                    Rectangle()
                        .fill(Color.accentColor)
                        .frame(width: geometry.size.width * browser.progress, height: 2)
                        .animation(.easeOut(duration: 0.15), value: browser.progress)
                }
                .frame(height: 2)
                .allowsHitTesting(false)
            }
        }
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 2) {
                Button {
                    browser.webView.goBack()
                } label: {
                    Image(systemName: "chevron.left")
                        .frame(width: 24, height: 24)
                }
                .disabled(!browser.canGoBack)
                .help("Back")
                .accessibilityLabel("Back")
                Button {
                    browser.webView.goForward()
                } label: {
                    Image(systemName: "chevron.right")
                        .frame(width: 24, height: 24)
                }
                .disabled(!browser.canGoForward)
                .help("Forward")
                .accessibilityLabel("Forward")
                Button {
                    if browser.isLoading { browser.webView.stopLoading() } else { browser.reload() }
                } label: {
                    Image(systemName: browser.isLoading ? "xmark" : "arrow.clockwise")
                        .frame(width: 24, height: 24)
                }
                .help(browser.isLoading ? "Stop" : "Reload")
                .accessibilityLabel(browser.isLoading ? "Stop" : "Reload")
                if !tabs.downloads.items.isEmpty {
                    downloadsButton
                }
            }

            HStack(spacing: 4) {
                TextField("Address", text: $address)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12, design: .monospaced))
                    .focused($addressFocused)
                    .onSubmit {
                        guard let url = addressURL(address, base: browser.url) else { return NSSound.beep() }
                        addressFocused = false
                        browser.load(url)
                    }
                    .onExitCommand {
                        address = browser.url?.absoluteString ?? ""
                        addressFocused = false
                    }
                if let deployment = browser.deploymentStatus(matching: pages) {
                    VercelDeploymentBadge(
                        status: deployment,
                        currentURL: browser.url,
                        onOpenInNewTab: { url in tabs.open(url) },
                        onHardReload: { browser.hardReload() }
                    )
                }
            }
            .padding(.leading, 7)
            .padding(.trailing, browser.vercelInfo != nil ? 3 : 7)
            .frame(height: 24)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 5))
            .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(Color(nsColor: .separatorColor)) }

            HStack(spacing: 2) {
                Button {
                    tabs.viewport = .desktop
                } label: {
                    Image(systemName: "desktopcomputer")
                        .frame(width: 24, height: 24)
                        .background(
                            tabs.viewport == .desktop ? Color.primary.opacity(0.1) : .clear,
                            in: RoundedRectangle(cornerRadius: 5))
                        .foregroundStyle(tabs.viewport == .desktop ? .primary : .secondary)
                }
                .help("Desktop View")
                .accessibilityLabel("Desktop View")

                if tabs.viewport == .mobile {
                    Menu {
                        Toggle("Landscape", isOn: Bindable(tabs).landscape)
                        Divider()
                        Picker("Device", selection: Bindable(tabs).device) {
                            ForEach(PreviewDevice.presets) { preset in
                                let width = Int(tabs.landscape ? preset.height : preset.width)
                                let height = Int(tabs.landscape ? preset.width : preset.height)
                                Text("\(preset.name)  \(width)×\(height)").tag(preset)
                            }
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "iphone")
                                .frame(width: 14, height: 14)
                                .rotationEffect(.degrees(tabs.landscape ? -90 : 0))
                                .animation(.easeInOut(duration: 0.2), value: tabs.landscape)
                            Text(tabs.device.name)
                                .font(.system(size: 11.5, weight: .medium))
                                .lineLimit(1)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 7)
                        .frame(height: 24)
                        .background(Color.primary.opacity(0.1), in: RoundedRectangle(cornerRadius: 5))
                        .foregroundStyle(.primary)
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Select Mobile Device")
                    .accessibilityLabel("Mobile Device: \(tabs.device.name)\(tabs.landscape ? ", Landscape" : "")")
                } else {
                    Button {
                        tabs.viewport = .mobile
                    } label: {
                        Image(systemName: "iphone")
                            .frame(width: 24, height: 24)
                            .foregroundStyle(.secondary)
                    }
                    .help("Mobile View")
                    .accessibilityLabel("Mobile View")
                }

                Menu {
                    Picker("Appearance", selection: Bindable(tabs).appearance) {
                        Label("System (\(systemSchemeName))", systemImage: "circle.lefthalf.filled")
                            .tag(PreviewAppearance.system)
                        Label("Light", systemImage: "sun.max")
                            .tag(PreviewAppearance.light)
                        Label("Dark", systemImage: "moon")
                            .tag(PreviewAppearance.dark)
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } label: {
                    Image(systemName: tabs.appearance.symbol)
                        .frame(width: 24, height: 24)
                        .background(
                            tabs.appearance != .system ? Color.primary.opacity(0.1) : .clear,
                            in: RoundedRectangle(cornerRadius: 5))
                        .foregroundStyle(tabs.appearance != .system ? .primary : .secondary)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Appearance: \(appearanceDescription)")
                .accessibilityLabel("Browser Appearance: \(appearanceDescription)")

                localizationButton

                if browser.canToggleInspector {
                    Button {
                        browser.toggleInspector()
                    } label: {
                        Image(systemName: browser.isInspectorOpen ? "wrench.and.screwdriver.fill" : "wrench.and.screwdriver")
                            .frame(width: 24, height: 24)
                            .background(
                                browser.isInspectorOpen ? Color.primary.opacity(0.1) : .clear,
                                in: RoundedRectangle(cornerRadius: 5))
                            .foregroundStyle(.primary)
                    }
                    .help(browser.isInspectorOpen ? "Close DevTools" : "Open DevTools")
                    .accessibilityLabel("Toggle DevTools")
                }
            }
            .animation(.easeInOut(duration: 0.15), value: tabs.viewport)

            Rectangle()
                .fill(Color(nsColor: .separatorColor))
                .frame(width: 1, height: 14)

            HStack(spacing: 2) {
                Button {
                    if let url = browser.url { NSWorkspace.shared.open(url) }
                } label: {
                    Image(systemName: "arrow.up.right.square")
                        .frame(width: 24, height: 24)
                }
                .disabled(MCPURL.isMCP(browser.url))
                .help("Open in Browser")
                .accessibilityLabel("Open in Browser")
            }
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
    }

    private var downloadsButton: some View {
        let downloads = tabs.downloads
        return Button {
            showDownloads.toggle()
        } label: {
            ZStack {
                if downloads.hasActiveDownloads {
                    ZStack {
                        Circle()
                            .stroke(Color.primary.opacity(0.18), lineWidth: 1.5)
                        Circle()
                            .trim(from: 0, to: max(downloads.aggregateProgress ?? 0.25, 0.08))
                            .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        Image(systemName: "arrow.down")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(.primary)
                    }
                    .frame(width: 15, height: 15)
                } else {
                    Image(systemName: showDownloads ? "arrow.down.circle.fill" : "arrow.down.circle")
                        .foregroundStyle(.primary)
                }
            }
            .frame(width: 24, height: 24)
            .background(
                showDownloads ? Color.primary.opacity(0.1) : .clear,
                in: RoundedRectangle(cornerRadius: 5))
            .overlay(alignment: .topTrailing) {
                if downloads.hasUnseenCompletion && !downloads.hasActiveDownloads && !showDownloads {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 6, height: 6)
                        .offset(x: -2, y: 2)
                }
            }
        }
        .help("Downloads")
        .accessibilityLabel("Downloads")
        .popover(isPresented: $showDownloads, arrowEdge: .bottom) {
            PreviewDownloadsPopover(downloads: downloads) {
                showDownloads = false
            }
        }
        .onChange(of: showDownloads) { _, open in
            downloads.isPopoverOpen = open
            if open { downloads.hasUnseenCompletion = false }
        }
        .onDisappear {
            downloads.isPopoverOpen = false
        }
    }

    private var localizationButton: some View {
        let isCustom = !tabs.localization.isDefault
        return Button {
            showLocalization.toggle()
        } label: {
            Image(systemName: "globe")
                .frame(width: 24, height: 24)
                .background(
                    isCustom
                        ? Color.accentColor.opacity(0.14)
                        : showLocalization ? Color.primary.opacity(0.1) : .clear,
                    in: RoundedRectangle(cornerRadius: 5))
                .foregroundStyle(isCustom ? Color.accentColor : .primary)
        }
        .help("Localization: \(tabs.localization.summaryDescription)")
        .accessibilityLabel("Localization: \(tabs.localization.summaryDescription)")
        .popover(isPresented: $showLocalization, arrowEdge: .bottom) {
            PreviewLocalizationPopover(localization: Bindable(tabs).localization)
        }
    }

    private var mcpPreviewServers: [FXPreview.Server] {
        var result: [FXPreview.Server] = []
        var seen = Set<String>()
        if let currentURL = browser.url, !MCPURL.isMCP(currentURL),
           let active = FXPreview.Server.preview(currentURL)
        {
            seen.insert(active.name)
            result.append(active)
        }
        for server in FXPreview.Server.previews(pages) where seen.insert(server.name).inserted {
            result.append(server)
        }
        return result
    }

    private func mcpPreviewLabel(_ server: FXPreview.Server) -> String {
        guard let url = URL(string: server.name), let host = url.host() else { return server.name }
        let path = url.path(percentEncoded: false)
        return (path.isEmpty || path == "/") ? host : "\(host)\(path)"
    }

    @ViewBuilder
    private var mcpButton: some View {
        let servers = mcpPreviewServers
        if !servers.isEmpty {
            Menu {
                ForEach(servers, id: \.name) { server in
                    if let httpURL = URL(string: server.name) {
                        Button(mcpPreviewLabel(server)) {
                            tabs.openNew(MCPURL.previewURL(for: httpURL))
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text("MCP")
                        .font(.system(size: 11.5, weight: .medium))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 8)
                .frame(height: 22)
                .foregroundStyle(.secondary)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 5))
                .contentShape(RoundedRectangle(cornerRadius: 5))
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Open a new MCP tab")
            .accessibilityLabel("MCP")
            .handCursor()
        }
    }

    private func chip(_ page: PreviewPage) -> some View {
        let active = samePage(browser.url, page.url)
        return Button {
            if NSEvent.modifierFlags.contains(.command) {
                tabs.openNew(page.url)
            } else {
                browser.load(page.url)
            }
        } label: {
            Text(page.label)
                .font(.system(size: 11.5))
                .lineLimit(1)
                .padding(.horizontal, 9)
                .frame(height: 22)
                .foregroundStyle(active ? Color.primary : Color.secondary)
                .background(active ? Color.accentColor.opacity(0.15) : Color.clear, in: Capsule())
                .overlay { Capsule().strokeBorder(active ? Color.accentColor : Color(nsColor: .separatorColor)) }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Open in Current Tab") { browser.load(page.url) }
            Button("Open in New Tab") { tabs.openNew(page.url) }
            Divider()
            Button("Copy URL") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(page.url.absoluteString, forType: .string)
            }
        }
        .help("\(page.url.absoluteString) · ⌘-click to open in new tab")
        .accessibilityAddTraits(active ? .isSelected : [])
        .handCursor()
    }

    private func failed(_ message: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle").font(.system(size: 28)).foregroundStyle(.tertiary)
            Text("Could not open the page").font(.headline)
            Text(message).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button("Try Again") { browser.reload() }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

private struct PreviewDownloadsPopover: View {
    let downloads: PreviewDownloads
    let dismiss: () -> Void

    private static let rowHeight: CGFloat = 46
    private static let maxVisibleRows = 8

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("Downloads").fontWeight(.semibold)
                Spacer()
                if downloads.canClear {
                    Button("Clear") {
                        downloads.clearCompleted()
                        if downloads.items.isEmpty { dismiss() }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .handCursor()
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)

            Divider()

            ScrollView {
                VStack(spacing: 2) {
                    ForEach(downloads.items) { item in
                        PreviewDownloadRow(item: item, dismiss: dismiss)
                    }
                }
                .padding(6)
            }
            .frame(
                height: min(
                    CGFloat(downloads.items.count) * Self.rowHeight + 12,
                    CGFloat(Self.maxVisibleRows) * Self.rowHeight + 12
                )
            )
        }
        .frame(width: 320)
        .font(.system(size: 12.5))
    }
}

private struct PreviewDownloadRow: View {
    let item: PreviewDownload
    let dismiss: () -> Void
    @State private var hovering = false
    @State private var hoveringFinder = false

    private var completedURL: URL? {
        guard case .completed(let url) = item.state, FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }
        return url
    }

    private var formattedBytes: String {
        let received = ByteCountFormatter.string(fromByteCount: max(item.bytesReceived, 0), countStyle: .file)
        if item.state == .downloading, item.bytesExpected > 0 {
            let expected = ByteCountFormatter.string(fromByteCount: item.bytesExpected, countStyle: .file)
            return "\(received) of \(expected)"
        }
        return received
    }

    var body: some View {
        HStack(spacing: 8) {
            mainArea
            trailingAction
        }
        .padding(.horizontal, 8)
        .frame(height: 44)
        .background(
            hovering && completedURL != nil ? Color.primary.opacity(0.08) : Color.clear,
            in: RoundedRectangle(cornerRadius: 6)
        )
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }

    @ViewBuilder private var mainArea: some View {
        let content = HStack(spacing: 9) {
            Image(nsImage: item.fileIcon)
                .resizable()
                .interpolation(.high)
                .frame(width: 28, height: 28)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.filename)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(completedURL == nil && item.state != .downloading ? .secondary : .primary)

                subtitle
            }
            Spacer(minLength: 4)
        }
        .contentShape(Rectangle())

        if let url = completedURL {
            Button {
                NSWorkspace.shared.open(url)
                dismiss()
            } label: {
                content
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
            .help("Open \(item.filename)")
            .handCursor()
        } else {
            content
        }
    }

    @ViewBuilder private var subtitle: some View {
        switch item.state {
        case .downloading:
            VStack(alignment: .leading, spacing: 3) {
                if item.bytesExpected > 0 {
                    ProgressView(value: min(max(item.fractionCompleted, 0), 1))
                        .controlSize(.mini)
                } else {
                    ProgressView()
                        .controlSize(.mini)
                }
                Text(formattedBytes)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        case .completed(let url):
            if FileManager.default.fileExists(atPath: url.path) {
                HStack(spacing: 4) {
                    Text(formattedBytes)
                    if let finishedAt = item.finishedAt {
                        Text("·")
                        Ago(finishedAt)
                    }
                }
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            } else {
                Text("File moved or deleted")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }
        case .failed(let message):
            Text(message)
                .font(.system(size: 11))
                .foregroundStyle(Color.diffDel)
                .lineLimit(1)
        case .cancelled:
            Text("Cancelled")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
        }
    }

    @ViewBuilder private var trailingAction: some View {
        switch item.state {
        case .downloading:
            Button {
                item.cancel()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 22, height: 22)
                    .foregroundStyle(.secondary)
                    .background(Color.primary.opacity(0.08), in: Circle())
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
            .help("Cancel Download")
            .accessibilityLabel("Cancel Download")
            .handCursor()
        case .completed:
            if let url = completedURL {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                    dismiss()
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11, weight: .medium))
                        .frame(width: 24, height: 24)
                        .foregroundStyle(hoveringFinder ? .primary : .secondary)
                        .background(
                            hoveringFinder ? Color.primary.opacity(0.12) : Color.clear,
                            in: Circle()
                        )
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .onHover { hoveringFinder = $0 }
                .help("Show in Finder")
                .accessibilityLabel("Show \(item.filename) in Finder")
                .handCursor()
            }
        case .failed, .cancelled:
            EmptyView()
        }
    }
}

/// Persists user-saved preview localization presets in UserDefaults.
@MainActor
@Observable
private final class PreviewLocalizationPresetStore {
    static let shared = PreviewLocalizationPresetStore()
    private static let defaultsKey = "previewLocalizationPresets"

    private(set) var presets: [PreviewLocalization.SavedPreset]

    private init() {
        presets =
            UserDefaults.standard.data(forKey: Self.defaultsKey)
            .flatMap { try? JSONDecoder().decode([PreviewLocalization.SavedPreset].self, from: $0) }
            ?? []
    }

    func save(name: String, localization: PreviewLocalization) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !localization.isDefault else { return }
        if let existing = presets.firstIndex(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            presets[existing].name = trimmed
            presets[existing].localization = localization
        } else {
            presets.append(PreviewLocalization.SavedPreset(name: trimmed, localization: localization))
        }
        persist()
    }

    func delete(id: UUID) {
        presets.removeAll { $0.id == id }
        persist()
    }

    private func persist() {
        UserDefaults.standard.set(try? JSONEncoder().encode(presets), forKey: Self.defaultsKey)
    }
}

private struct PreviewLocalizationPopover: View {
    private enum GeoMode: String, CaseIterable {
        case system = "System"
        case coords = "Custom"
        case deny = "Deny"
    }

    private enum ClockMode: String, CaseIterable {
        case live = "Live"
        case fixed = "Fixed"
        case shift = "Shift"
    }

    @Binding var localization: PreviewLocalization
    private let presetStore = PreviewLocalizationPresetStore.shared
    @State private var showSavePreset = false
    @State private var newPresetName = ""
    @State private var showCustomLanguage = false
    @State private var customLanguage = ""
    @State private var customLanguageInvalid = false
    @State private var showFallbacks = false
    @State private var fallbacksText = ""
    @State private var fallbacksInvalid = false
    @State private var showTimeZoneSearch = false
    @State private var timeZoneFilter = ""
    @State private var latText = ""
    @State private var lngText = ""
    @State private var coordsInvalid = false
    @State private var fixedDateDraft = Date()

    private static let customTagSentinel = "__custom__"
    private static let searchTimeZoneSentinel = "__search__"

    private static let presetColumns = [
        GridItem(.flexible(), spacing: 6),
        GridItem(.flexible(), spacing: 6),
        GridItem(.flexible(), spacing: 6),
        GridItem(.flexible(), spacing: 6),
    ]

    private static let shiftPresets: [(label: String, seconds: TimeInterval)] = [
        ("-6mo", -180 * 86_400),
        ("-1d", -86_400),
        ("+1d", 86_400),
        ("+6mo", 180 * 86_400),
        ("+1y", 365 * 86_400),
    ]

    private static let fixedDatePresets: [(label: String, date: Date)] = {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        func make(_ year: Int, _ month: Int, _ day: Int, _ hour: Int) -> Date {
            utc.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: 0)) ?? Date()
        }
        return [
            ("DST Spring", make(2026, 3, 8, 7)),
            ("DST Fall", make(2026, 11, 1, 6)),
            ("Leap Day", make(2028, 2, 29, 12)),
            ("NYE", make(2026, 12, 31, 23)),
        ]
    }()

    private var geoMode: GeoMode {
        switch localization.geolocation {
        case .system: .system
        case .coordinates: .coords
        case .unavailable: .deny
        }
    }

    private var clockMode: ClockMode {
        switch localization.dateTime {
        case .system: .live
        case .fixed: .fixed
        case .offset: .shift
        }
    }

    private var fallbackLanguages: [String] {
        Array(localization.languages.dropFirst())
    }

    private var matchesAnyPreset: Bool {
        PreviewLocalization.presets.contains { $0.localization == localization }
            || presetStore.presets.contains { $0.localization == localization }
    }

    private var hasCustomLanguageSelected: Bool {
        guard let language = localization.language else { return false }
        return !PreviewLocalization.commonLanguages.contains { $0.tag == language }
    }

    private var hasCustomTimeZoneSelected: Bool {
        guard let timeZone = localization.timeZone else { return false }
        return !PreviewLocalization.commonTimeZones.contains { $0.identifier == timeZone }
    }

    private var languageSelection: Binding<String> {
        Binding(
            get: {
                if showCustomLanguage { return Self.customTagSentinel }
                return localization.language ?? ""
            },
            set: { next in
                if next == Self.customTagSentinel {
                    customLanguage = localization.language ?? ""
                    customLanguageInvalid = false
                    showCustomLanguage = true
                } else {
                    showCustomLanguage = false
                    customLanguageInvalid = false
                    if next.isEmpty {
                        localization.languages = []
                    } else {
                        setPrimaryLanguage(next)
                    }
                }
            }
        )
    }

    private var timeZoneSelection: Binding<String> {
        Binding(
            get: {
                if showTimeZoneSearch { return Self.searchTimeZoneSentinel }
                return localization.timeZone ?? ""
            },
            set: { next in
                if next == Self.searchTimeZoneSentinel {
                    timeZoneFilter = ""
                    showTimeZoneSearch = true
                } else {
                    showTimeZoneSearch = false
                    localization.timeZone = next.isEmpty ? nil : next
                }
            }
        )
    }

    private var citySelection: Binding<String> {
        Binding(
            get: {
                guard case .coordinates(let lat, let lng, _) = localization.geolocation else { return "" }
                return PreviewLocalization.commonGeoLocations.first {
                    abs($0.latitude - lat) < 0.001 && abs($0.longitude - lng) < 0.001
                }?.id ?? ""
            },
            set: { id in
                guard let city = PreviewLocalization.commonGeoLocations.first(where: { $0.id == id }) else { return }
                localization.geolocation = .coordinates(latitude: city.latitude, longitude: city.longitude)
                coordsInvalid = false
            }
        )
    }

    private var geoCountrySelection: Binding<String> {
        Binding(
            get: { localization.geoCountry ?? "" },
            set: { localization.geoCountry = $0.isEmpty ? nil : $0 }
        )
    }

    private var filteredTimeZones: [String] {
        let query = timeZoneFilter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let all = TimeZone.knownTimeZoneIdentifiers
        guard !query.isEmpty else { return Array(all.prefix(50)) }
        return Array(
            all.filter { id in
                id.lowercased().contains(query)
                    || id.replacingOccurrences(of: "_", with: " ").lowercased().contains(query)
            }.prefix(60)
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Localization")
                    .font(.headline)
                if localization.activeOverrideCount > 0 {
                    Text("\(localization.activeOverrideCount) active")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if !localization.isDefault {
                    Button("Reset") {
                        showSavePreset = false
                        showCustomLanguage = false
                        showTimeZoneSearch = false
                        customLanguageInvalid = false
                        fallbacksInvalid = false
                        coordsInvalid = false
                        localization = .default
                    }
                    .buttonStyle(.link)
                    .controlSize(.small)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider()

            Form {
                presetsSection
                localeSection
                formatSection
                environmentSection
                testingSection
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .frame(height: 500)

            Divider()

            HStack(spacing: 6) {
                Circle()
                    .fill(localization.isDefault ? Color.secondary.opacity(0.4) : Color.accentColor)
                    .frame(width: 6, height: 6)
                Text(localization.isDefault ? "Using macOS system settings" : localization.summaryDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .frame(width: 390)
        .onAppear(perform: syncDraftsFromLocalization)
        .onChange(of: localization) { _, _ in syncDraftsFromLocalization() }
    }

    // MARK: Sections

    @ViewBuilder private var presetsSection: some View {
        Section("Presets") {
            LazyVGrid(columns: Self.presetColumns, spacing: 6) {
                ForEach(PreviewLocalization.presets) { preset in
                    let active = localization == preset.localization
                    Button {
                        showSavePreset = false
                        showCustomLanguage = false
                        showTimeZoneSearch = false
                        customLanguageInvalid = false
                        localization = preset.localization
                    } label: {
                        VStack(spacing: 1) {
                            Text(preset.code)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(active ? Color.accentColor : .primary)
                            Text(preset.city)
                                .font(.system(size: 9.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                        .background(
                            active ? Color.accentColor.opacity(0.14) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 6)
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: 6)
                                .strokeBorder(
                                    active ? Color.accentColor.opacity(0.6) : Color(nsColor: .separatorColor),
                                    lineWidth: active ? 1 : 0.5
                                )
                        }
                        .contentShape(RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                    .help("\(preset.name) — \(preset.localization.summaryDescription)")
                }
            }
            .padding(.vertical, 2)

            ForEach(presetStore.presets) { saved in
                SavedPresetRow(
                    preset: saved,
                    active: localization == saved.localization,
                    onSelect: {
                        showSavePreset = false
                        showCustomLanguage = false
                        showTimeZoneSearch = false
                        customLanguageInvalid = false
                        localization = saved.localization
                    },
                    onDelete: {
                        presetStore.delete(id: saved.id)
                    }
                )
            }

            if showSavePreset {
                HStack(spacing: 6) {
                    TextField("Preset name", text: $newPresetName)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(saveCurrentPreset)
                    Button("Save", action: saveCurrentPreset)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(newPresetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button("Cancel") {
                        showSavePreset = false
                    }
                    .controlSize(.small)
                }
            } else if !localization.isDefault && !matchesAnyPreset {
                Button("Save Current as Preset…") {
                    newPresetName = suggestedPresetName
                    showSavePreset = true
                }
                .buttonStyle(.link)
            }
        }
    }

    @ViewBuilder private var localeSection: some View {
        Section("Locale") {
            Picker("Language", selection: languageSelection) {
                Text("System Default").tag("")
                Divider()
                if let current = localization.language, hasCustomLanguageSelected {
                    Text("Custom (\(current))").tag(current)
                    Divider()
                }
                ForEach(PreviewLocalization.commonLanguages) { option in
                    Text("\(option.name) (\(option.tag))").tag(option.tag)
                }
                Divider()
                Text("Custom BCP 47 Tag…").tag(Self.customTagSentinel)
            }

            if showCustomLanguage {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        TextField("e.g. de-CH, es-MX, zh-HK", text: $customLanguage)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(.body, design: .monospaced))
                            .onSubmit(applyCustomLanguage)
                        Button("Apply", action: applyCustomLanguage)
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                    }
                    if customLanguageInvalid {
                        Text("Enter a valid BCP 47 tag (e.g. en-AU, pt-BR).")
                            .font(.caption)
                            .foregroundStyle(Color.diffDel)
                    }
                }
            }

            if localization.language != nil {
                DisclosureGroup(isExpanded: $showFallbacks) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            TextField("e.g. fr-CH, en-US", text: $fallbacksText)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(.callout, design: .monospaced))
                                .onSubmit(applyFallbacks)
                            Button("Apply", action: applyFallbacks)
                                .controlSize(.small)
                        }
                        if fallbacksInvalid {
                            Text("Use comma-separated BCP 47 tags (e.g. fr-CH, en-US).")
                                .font(.caption)
                                .foregroundStyle(Color.diffDel)
                        } else {
                            Text("Appended to navigator.languages and Accept-Language.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.top, 4)
                } label: {
                    HStack {
                        Text("Fallback languages")
                        Spacer()
                        if !fallbackLanguages.isEmpty {
                            Text(fallbackLanguages.joined(separator: ", "))
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
            }

            Picker("Timezone", selection: timeZoneSelection) {
                Text("System Default").tag("")
                Divider()
                if let current = localization.timeZone, hasCustomTimeZoneSelected {
                    Text("\(current) (\(PreviewLocalization.utcOffsetLabel(for: current)))").tag(current)
                    Divider()
                }
                ForEach(PreviewLocalization.commonTimeZones) { option in
                    Text("\(option.label) (\(PreviewLocalization.utcOffsetLabel(for: option.identifier)))")
                        .tag(option.identifier)
                }
                Divider()
                Text("All IANA Timezones…").tag(Self.searchTimeZoneSentinel)
            }

            if showTimeZoneSearch {
                VStack(alignment: .leading, spacing: 6) {
                    TextField("Search 400+ IANA timezones…", text: $timeZoneFilter)
                        .textFieldStyle(.roundedBorder)
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 1) {
                            ForEach(filteredTimeZones, id: \.self) { identifier in
                                TimeZoneOptionRow(
                                    title: identifier,
                                    subtitle: nil,
                                    offset: PreviewLocalization.utcOffsetLabel(for: identifier),
                                    selected: localization.timeZone == identifier
                                ) {
                                    localization.timeZone = identifier
                                    showTimeZoneSearch = false
                                    timeZoneFilter = ""
                                }
                            }
                            if filteredTimeZones.isEmpty {
                                Text("No matching timezones")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .center)
                                    .padding(.vertical, 8)
                            }
                        }
                    }
                    .frame(height: 120)
                }
            }

            Picker("Direction", selection: $localization.direction) {
                ForEach(PreviewLocalization.TextDirection.allCases, id: \.self) { dir in
                    Text(dir.label).tag(dir)
                }
            }
            .pickerStyle(.segmented)
        }
    }

    @ViewBuilder private var formatSection: some View {
        Section("Formatting") {
            Picker("Clock", selection: $localization.hourCycle) {
                ForEach(PreviewLocalization.HourCycle.allCases, id: \.self) { cycle in
                    Text(cycle.label).tag(cycle)
                }
            }
            .pickerStyle(.segmented)

            Picker("Week starts", selection: $localization.firstDayOfWeek) {
                ForEach(PreviewLocalization.FirstDayOfWeek.allCases, id: \.self) { day in
                    Text(day.label).tag(day)
                }
            }
            .pickerStyle(.segmented)

            Picker("Calendar", selection: $localization.calendar) {
                ForEach(PreviewLocalization.CalendarSystem.allCases, id: \.self) { cal in
                    Text(cal.label).tag(cal)
                }
            }

            Picker("Digits", selection: $localization.numberingSystem) {
                ForEach(PreviewLocalization.NumberingSystem.allCases, id: \.self) { num in
                    Text(num.label).tag(num)
                }
            }
        }
    }

    @ViewBuilder private var environmentSection: some View {
        Section {
            Picker(
                "Geolocation",
                selection: Binding(
                    get: { geoMode },
                    set: { next in
                        switch next {
                        case .system:
                            localization.geolocation = .system
                            coordsInvalid = false
                        case .coords:
                            if case .coordinates = localization.geolocation { break }
                            let fallback = PreviewLocalization.commonGeoLocations[0]
                            localization.geolocation = .coordinates(
                                latitude: fallback.latitude,
                                longitude: fallback.longitude
                            )
                        case .deny:
                            localization.geolocation = .unavailable
                            coordsInvalid = false
                        }
                    }
                )
            ) {
                ForEach(GeoMode.allCases, id: \.self) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            if case .coordinates = localization.geolocation {
                Picker("City", selection: citySelection) {
                    Text("Custom").tag("")
                    Divider()
                    ForEach(PreviewLocalization.commonGeoLocations) { city in
                        Text("\(city.name) (\(city.country))").tag(city.id)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    LabeledContent("Coordinates") {
                        HStack(spacing: 6) {
                            TextField("Lat", text: $latText)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(.callout, design: .monospaced))
                                .frame(width: 78)
                                .onSubmit(applyCoordinates)
                            TextField("Lng", text: $lngText)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(.callout, design: .monospaced))
                                .frame(width: 84)
                                .onSubmit(applyCoordinates)
                            Button("Apply", action: applyCoordinates)
                                .controlSize(.small)
                        }
                    }
                    if coordsInvalid {
                        Text("Latitude must be -90…90 and longitude -180…180.")
                            .font(.caption)
                            .foregroundStyle(Color.diffDel)
                    }
                }
            }

            Picker(
                "Date & time",
                selection: Binding(
                    get: { clockMode },
                    set: { next in
                        switch next {
                        case .live:
                            localization.dateTime = .system
                        case .fixed:
                            if case .fixed = localization.dateTime { break }
                            fixedDateDraft = Date()
                            localization.dateTime = .fixed(fixedDateDraft)
                        case .shift:
                            if case .offset = localization.dateTime { break }
                            localization.dateTime = .offset(180 * 86_400)
                        }
                    }
                )
            ) {
                ForEach(ClockMode.allCases, id: \.self) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            switch localization.dateTime {
            case .system:
                EmptyView()
            case .fixed(let currentFixed):
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        DatePicker("", selection: $fixedDateDraft, displayedComponents: [.date, .hourAndMinute])
                            .labelsHidden()
                            .datePickerStyle(.compact)
                        Spacer(minLength: 4)
                        Button("Apply") {
                            localization.dateTime = .fixed(fixedDateDraft)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(abs(fixedDateDraft.timeIntervalSince(currentFixed)) < 1)
                    }
                    HStack(spacing: 4) {
                        ForEach(Self.fixedDatePresets, id: \.label) { preset in
                            Button(preset.label) {
                                fixedDateDraft = preset.date
                                localization.dateTime = .fixed(preset.date)
                            }
                            .controlSize(.small)
                        }
                    }
                }
            case .offset(let seconds):
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 4) {
                        ForEach(Self.shiftPresets, id: \.label) { preset in
                            let active = abs(seconds - preset.seconds) < 60
                            if active {
                                Button(preset.label) {
                                    localization.dateTime = .offset(preset.seconds)
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            } else {
                                Button(preset.label) {
                                    localization.dateTime = .offset(preset.seconds)
                                }
                                .controlSize(.small)
                            }
                        }
                    }
                    Text("Simulated: \(Date().addingTimeInterval(seconds).formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Picker("Edge country", selection: geoCountrySelection) {
                Text("Off").tag("")
                Divider()
                ForEach(PreviewLocalization.commonCountries, id: \.code) { item in
                    Text("\(item.name) (\(item.code))").tag(item.code)
                }
            }
        } header: {
            Text("Location & Time")
        } footer: {
            Text("Edge headers (x-vercel-ip-country, cf-ipcountry) are sent on localhost only.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var testingSection: some View {
        Section("Testing") {
            Toggle(isOn: $localization.pseudoLocalization) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Pseudo-localization")
                    Text("[Åççéñţš & ~35% éxpáñšïöñ ĺöŕéɱ]")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: Helpers

    private var suggestedPresetName: String {
        if let lang = localization.language, let tz = localization.timeZone {
            let city = tz.split(separator: "/").last.map { $0.replacingOccurrences(of: "_", with: " ") } ?? tz
            return "\(lang) · \(city)"
        }
        if let lang = localization.language { return lang }
        if let tz = localization.timeZone { return tz }
        if localization.pseudoLocalization { return "Pseudo-loc" }
        return "Custom"
    }

    private func saveCurrentPreset() {
        let trimmed = newPresetName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        presetStore.save(name: trimmed, localization: localization)
        newPresetName = ""
        showSavePreset = false
    }

    private func setPrimaryLanguage(_ tag: String) {
        guard let normalized = PreviewLocalization.normalizeLanguageTag(tag) else { return }
        var rest = localization.languages.dropFirst().filter { $0 != normalized }
        rest.insert(normalized, at: 0)
        localization.languages = Array(rest)
    }

    private func applyCustomLanguage() {
        let trimmed = customLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            localization.languages = []
            customLanguageInvalid = false
            showCustomLanguage = false
            return
        }
        guard let normalized = PreviewLocalization.normalizeLanguageTag(trimmed) else {
            customLanguageInvalid = true
            return
        }
        setPrimaryLanguage(normalized)
        customLanguage = ""
        customLanguageInvalid = false
        showCustomLanguage = false
    }

    private func applyFallbacks() {
        guard let primary = localization.language else { return }
        let rawParts = fallbacksText.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        var next = [primary]
        for raw in rawParts {
            guard let normalized = PreviewLocalization.normalizeLanguageTag(raw) else {
                fallbacksInvalid = true
                return
            }
            if !next.contains(normalized) {
                next.append(normalized)
            }
        }
        fallbacksInvalid = false
        localization.languages = next
    }

    private func applyCoordinates() {
        guard let lat = Double(latText.trimmingCharacters(in: .whitespaces)),
            let lng = Double(lngText.trimmingCharacters(in: .whitespaces)),
            (-90...90).contains(lat),
            (-180...180).contains(lng)
        else {
            coordsInvalid = true
            return
        }
        coordsInvalid = false
        localization.geolocation = .coordinates(latitude: lat, longitude: lng)
    }

    private func syncDraftsFromLocalization() {
        fallbacksText = fallbackLanguages.joined(separator: ", ")
        fallbacksInvalid = false
        if case .coordinates(let lat, let lng, _) = localization.geolocation {
            latText = String(format: "%.4f", lat)
            lngText = String(format: "%.4f", lng)
            coordsInvalid = false
        }
        if case .fixed(let date) = localization.dateTime {
            fixedDateDraft = date
        }
    }
}

private struct SavedPresetRow: View {
    let preset: PreviewLocalization.SavedPreset
    let active: Bool
    let onSelect: () -> Void
    let onDelete: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: active ? "checkmark.circle.fill" : "bookmark")
                .font(.system(size: 12))
                .foregroundStyle(active ? Color.accentColor : .secondary)
                .frame(width: 14)
            VStack(alignment: .leading, spacing: 1) {
                Text(preset.name)
                    .fontWeight(active ? .semibold : .regular)
                    .foregroundStyle(active ? Color.accentColor : .primary)
                    .lineLimit(1)
                Text(preset.localization.summaryDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 4)
            Button(action: onDelete) {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 18)
            }
            .buttonStyle(.plain)
            .opacity(hovering ? 1 : 0)
            .help("Delete Preset")
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Delete Preset", role: .destructive, action: onDelete)
        }
    }
}

private struct TimeZoneOptionRow: View {
    let title: String
    let subtitle: String?
    let offset: String
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "checkmark")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(Color.accentColor)
                    .opacity(selected ? 1 : 0)
                    .frame(width: 12)
                Text(title)
                    .font(.system(size: 11.5, weight: selected ? .medium : .regular))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Text(offset)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 6)
            .frame(height: 23)
            .background(
                selected
                    ? Color.accentColor.opacity(0.14)
                    : hovering ? Color.primary.opacity(0.06) : Color.clear,
                in: RoundedRectangle(cornerRadius: 4.5)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

// MARK: - Preview Screenshot & Comment

/// A screenshot captured directly from the live `PreviewView` web view.
struct PreviewScreenshot: Identifiable {
    let id = UUID()
    let image: NSImage
    let pngData: Data
    let filename: String
    let pageURL: URL?
    let viewportLabel: String?
}

extension PreviewTabs {
    /// Captures the visible preview page (or a cropped sub-rect in view coordinates) as PNG data.
    @discardableResult
    func captureScreenshot(rect: CGRect? = nil) async -> Bool {
        guard !isCapturingScreenshot else { return false }
        isCapturingScreenshot = true
        screenshotError = nil
        defer { isCapturingScreenshot = false }

        let webView = current.webView
        let config = WKSnapshotConfiguration()
        if let rect, rect.width >= 12, rect.height >= 12 {
            config.rect = rect
        }

        do {
            let image = try await webView.takeSnapshot(configuration: config)
            guard let pngData = Self.encodePNGUnderLimit(image) else {
                screenshotError = "Could not encode the preview screenshot as PNG."
                return false
            }
            let filename = Self.screenshotFilename(for: current.url)
            pendingScreenshot = PreviewScreenshot(
                image: image,
                pngData: pngData,
                filename: filename,
                pageURL: current.url,
                viewportLabel: viewportLabel
            )
            return true
        } catch {
            screenshotError = error.localizedDescription
            return false
        }
    }

    func startScreenshotComment() {
        showCommentPopover = false
        pendingScreenshot = nil
        screenshotError = nil
        isSelectingScreenshotRegion = true
    }

    func beginRegionCrop() {
        showCommentPopover = false
        screenshotError = nil
        isSelectingScreenshotRegion = true
    }

    private static func screenshotFilename(for url: URL?) -> String {
        let slug = (url?.path ?? "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .replacingOccurrences(of: "/", with: "-")
            .filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        if slug.isEmpty { return "preview-screenshot.png" }
        return "preview-\(slug.prefix(32)).png"
    }

    private static func encodePNGUnderLimit(_ image: NSImage) -> Data? {
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let fullPNG = rep.representation(using: .png, properties: [:])
        else {
            return nil
        }
        if fullPNG.count <= CommentAttachment.maxImageBytes {
            return fullPNG
        }
        // Downscale if a very large Retina display snapshot exceeds GitHub's 10 MB limit.
        let scale = sqrt(Double(CommentAttachment.maxImageBytes) / Double(fullPNG.count)) * 0.85
        let targetW = max(1, Int(Double(rep.pixelsWide) * scale))
        let targetH = max(1, Int(Double(rep.pixelsHigh) * scale))
        guard let resized = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: targetW,
            pixelsHigh: targetH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return nil
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: resized)
        NSGraphicsContext.current?.imageInterpolation = .high
        image.draw(in: NSRect(x: 0, y: 0, width: targetW, height: targetH))
        NSGraphicsContext.restoreGraphicsState()
        return resized.representation(using: .png, properties: [:])
    }
}

/// Top-bar toolbar item shown in its own group on the Preview tab to screenshot an area of the page and post a comment.
struct PreviewCommentToolbarItem: ToolbarContent {
    let app: AppModel
    let model: PullModel
    let tabs: PreviewTabs

    var body: some ToolbarContent {
        let active = tabs.isSelectingScreenshotRegion || tabs.showCommentPopover
        ToolbarItem {
            Button {
                if tabs.isSelectingScreenshotRegion {
                    tabs.isSelectingScreenshotRegion = false
                } else if tabs.showCommentPopover {
                    tabs.showCommentPopover = false
                } else {
                    tabs.startScreenshotComment()
                }
            } label: {
                Image(systemName: "text.bubble")
                    .font(.system(size: 13, weight: active ? .medium : .regular))
                    .foregroundStyle(active ? Color.accentColor : Color.primary)
                    .frame(width: 16, height: 16)
            }
            .disabled(model.detail == nil || tabs.isCapturingScreenshot)
            .accessibilityLabel("Comment on Preview")
            .help(tabs.isSelectingScreenshotRegion ? "Cancel screenshot selection (Esc)" : "Screenshot an area and comment")
            .popover(
                isPresented: Binding(
                    get: { tabs.showCommentPopover },
                    set: { tabs.showCommentPopover = $0 }
                ),
                arrowEdge: .bottom
            ) {
                PreviewCommentPopover(app: app, model: model, tabs: tabs)
            }
        }
    }
}

/// Popover anchored to the Preview toolbar button: shows the captured screenshot, crop/retake controls, and comment box.
private struct PreviewCommentPopover: View {
    let app: AppModel
    let model: PullModel
    let tabs: PreviewTabs

    @State private var includePageURL = true
    @State private var isPosting = false
    @State private var postError: String?
    @State private var focused = false

    private let draftKey = "preview-comment"
    private var text: String { model.drafts[draftKey] ?? "" }
    private var canPost: Bool {
        tabs.pendingScreenshot != nil || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "text.bubble")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                Text("Comment on Preview")
                    .font(.system(size: 12.5, weight: .semibold))
                Spacer(minLength: 4)
                if let url = tabs.pendingScreenshot?.pageURL ?? tabs.current.url {
                    Text(CommentAttachment.shortPageLabel(for: url))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 180, alignment: .trailing)
                }
                if let viewport = tabs.pendingScreenshot?.viewportLabel ?? tabs.viewportLabel {
                    Text(viewport)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Color.primary.opacity(0.07), in: Capsule())
                }
            }

            screenshotPreview

            MentionTextEditor(
                text: Binding(
                    get: { text },
                    set: { model.drafts[draftKey] = $0 }
                ),
                model: model,
                placeholder: "Write a comment about this page…",
                height: 82,
                disabled: isPosting,
                autoFocus: true,
                onCancel: { tabs.showCommentPopover = false },
                onFocusChange: { focused = $0 }
            )

            if let error = postError ?? tabs.screenshotError {
                HStack(spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10.5))
                    Text(error)
                        .font(.system(size: 11))
                        .lineLimit(2)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(.red)
            }

            HStack(spacing: 8) {
                if (tabs.pendingScreenshot?.pageURL ?? tabs.current.url) != nil {
                    Toggle("Link page", isOn: $includePageURL)
                        .toggleStyle(.checkbox)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                if isPosting {
                    ProgressView().controlSize(.small)
                }
                Button("Cancel") {
                    tabs.showCommentPopover = false
                }
                .disabled(isPosting)
                Button("Comment") {
                    Task { await post() }
                }
                .keyboardShortcut(focused ? KeyboardShortcut(.return, modifiers: .command) : nil)
                .buttonStyle(.borderedProminent)
                .disabled(!canPost || isPosting || tabs.isCapturingScreenshot)
            }
            .controlSize(.small)
        }
        .padding(14)
        .frame(width: 420)
    }

    @ViewBuilder
    private var screenshotPreview: some View {
        ZStack(alignment: .topTrailing) {
            Group {
                if let shot = tabs.pendingScreenshot {
                    Image(nsImage: shot.image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: 190)
                        .background(Color(nsColor: .underPageBackgroundColor))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                } else {
                    HStack(spacing: 8) {
                        if tabs.isCapturingScreenshot {
                            ProgressView().controlSize(.small)
                            Text("Capturing preview…")
                        } else {
                            Image(systemName: "photo")
                            Text("No screenshot captured")
                        }
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 110)
                    .background(Color(nsColor: .underPageBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Color(nsColor: .separatorColor))
            }

            Button {
                postError = nil
                tabs.beginRegionCrop()
            } label: {
                Label("Retake", systemImage: "crop")
                    .font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3.5)
                    .background(.regularMaterial, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(isPosting || tabs.isCapturingScreenshot)
            .help("Select a new area on the preview")
            .padding(6)
        }
    }

    private func post() async {
        guard canPost, !isPosting else { return }
        isPosting = true
        postError = nil
        defer { isPosting = false }

        do {
            let body: String
            if let shot = tabs.pendingScreenshot {
                let uploadedURL = try await model.uploadCommentImage(
                    filename: shot.filename,
                    contentType: "image/png",
                    data: shot.pngData
                )
                body = CommentAttachment.formatPreviewComment(
                    text: text,
                    imageURL: uploadedURL,
                    filename: shot.filename,
                    pageURL: shot.pageURL,
                    viewportLabel: shot.viewportLabel,
                    includePageURL: includePageURL
                )
            } else {
                body = text.trimmingCharacters(in: .whitespacesAndNewlines)
            }

            let ok = await model.postComment(body)
            if ok {
                model.drafts[draftKey] = nil
                tabs.pendingScreenshot = nil
                tabs.showCommentPopover = false
                app.showToast("Preview comment posted", kind: .success)
            } else {
                postError = "Could not post comment to GitHub."
            }
        } catch {
            postError = error.localizedDescription
        }
    }
}

/// Interactive drag-to-crop overlay shown directly over the preview `WKWebView`.
private struct PreviewScreenshotRegionOverlay: View {
    let onSelect: (CGRect?) -> Void
    let onCancel: () -> Void

    @State private var dragStart: CGPoint?
    @State private var dragCurrent: CGPoint?
    @State private var keyMonitor: Any?

    private var selectionRect: CGRect? {
        guard let start = dragStart, let current = dragCurrent else { return nil }
        return CGRect(
            x: min(start.x, current.x),
            y: min(start.y, current.y),
            width: abs(current.x - start.x),
            height: abs(current.y - start.y)
        )
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .top) {
                Canvas { context, size in
                    context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black.opacity(0.32)))
                    if let rect = selectionRect, rect.width >= 4, rect.height >= 4 {
                        context.blendMode = .destinationOut
                        context.fill(Path(rect), with: .color(.white))
                        context.blendMode = .normal
                        context.stroke(Path(rect), with: .color(.white), lineWidth: 1.5)
                    }
                }
                .compositingGroup()

                if let rect = selectionRect, rect.width >= 12, rect.height >= 12 {
                    Text("\(Int(rect.width)) × \(Int(rect.height))")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.black.opacity(0.72), in: Capsule())
                        .position(
                            x: min(max(rect.midX, 46), max(46, geometry.size.width - 46)),
                            y: max(20, rect.minY - 14)
                        )
                        .allowsHitTesting(false)
                }

                HStack(spacing: 8) {
                    Image(systemName: "crop")
                        .font(.system(size: 11, weight: .semibold))
                    Text("Drag to capture an area · Click for full page · Esc to cancel")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.black.opacity(0.75), in: Capsule())
                .padding(.top, 12)
                .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { value in
                        let clamped = CGPoint(
                            x: min(max(value.location.x, 0), geometry.size.width),
                            y: min(max(value.location.y, 0), geometry.size.height)
                        )
                        if dragStart == nil { dragStart = clamped }
                        dragCurrent = clamped
                    }
                    .onEnded { _ in
                        let rect = selectionRect
                        dragStart = nil
                        dragCurrent = nil
                        if let rect, rect.width >= 12, rect.height >= 12 {
                            onSelect(rect)
                        } else {
                            onSelect(nil)
                        }
                    }
            )
            .onHover { hovering in
                if hovering { NSCursor.crosshair.push() } else { NSCursor.pop() }
            }
            .onAppear {
                keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                    if event.keyCode == 53 { // Escape
                        onCancel()
                        return nil
                    }
                    return event
                }
            }
            .onDisappear {
                if let keyMonitor {
                    NSEvent.removeMonitor(keyMonitor)
                    self.keyMonitor = nil
                }
            }
        }
    }
}

