import ReviewCore
import SwiftUI
import WebKit

/// The web view of a pull request's Preview tab, with what its toolbar shows.
@MainActor
@Observable
final class PreviewBrowser: NSObject, WKNavigationDelegate, WKUIDelegate {
    let webView: WKWebView
    /// The page showing, or the one asked for until it starts to load.
    private(set) var url: URL?
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    private(set) var isLoading = false
    private(set) var progress = 0.0
    private(set) var failure: (url: URL, message: String)?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []

    init(url: URL) {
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
                MainActor.assumeIsolated { if let url = webView.url { self?.url = url } }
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
        load(url)
    }

    func load(_ url: URL) {
        self.url = url
        failure = nil
        webView.load(URLRequest(url: url))
    }

    func reload() {
        if let failure { load(failure.url) } else { webView.reload() }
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

/// The URL typed in the address bar, with `https://` assumed; nil if it isn't one.
private func addressURL(_ text: String) -> URL? {
    let trimmed = text.trimmingCharacters(in: .whitespaces)
    guard !trimmed.isEmpty else { return nil }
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
        webView.removeFromSuperview()
        webView.frame = container.bounds
        webView.autoresizingMask = [.width, .height]
        container.addSubview(webView)
    }
}

/// A deployment of the pull request in a web view, with an address bar and the pages worth visiting.
struct PreviewView: View {
    let browser: PreviewBrowser
    let pages: [PreviewPage]
    @State private var address = ""
    @FocusState private var addressFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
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
                    guard let url = addressURL(address) else { return NSSound.beep() }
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
