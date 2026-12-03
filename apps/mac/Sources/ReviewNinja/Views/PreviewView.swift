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
    private(set) var isInspectorOpen = false
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var inspectorPollTask: Task<Void, Never>?
    @ObservationIgnored private var started = false
    /// Whether this tab has loaded a page into its web view yet.
    var isLoaded: Bool { started }
    /// Called when the page showing changes.
    @ObservationIgnored var onNavigate: (() -> Void)?

    /// Loads nothing until `start`, so that tabs in the background cost nothing until they are shown.
    init(url: URL, appearance: PreviewAppearance = .system) {
        self.url = url
        let configuration = WKWebViewConfiguration()
        // Persistent, so that signing in to Vercel once lasts.
        configuration.websiteDataStore = .default()
        // Enables WebKit's built-in Web Inspector (DevTools) and right-click Inspect Element.
        configuration.preferences.setValue(true, forKey: "developerExtrasEnabled")
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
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

    func setAppearance(_ appearance: PreviewAppearance) {
        webView.appearance = appearance.nsAppearance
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
        inspectorPollTask?.cancel()
        inspectorPollTask = nil
        if isInspectorConnected, let inspector {
            let close = NSSelectorFromString("close")
            if inspector.responds(to: close) { _ = inspector.perform(close) }
        }
        isInspectorOpen = false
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

    var mobileSize: CGSize {
        landscape
            ? CGSize(width: device.height, height: device.width)
            : CGSize(width: device.width, height: device.height)
    }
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

    /// Opens `url` in an existing tab already showing it, or in a new preview tab.
    func open(_ url: URL) {
        if let existing = browsers.firstIndex(where: { samePage($0.url, url) }) {
            select(existing)
            return
        }
        browsers.append(makeBrowser(url))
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
        let browser = PreviewBrowser(url: url, appearance: appearance)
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
    @Environment(\.colorScheme) private var systemColorScheme
    @State private var address = ""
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
            ZStack {
                if tabs.viewport == .mobile {
                    Color(nsColor: .underPageBackgroundColor)
                }
                WebViewHost(webView: browser.webView)
                    .overlay { if let failure = browser.failure { failed(failure.message) } }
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
            }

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
                .help("Open in Browser")
                .accessibilityLabel("Open in Browser")
                Button {
                    tabs.add()
                } label: {
                    Image(systemName: "plus")
                        .frame(width: 24, height: 24)
                }
                .help("New Tab (⌘T)")
                .accessibilityLabel("New Tab")
            }
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 8)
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
