import ReviewCore
import SwiftUI
import WebKit

/// The web view of one of a pull request's preview tabs, with what its toolbar shows.
@MainActor
@Observable
final class PreviewBrowser: NSObject, WKNavigationDelegate, WKUIDelegate {
    let webView: WKWebView
    /// The page showing, or the one asked for until it starts to load.
    private(set) var url: URL?
    private(set) var title: String?
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    private(set) var isLoading = false
    private(set) var progress = 0.0
    private(set) var failure: (url: URL, message: String)?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var started = false
    /// Whether this tab has loaded a page into its web view yet.
    var isLoaded: Bool { started }
    /// Called when the page showing changes.
    @ObservationIgnored var onNavigate: (() -> Void)?

    /// Loads nothing until `start`, so that tabs in the background cost nothing until they are shown.
    init(url: URL) {
        self.url = url
        let configuration = WKWebViewConfiguration()
        // Persistent, so that signing in to Vercel once lasts.
        configuration.websiteDataStore = .default()
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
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

    func start() {
        guard !started, let url else { return }
        load(url)
    }

    func load(_ url: URL) {
        started = true
        let moved = url != self.url
        self.url = url
        failure = nil
        webView.load(URLRequest(url: url))
        if moved { onNavigate?() }
    }

    func reload() {
        if let failure { load(failure.url) } else { webView.reload() }
    }

    func tearDown() {
        onNavigate = nil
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

    /// Links that would open a window open here instead.
    func webView(
        _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        webView.load(navigationAction.request)
        return nil
    }
}

/// The Preview tab's own tabs, each a browser of its own.
@MainActor
@Observable
final class PreviewTabs {
    private(set) var browsers: [PreviewBrowser] = []
    private(set) var active = 0
    /// Counts the new tabs, whose address is selected, ready to type over.
    private(set) var added = 0
    /// Where new tabs open: the pull request's first deployment.
    @ObservationIgnored var home: URL
    /// Called with what to restore next time, whenever a tab is opened, closed, chosen, or moves to another page.
    @ObservationIgnored var onChange: ((AppModel.PullPlace.Preview) -> Void)?

    init(urls: [URL], active: Int, home: URL) {
        self.home = home
        browsers = (urls.isEmpty ? [home] : urls).map(makeBrowser)
        self.active = min(max(active, 0), browsers.count - 1)
        current.start()
    }

    var current: PreviewBrowser { browsers[active] }

    var loadedTabCount: Int { browsers.filter(\.isLoaded).count }

    var estimatedMemoryBytes: UInt64 {
        UInt64(loadedTabCount) * PreviewTabCache<PullRef, PreviewTabs>.estimatedBytesPerLoadedTab
    }

    func add() {
        browsers.append(makeBrowser(home))
        added += 1
        select(browsers.count - 1)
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

    func tearDown() {
        onChange = nil
        for browser in browsers { browser.tearDown() }
        browsers.removeAll()
    }

    private func makeBrowser(_ url: URL) -> PreviewBrowser {
        let browser = PreviewBrowser(url: url)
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
    if trimmed.hasPrefix("/"), let base { return URL(string: trimmed, relativeTo: base)?.absoluteURL }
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
private struct WebViewHost: NSViewRepresentable {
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

/// A tab's title: the page's own, or its path, or its host at the root.
@MainActor
private func tabTitle(_ browser: PreviewBrowser) -> String {
    if let title = browser.title { return title }
    guard let url = browser.url else { return "New Tab" }
    let path = url.path(percentEncoded: false)
    return path.isEmpty || path == "/" ? url.host() ?? url.absoluteString : path
}

private struct PreviewTabButton: View {
    let browser: PreviewBrowser
    let active: Bool
    let select: () -> Void
    let close: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 4) {
            Text(tabTitle(browser))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: close) {
                Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).frame(width: 14, height: 14)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .opacity(active || hovering ? 1 : 0)
            .help("Close Tab (⌘W)")
            .accessibilityLabel("Close Tab")
        }
        .font(.system(size: 11.5))
        .foregroundStyle(active ? .primary : .secondary)
        .padding(.leading, 9)
        .padding(.trailing, 4)
        .frame(minWidth: 60, maxWidth: 200)
        .frame(height: 22)
        .background(
            Color.primary.opacity(active ? 0.1 : hovering ? 0.05 : 0), in: RoundedRectangle(cornerRadius: 5))
        .contentShape(Rectangle())
        .onTapGesture(perform: select)
        .onHover { hovering = $0 }
        .help(browser.url?.absoluteString ?? "")
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(active ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default, select)
    }
}

/// The pull request's deployments in web views, one per tab, with an address bar and the pages worth visiting.
struct PreviewView: View {
    let tabs: PreviewTabs
    let pages: [PreviewPage]
    @State private var address = ""
    @FocusState private var addressFocused: Bool

    private var browser: PreviewBrowser { tabs.current }

    var body: some View {
        VStack(spacing: 0) {
            if tabs.browsers.count > 1 {
                HStack(spacing: 4) {
                    ForEach(Array(tabs.browsers.enumerated()), id: \.element) { index, tab in
                        PreviewTabButton(
                            browser: tab, active: index == tabs.active, select: { tabs.select(index) },
                            close: { tabs.close(index) })
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .padding(.top, 6)
            }
            toolbar
            Divider()
            if pages.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(pages, id: \.url) { chip($0) }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                }
                Divider()
            }
            WebViewHost(webView: browser.webView)
                .overlay { if let failure = browser.failure { failed(failure.message) } }
        }
        .onAppear { address = browser.url?.absoluteString ?? "" }
        .onChange(of: browser.url) { _, url in
            if !addressFocused { address = url?.absoluteString ?? "" }
        }
        .onChange(of: ObjectIdentifier(browser)) { address = browser.url?.absoluteString ?? "" }
        .onChange(of: tabs.added) {
            address = browser.url?.absoluteString ?? ""
            addressFocused = true
        }
    }

    private var toolbar: some View {
        HStack(spacing: 6) {
            Button {
                browser.webView.goBack()
            } label: {
                Image(systemName: "chevron.left")
            }
            .disabled(!browser.canGoBack)
            .help("Back")
            .accessibilityLabel("Back")
            Button {
                browser.webView.goForward()
            } label: {
                Image(systemName: "chevron.right")
            }
            .disabled(!browser.canGoForward)
            .help("Forward")
            .accessibilityLabel("Forward")
            Button {
                if browser.isLoading { browser.webView.stopLoading() } else { browser.reload() }
            } label: {
                Image(systemName: browser.isLoading ? "xmark" : "arrow.clockwise")
                    .frame(width: 14)
            }
            .help(browser.isLoading ? "Stop" : "Reload")
            .accessibilityLabel(browser.isLoading ? "Stop" : "Reload")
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
                .padding(.horizontal, 7)
                .frame(height: 24)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 5))
                .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(Color(nsColor: .separatorColor)) }
            Button {
                if let url = browser.url { NSWorkspace.shared.open(url) }
            } label: {
                Image(systemName: "safari")
            }
            .help("Open in Browser")
            .accessibilityLabel("Open in Browser")
            Button {
                tabs.add()
            } label: {
                Image(systemName: "plus")
            }
            .help("New Tab (⌘T)")
            .accessibilityLabel("New Tab")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .overlay(alignment: .bottomLeading) {
            if browser.isLoading {
                GeometryReader { geometry in
                    Rectangle().fill(Color.accentColor).frame(width: geometry.size.width * browser.progress)
                }
                .frame(height: 2)
            }
        }
    }

    private func chip(_ page: PreviewPage) -> some View {
        let active = samePage(browser.url, page.url)
        return Button {
            browser.load(page.url)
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
        .help(page.url.absoluteString)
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
