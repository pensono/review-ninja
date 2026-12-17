import AppKit
import Darwin.Mach
import Observation
import ReviewCore
import SwiftUI
import os

/// Everything the window shows: who is signed in, the inbox, and the open pull request.
@MainActor
@Observable
final class AppModel {
    enum Session {
        case starting
        case signedOut
        case signedIn(Viewer, TokenSource)
    }

    struct Toast: Identifiable, Equatable {
        enum Kind: Equatable {
            case warning
            case success
        }

        let id = UUID()
        var message: String
        var kind: Kind = .warning
    }

    private(set) var session: Session = .starting
    /// Set once GitHub has accepted the token, or once it could not be reached to check.
    private(set) var client: GitHubClient? {
        didSet { MarkdownImageLoader.shared.setClient(client) }
    }
    @ObservationIgnored private let githubAPIURL: URL
    @ObservationIgnored private let cache: ResponseCache
    /// Answers only from what was kept of GitHub's answers, to show the last known state straight away.
    var keptClient: GitHubClient { .kept(cache, api: githubAPIURL) }
    var signInError: String?
    var isSigningIn = false

    /// By section id: an `InboxSectionID`'s raw value, or a custom section's id.
    private(set) var inbox: [String: InboxSection] = [:]
    private(set) var inboxErrors: [String: String] = [:]
    private(set) var inboxLoading = false
    private(set) var savedLoading = false
    /// Whether the sidebar's loading was asked for, as with Refresh, so it shows at once.
    private(set) var sidebarRefreshAsked = false
    var inboxFilter = ""
    /// Pinned and recently opened pull requests, listed above the inbox.
    private(set) var saved: SavedPulls
    /// The one sidebar section showing, or nil for all of them.
    private(set) var sidebarSection: String?

    /// The open pull request. Nil shows the empty state.
    private(set) var pull: PullModel?
    /// Back/forward history of visited pull requests, sessions, and code jump locations.
    private(set) var history = NavigationHistory<NavigationLocation>()

    private(set) var viewMode: ViewMode
    private(set) var collapseUnchanged: Bool
    /// Long lines continue on the next line rather than scrolling sideways.
    private(set) var wrapLines: Bool
    /// A file opens at its first change past any that only change imports.
    private(set) var skipImports: Bool
    /// Keep enclosing scopes pinned at the top while scrolling (VS Code Sticky Scroll).
    private(set) var stickySignatures: Bool
    /// Which scope model determines sticky lines: outline -> folding -> indentation fallback.
    private(set) var stickyModel: StickyScrollModel
    /// Maximum number of nested sticky lines shown at once (1...20, VS Code default 5).
    private(set) var stickyMaxLines: Int
    /// Whether sticky lines scroll horizontally with unwrapped code.
    private(set) var stickyScrollWithEditor: Bool
    /// Whether diff comments appear in floating windows over the diff or inline between lines.
    private(set) var commentDisplayStyle: CommentDisplayStyle
    /// Whether a new comment starts a review rather than being posted at once, while no review is under way.
    private(set) var commentsStartReview: Bool
    /// What makes human approvals count as ready (green) on the Reviews status dot.
    private(set) var humanReviewReadyRule: ReviewReadyRule
    /// What makes bot approvals count as ready (green) on the Reviews status dot.
    private(set) var botReviewReadyRule: ReviewReadyRule
    /// Cursor Cloud Agents API key kept in the Keychain, when set.
    private(set) var cursorKeychainKey: String?
    /// Preferred GitHub login method (default `.auto`, overridable in Settings → Logins).
    private(set) var githubLoginMethod: GitHubLoginMethod
    /// Snapshot of currently detected GitHub login sources for Settings → Logins.
    private(set) var detectedGitHubLogins: DetectedGitHubLogins = .empty
    /// Preferred Cursor Cloud Agents login method (default `.auto`, overridable in Settings → Logins).
    private(set) var cursorLoginMethod: CursorLoginMethod
    /// Preferred `fx` runtime source (default `.auto`: prefers local, falls back to embedded).
    private(set) var fxRuntimeMethod: FXRuntimeMethod
    /// Selected token provider in Settings → Logins for `fx` sign-in.
    private(set) var fxProvider: FXProvider
    /// Provider whose API key is currently stored in Keychain and active, if any.
    private(set) var fxAPIKeyProvider: FXProvider?
    /// Saved `fx` provider API key kept in Keychain, when set.
    private(set) var fxKeychainAPIKey: String?
    /// Snapshot of detected local/embedded `fx` binaries and authentication status.
    private(set) var fxSnapshot: FXRuntimeSnapshot = .empty
    /// Active browser/device OAuth login session for an `fx` token provider, if any.
    private(set) var fxLoginSession: FXProviderLoginSession?
    /// Active post-authorization choice prompt (such as Vercel team selection), if `fx` is waiting on one.
    private(set) var fxLoginPrompt: FXLoginChoicePrompt?
    private(set) var isInstallingEmbeddedFX = false
    private(set) var isStartingFXLogin = false
    var fxError: String?
    /// Lines shown around each repository search result.
    private(set) var searchContext: Int
    /// The share of split view's width taken by the old file, on the left.
    private(set) var splitRatio: CGFloat
    /// Sidebar sections listing pull requests that match the viewer's rules.
    private(set) var customSections: [CustomSection]
    /// Sidebar section ids in the order the viewer arranged them; see `sectionIDs`.
    private(set) var sectionOrder: [String]
    /// Sidebar sections the viewer chose not to see; inbox sections among them are not fetched.
    private(set) var hiddenSections: Set<String>
    /// Syntax themes the viewer imported, after the presets in the choice of themes.
    private(set) var importedSyntaxThemes: [SyntaxTheme]
    /// The syntax themes for code in light and dark mode, by id.
    private(set) var syntaxThemeIDs: (light: String, dark: String)

    /// The Settings tab showing, and a custom section for it to open up for editing; Settings
    /// clears the section once it has done so.
    var settingsTab: SettingsTab = .diff
    var editingSectionID: String?

    var showQuickOpen = false
    var showReview = false
    var lightboxImage: LightboxImage?
    var toast: Toast?

    private let defaults = UserDefaults.standard
    private var toastTask: Task<Void, Never>?

    init() {
        let info = Bundle.main.infoDictionary
        let version = "\(info?["CFBundleShortVersionString"] ?? "?") (\(info?["CFBundleVersion"] ?? "?"))"
        Logger.session.notice("Review Ninja \(version, privacy: .public) launched")
        let configuredAPI = Credentials.githubAPIURL
        githubAPIURL = configuredAPI
        if configuredAPI != GitHubClient.defaultAPI {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
                "review-ninja-cache-\(UUID().uuidString)", isDirectory: true)
            cache = ResponseCache(directory: dir)
        } else {
            cache = ResponseCache.standard
        }
        viewMode = ViewMode(rawValue: defaults.string(forKey: "viewMode") ?? "") ?? .unified
        collapseUnchanged = defaults.bool(forKey: "collapseUnchanged")
        wrapLines = defaults.bool(forKey: "wrapLines")
        skipImports = defaults.object(forKey: "skipImports") == nil || defaults.bool(forKey: "skipImports")
        stickySignatures = defaults.object(forKey: "stickySignatures") == nil || defaults.bool(forKey: "stickySignatures")
        stickyModel = StickyScrollModel(rawValue: defaults.string(forKey: "stickyModel") ?? "") ?? .outline
        stickyMaxLines =
            defaults.object(forKey: "stickyMaxLines") == nil
            ? defaultStickyMaxLines : clampStickyMaxLines(defaults.integer(forKey: "stickyMaxLines"))
        stickyScrollWithEditor =
            defaults.object(forKey: "stickyScrollWithEditor") == nil || defaults.bool(forKey: "stickyScrollWithEditor")
        commentDisplayStyle =
            defaults.string(forKey: "commentDisplayStyle").flatMap(CommentDisplayStyle.init(rawValue:)) ?? .floating
        commentsStartReview = defaults.bool(forKey: "commentsStartReview")
        humanReviewReadyRule =
            defaults.string(forKey: "humanReviewReadyRule").flatMap(ReviewReadyRule.init(rawValue:)) ?? .anyCommit
        botReviewReadyRule =
            defaults.string(forKey: "botReviewReadyRule").flatMap(ReviewReadyRule.init(rawValue:)) ?? .lastCommit
        cursorKeychainKey = Credentials.cursorKeychainKey()
        githubLoginMethod =
            defaults.string(forKey: "githubLoginMethod").flatMap(GitHubLoginMethod.init(rawValue:)) ?? .auto
        cursorLoginMethod =
            defaults.string(forKey: "cursorLoginMethod").flatMap(CursorLoginMethod.init(rawValue:)) ?? .auto
        fxRuntimeMethod =
            defaults.string(forKey: "fxRuntimeMethod").flatMap(FXRuntimeMethod.init(storedValue:)) ?? .auto
        fxProvider =
            defaults.string(forKey: "fxProvider").flatMap(FXProvider.init(rawValue:)) ?? .vercel
        let storedAPIKeyProvider =
            defaults.string(forKey: "fxAPIKeyProvider").flatMap(FXProvider.init(rawValue:))
        if let storedAPIKeyProvider, storedAPIKeyProvider.supportsAPIKey,
           let key = Credentials.fxKeychainAPIKey(for: storedAPIKeyProvider)
        {
            fxAPIKeyProvider = storedAPIKeyProvider
            fxKeychainAPIKey = key
        } else {
            fxAPIKeyProvider = nil
            fxKeychainAPIKey = nil
        }
        detectedGitHubLogins = DetectedGitHubLogins(
            hasEnvironmentToken: Credentials.environmentToken != nil,
            cliInstalled: Credentials.cliPath != nil,
            cliAuthenticated: defaults.string(forKey: "tokenSource") == TokenSource.cli.rawValue,
            hasKeychainToken: Credentials.keychainToken() != nil
        )
        searchContext = defaults.object(forKey: "searchContext") == nil ? 1 : defaults.integer(forKey: "searchContext")
        splitRatio = defaults.object(forKey: "splitRatio") == nil ? 0.5 : Self.clampSplit(defaults.double(forKey: "splitRatio"))
        // Before custom sections there was only High Priority, with its rules under "priorityRules".
        customSections =
            defaults.data(forKey: "customSections").flatMap { try? JSONDecoder().decode([CustomSection].self, from: $0) }
            ?? [
                .highPriority(
                    defaults.data(forKey: "priorityRules").flatMap {
                        try? JSONDecoder().decode(PriorityRules.self, from: $0)
                    } ?? PriorityRules())
            ]
        sectionOrder = defaults.stringArray(forKey: "sectionOrder") ?? []
        hiddenSections = Set(defaults.stringArray(forKey: "hiddenSections") ?? [])
        saved =
            defaults.data(forKey: "savedPulls").flatMap { try? JSONDecoder().decode(SavedPulls.self, from: $0) }
            ?? SavedPulls()
        sidebarSection = defaults.string(forKey: "sidebarSection")
        importedSyntaxThemes =
            defaults.data(forKey: "importedSyntaxThemes").flatMap {
                try? JSONDecoder().decode([SyntaxTheme].self, from: $0)
            } ?? []
        syntaxThemeIDs = (
            defaults.string(forKey: "lightSyntaxTheme") ?? SyntaxTheme.defaultLight,
            defaults.string(forKey: "darkSyntaxTheme") ?? SyntaxTheme.defaultDark
        )
        lastSource =
            Credentials.environmentToken != nil
            ? .environment : defaults.string(forKey: "tokenSource").flatMap(TokenSource.init(rawValue:))
        if lastSource == .cli || (githubLoginMethod == .auto && Credentials.cliPath != nil) {
            cliToken = Task.detached { await Credentials.cliToken() }
        }
        SyntaxHighlighter.shared.warmUp()
        SyntaxColors.current = (syntaxColors(dark: false), syntaxColors(dark: true))
        if githubAPIURL == GitHubClient.defaultAPI { restoreKept() }
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.pull?.rememberScroll() }
        }
        syncFXRuntimeConfiguration()
        startPreviewCacheMaintenance()
    }

    /// Live preview tabs kept in memory across pull request switches, bounded by age and memory cap.
    @ObservationIgnored private lazy var previewCache: PreviewTabCache<PullRef, PreviewTabs> = PreviewTabCache(
        baselineBytes: { Self.processMemoryFootprint() },
        costBytes: { $0.estimatedMemoryBytes },
        onEvict: { ref, tabs in
            Logger.session.info("Evicted cached preview tabs for \(ref.description, privacy: .public)")
            tabs.tearDown()
        }
    )
    /// Live agent session web views kept in memory across pull request switches.
    @ObservationIgnored private lazy var agentCache: PreviewTabCache<PullRef, PreviewTabs> = PreviewTabCache(
        baselineBytes: { Self.processMemoryFootprint() },
        costBytes: { $0.estimatedMemoryBytes },
        onEvict: { ref, tabs in
            Logger.session.info("Evicted cached agent view for \(ref.description, privacy: .public)")
            tabs.tearDown()
        }
    )
    @ObservationIgnored private var memoryPressureSource: DispatchSourceMemoryPressure?
    @ObservationIgnored private var previewSweepTask: Task<Void, Never>?

    private func startPreviewCacheMaintenance() {
        let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        pressure.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let event = pressure.data
                if event.contains(.critical) {
                    self.prunePreviewCache(memoryCapOverride: 0)
                } else if event.contains(.warning) {
                    self.prunePreviewCache(memoryCapOverride: self.previewCache.memoryCapBytes / 2)
                }
            }
        }
        pressure.resume()
        memoryPressureSource = pressure

        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.prunePreviewCache() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.prunePreviewCache() }
        }
        previewSweepTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15 * 60))
                if Task.isCancelled { break }
                self?.prunePreviewCache()
            }
        }
    }

    private static func processMemoryFootprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : 0
    }

    /// Files downloaded in any preview browser tab during this session.
    let previewDownloads = PreviewDownloads()

    func previewTabs(for ref: PullRef, home: URL) -> PreviewTabs {
        if let cached = previewCache.get(ref, activeKey: pull?.ref ?? ref) {
            cached.home = home
            return cached
        }
        let saved = place(for: ref)?.preview
        let restored = (saved?.urls ?? []).enumerated().filter { $0.element != MCPURL.serversURL }
        let restoredURLs = restored.map(\.element)
        let savedActive = saved?.active ?? 0
        let restoredActive = restored.firstIndex(where: { $0.offset >= savedActive }) ?? max(0, restoredURLs.count - 1)
        let tabs = PreviewTabs(
            urls: restoredURLs, active: restoredActive, home: home, downloads: previewDownloads)
        tabs.onChange = { [weak self] preview in
            self?.rememberPreview(preview, for: ref)
            self?.previewCache.touch(ref, activeKey: self?.pull?.ref)
        }
        previewCache.set(tabs, for: ref, activeKey: pull?.ref ?? ref)
        return tabs
    }

    func cachedPreviewTabs(for ref: PullRef) -> PreviewTabs? {
        previewCache.peek(ref)
    }

    func agentTabs(for ref: PullRef, home: URL) -> PreviewTabs {
        if let cached = agentCache.get(ref, activeKey: pull?.ref ?? ref) {
            cached.home = home
            return cached
        }
        let tabs = PreviewTabs(urls: [home], active: 0, home: home, downloads: previewDownloads)
        tabs.onChange = { [weak self] _ in
            self?.agentCache.touch(ref, activeKey: self?.pull?.ref)
        }
        agentCache.set(tabs, for: ref, activeKey: pull?.ref ?? ref)
        return tabs
    }

    func cachedAgentTabs(for ref: PullRef) -> PreviewTabs? {
        agentCache.peek(ref)
    }

    /// Preview deployment hosts known from the active PR and cached preview tabs.
    var knownPreviewDomains: Set<String> {
        var hosts: Set<String> = []
        if let pages = pull?.previewPages {
            for page in pages {
                if let host = page.url.host() { hosts.insert(host.lowercased()) }
            }
        }
        for tabs in previewCache.values {
            if let host = tabs.home.host() { hosts.insert(host.lowercased()) }
        }
        return hosts
    }

    func rememberPreview(_ preview: PullPlace.Preview, for ref: PullRef) {
        var current = place(for: ref) ?? .init(tab: .preview, file: pull?.ref == ref ? pull?.lastFile : nil)
        current.preview = preview
        remember(current, for: ref)
    }

    private func prunePreviewCache(memoryCapOverride: UInt64? = nil) {
        previewCache.prune(excluding: pull?.ref, memoryCapOverride: memoryCapOverride)
        agentCache.prune(excluding: pull?.ref, memoryCapOverride: memoryCapOverride)
    }

    /// How the token was found last time, which is assumed to find the same token now.
    @ObservationIgnored private let lastSource: TokenSource?
    /// The GitHub CLI's token, asked for as soon as the app starts since the CLI takes a moment to answer.
    @ObservationIgnored private var cliToken: Task<String?, Never>?

    /// Puts back what showed when the app last quit, from what was kept, so the first frame shows it.
    private func restoreKept() {
        guard let lastSource else { return }
        let kept = keptClient
        guard let viewer = waitForKept({ try await kept.viewer() }) else { return }
        Logger.session.info("Showing what was kept for \(viewer.login)")
        session = .signedIn(viewer, lastSource)

        let builtIn = InboxSectionID.allCases.filter { !hiddenSections.contains($0.rawValue) }
        let custom = customSections.filter { !$0.rules.isEmpty && !hiddenSections.contains($0.id) }
        let sections = waitForKept {
            await withTaskGroup(of: InboxSection?.self) { group in
                for id in builtIn { group.addTask { try? await kept.inboxSection(id) } }
                for section in custom { group.addTask { try? await kept.inboxSection(section) } }
                return await group.reduce(into: [InboxSection]()) { if let section = $1 { $0.append(section) } }
            }
        }
        for section in sections ?? [] { inbox[section.id] = section }
        guard let last = defaults.string(forKey: "lastPull"), let ref = PullRef(parsing: last) else { return }
        if let id = ref.sessionID {
            if let session = saved.session(for: id) {
                pull = PullModel(session: session, app: self)
                history.visit(NavigationLocation(pull: ref))
            }
            return
        }
        let model = PullModel(ref: ref, app: self)
        if let detail = waitForKept({ try await kept.pull(ref) }) { model.restore(detail) }
        pull = model
        history.visit(NavigationLocation(pull: ref))
    }

    static func clampSplit(_ ratio: CGFloat) -> CGFloat {
        min(0.8, max(0.2, ratio))
    }

    var viewer: Viewer? {
        if case .signedIn(let viewer, _) = session { viewer } else { nil }
    }

    // MARK: Preferences

    func setViewMode(_ mode: ViewMode) {
        viewMode = mode
        defaults.set(mode.rawValue, forKey: "viewMode")
    }

    func setCollapseUnchanged(_ collapse: Bool) {
        collapseUnchanged = collapse
        defaults.set(collapse, forKey: "collapseUnchanged")
    }

    func setWrapLines(_ wrap: Bool) {
        wrapLines = wrap
        defaults.set(wrap, forKey: "wrapLines")
    }

    func setSkipImports(_ skip: Bool) {
        skipImports = skip
        defaults.set(skip, forKey: "skipImports")
    }

    func setStickySignatures(_ sticky: Bool) {
        stickySignatures = sticky
        defaults.set(sticky, forKey: "stickySignatures")
    }

    func setStickyModel(_ model: StickyScrollModel) {
        stickyModel = model
        defaults.set(model.rawValue, forKey: "stickyModel")
    }

    func setStickyMaxLines(_ count: Int) {
        let clamped = clampStickyMaxLines(count)
        stickyMaxLines = clamped
        defaults.set(clamped, forKey: "stickyMaxLines")
    }

    func setStickyScrollWithEditor(_ scrollWithEditor: Bool) {
        stickyScrollWithEditor = scrollWithEditor
        defaults.set(scrollWithEditor, forKey: "stickyScrollWithEditor")
    }

    func setCommentDisplayStyle(_ style: CommentDisplayStyle) {
        commentDisplayStyle = style
        defaults.set(style.rawValue, forKey: "commentDisplayStyle")
    }

    func setCommentsStartReview(_ startReview: Bool) {
        commentsStartReview = startReview
        defaults.set(startReview, forKey: "commentsStartReview")
    }

    var reviewReadyRules: ReviewReadyRules {
        ReviewReadyRules(humans: humanReviewReadyRule, bots: botReviewReadyRule)
    }

    func setHumanReviewReadyRule(_ rule: ReviewReadyRule) {
        humanReviewReadyRule = rule
        defaults.set(rule.rawValue, forKey: "humanReviewReadyRule")
    }

    func setBotReviewReadyRule(_ rule: ReviewReadyRule) {
        botReviewReadyRule = rule
        defaults.set(rule.rawValue, forKey: "botReviewReadyRule")
    }

    /// Snapshot of currently detected Cursor credentials and local connections.
    private(set) var cursorLocalDatabaseAvailable: Bool = CursorStore.hasLocalDatabase()
    private(set) var cursorDesktopBridgeAvailable: Bool = !CursorDesktopBridge.discover().isEmpty

    var detectedCursorLogins: DetectedCursorLogins {
        DetectedCursorLogins(
            hasKeychainKey: cursorKeychainKey != nil,
            hasEnvironmentKey: Credentials.cursorEnvironmentKey != nil,
            hasLocalDatabase: cursorLocalDatabaseAvailable,
            hasDesktopBridge: cursorDesktopBridgeAvailable
        )
    }

    /// API key for sending replies directly to Cursor Cloud Agents (`bc-*`), respecting `cursorLoginMethod`.
    var cursorAPIKey: String? {
        switch cursorLoginMethod {
        case .auto: cursorKeychainKey ?? Credentials.cursorEnvironmentKey
        case .keychain: cursorKeychainKey
        case .environment: Credentials.cursorEnvironmentKey
        }
    }

    /// Where `cursorAPIKey` comes from, if configured.
    var cursorAPIKeySource: TokenSource? {
        switch cursorLoginMethod {
        case .auto:
            if cursorKeychainKey != nil { return .keychain }
            if Credentials.cursorEnvironmentKey != nil { return .environment }
            return nil
        case .keychain:
            return cursorKeychainKey != nil ? .keychain : nil
        case .environment:
            return Credentials.cursorEnvironmentKey != nil ? .environment : nil
        }
    }

    func setCursorLoginMethod(_ method: CursorLoginMethod) {
        cursorLoginMethod = method
        defaults.set(method.rawValue, forKey: "cursorLoginMethod")
    }

    func saveCursorAPIKey(_ raw: String) {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        if Credentials.saveCursorKeyToKeychain(key) {
            cursorKeychainKey = key
        } else {
            showToast("Could not save the Grok Build API key to the Keychain.")
        }
    }

    func clearCursorAPIKey() {
        Credentials.deleteCursorKeyFromKeychain()
        cursorKeychainKey = nil
    }

    // MARK: fx runtime & token provider sign-in

    func currentFXRuntimeConfiguration() -> FXRuntimeConfiguration {
        FXRuntimeConfiguration(
            method: fxRuntimeMethod,
            apiKeyProvider: fxAPIKeyProvider,
            apiKey: fxKeychainAPIKey
        )
    }

    private func syncFXRuntimeConfiguration() {
        FXRuntimeConfiguration.shared = currentFXRuntimeConfiguration()
    }

    func refreshFXStatus() async {
        syncFXRuntimeConfiguration()
        let config = currentFXRuntimeConfiguration()
        fxSnapshot = await FXRuntimeManager.detect(configuration: config)
    }

    func setFXRuntimeMethod(_ method: FXRuntimeMethod) async {
        fxRuntimeMethod = method
        defaults.set(method.rawValue, forKey: "fxRuntimeMethod")
        fxError = nil
        if method != .embeddedOAuth && method != .auto {
            cancelFXProviderLogin()
        }
        if method == .embeddedAPIKey && !fxProvider.supportsAPIKey {
            setFXProvider(fxAPIKeyProvider ?? .vercel)
        }
        syncFXRuntimeConfiguration()
        await refreshFXStatus()
    }

    func setFXProvider(_ provider: FXProvider) {
        fxProvider = provider
        defaults.set(provider.rawValue, forKey: "fxProvider")
        fxError = nil
    }

    func installEmbeddedFX() async {
        guard !isInstallingEmbeddedFX else { return }
        isInstallingEmbeddedFX = true
        fxError = nil
        defer { isInstallingEmbeddedFX = false }
        do {
            _ = try await FXRuntimeManager.installEmbedded()
            await refreshFXStatus()
        } catch {
            fxError = error.localizedDescription
        }
    }

    func startFXProviderLogin(provider: FXProvider? = nil) async {
        let target = provider ?? fxProvider
        setFXProvider(target)
        cancelFXProviderLogin()
        isStartingFXLogin = true
        fxError = nil
        do {
            var embeddedConfig = currentFXRuntimeConfiguration()
            embeddedConfig.method = .embeddedOAuth
            if embeddedConfig.resolveEmbeddedBinary() == nil {
                isInstallingEmbeddedFX = true
                defer { isInstallingEmbeddedFX = false }
                _ = try await FXRuntimeManager.installEmbedded()
                await refreshFXStatus()
            }
            let session = try await FXRuntimeManager.startProviderLogin(provider: target, configuration: embeddedConfig)
            isStartingFXLogin = false
            fxLoginSession = session
            session.observePrompt { [weak self] prompt in
                Task { @MainActor [weak self] in
                    guard let self, self.fxLoginSession === session else { return }
                    self.fxLoginPrompt = prompt
                }
            }
            NSWorkspace.shared.open(session.authorizeURL)

            do {
                try await session.waitForCompletion()
                if fxLoginSession === session {
                    fxLoginSession = nil
                    fxLoginPrompt = nil
                }
                syncFXRuntimeConfiguration()
                await refreshFXStatus()
            } catch {
                if fxLoginSession === session {
                    fxLoginSession = nil
                    fxLoginPrompt = nil
                    if error.localizedDescription != "Sign-in cancelled." {
                        fxError = error.localizedDescription
                    }
                }
            }
        } catch {
            isStartingFXLogin = false
            fxError = error.localizedDescription
        }
    }

    func selectFXLoginChoice(_ choice: FXLoginChoice) {
        fxLoginPrompt = nil
        fxLoginSession?.selectChoice(choice.value)
    }

    func submitFXLoginManualInput(_ value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        fxLoginSession?.submitManualInput(trimmed)
    }

    func cancelFXProviderLogin() {
        fxLoginPrompt = nil
        guard let session = fxLoginSession else { return }
        fxLoginSession = nil
        session.cancel()
    }

    func saveFXAPIKey(_ raw: String, for provider: FXProvider) async {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, provider.supportsAPIKey else { return }
        fxError = nil
        if Credentials.saveFXAPIKeyToKeychain(key, for: provider) {
            fxProvider = provider
            fxAPIKeyProvider = provider
            fxKeychainAPIKey = key
            defaults.set(provider.rawValue, forKey: "fxProvider")
            defaults.set(provider.rawValue, forKey: "fxAPIKeyProvider")
            syncFXRuntimeConfiguration()
            await refreshFXStatus()
        } else {
            fxError = "Could not save the \(provider.label) API key to the Keychain."
        }
    }

    private func clearFXAPIKeyWithoutRefresh() {
        Credentials.deleteFXAPIKeyFromKeychain()
        fxAPIKeyProvider = nil
        fxKeychainAPIKey = nil
        defaults.removeObject(forKey: "fxAPIKeyProvider")
    }

    func clearFXAPIKey() async {
        clearFXAPIKeyWithoutRefresh()
        syncFXRuntimeConfiguration()
        await refreshFXStatus()
    }

    func signOutFX() async {
        cancelFXProviderLogin()
        fxError = nil
        var embeddedConfig = currentFXRuntimeConfiguration()
        embeddedConfig.method = .embeddedOAuth
        await FXRuntimeManager.logout(provider: nil, configuration: embeddedConfig)
        await refreshFXStatus()
    }

    func setSplitRatio(_ ratio: CGFloat) {
        splitRatio = Self.clampSplit(ratio)
        defaults.set(Double(splitRatio), forKey: "splitRatio")
    }

    func setSearchContext(_ lines: Int) {
        searchContext = max(0, min(maxSearchContext, lines))
        defaults.set(searchContext, forKey: "searchContext")
    }

    func setSidebarSection(_ id: String?) {
        sidebarSection = id
        defaults.set(id, forKey: "sidebarSection")
    }

    // MARK: Syntax themes

    /// The presets, then the imported themes.
    var syntaxThemes: [SyntaxTheme] { SyntaxTheme.presets + importedSyntaxThemes }

    /// The syntax theme for code in light or dark mode. One that was removed falls back to the default.
    func syntaxTheme(dark: Bool) -> SyntaxTheme {
        let id = dark ? syntaxThemeIDs.dark : syntaxThemeIDs.light
        return syntaxThemes.first { $0.id == id } ?? SyntaxColors.defaultTheme(dark: dark)
    }

    func syntaxColors(dark: Bool) -> SyntaxColors {
        let theme = syntaxTheme(dark: dark)
        let current = SyntaxColors.current(dark: dark)
        return current.theme == theme ? current : SyntaxColors(theme)
    }

    func setSyntaxTheme(_ id: String, dark: Bool) {
        if dark { syntaxThemeIDs.dark = id } else { syntaxThemeIDs.light = id }
        defaults.set(id, forKey: dark ? "darkSyntaxTheme" : "lightSyntaxTheme")
        syntaxThemesChanged()
    }

    /// Adds a theme read from a file, and uses it for the mode it was made for.
    func importSyntaxTheme(_ data: Data, fileName: String) throws {
        let theme = try SyntaxTheme.importing(data, fileName: fileName)
        importedSyntaxThemes.append(theme)
        saveImportedSyntaxThemes()
        setSyntaxTheme(theme.id, dark: theme.dark)
    }

    func removeSyntaxTheme(_ id: String) {
        importedSyntaxThemes.removeAll { $0.id == id }
        saveImportedSyntaxThemes()
        for dark in [false, true] where (dark ? syntaxThemeIDs.dark : syntaxThemeIDs.light) == id {
            setSyntaxTheme(SyntaxColors.defaultTheme(dark: dark).id, dark: dark)
        }
        syntaxThemesChanged()
    }

    private func saveImportedSyntaxThemes() {
        defaults.set(try? JSONEncoder().encode(importedSyntaxThemes), forKey: "importedSyntaxThemes")
    }

    private func syntaxThemesChanged() {
        let colors = (light: syntaxColors(dark: false), dark: syntaxColors(dark: true))
        if colors != SyntaxColors.current { SyntaxColors.current = colors }
    }

    // MARK: Places in pull requests

    /// Where the user was in a pull request, to return there when it opens again.
    struct PullPlace: Codable, Equatable {
        enum Tab: String, Codable { case overview, agent, changes, comments, preview }

        /// The Preview tab's own tabs: the page each shows, and which is in front.
        struct Preview: Codable, Equatable {
            var urls: [URL]
            var active: Int
        }

        var tab: Tab
        /// The file the changes were showing, or last showed.
        var file: String?
        /// The first and last of the commits on show; nil for the whole pull request.
        var commits: [String]?
        /// How far `file` was scrolled when the app quit.
        var offset: CGFloat?
        var preview: Preview?
        var date = Date()
    }

    private static let placesKey = "pullPlaces"
    private static let placesKept = 100
    @ObservationIgnored private var placesCache: [String: PullPlace]?
    @ObservationIgnored private var placesSave: Task<Void, Never>?

    func place(for ref: PullRef) -> PullPlace? {
        places()[ref.description]
    }

    func remember(_ place: PullPlace, for ref: PullRef) {
        var all = places()
        guard
            all[ref.description].map({
                $0.tab != place.tab || $0.file != place.file || $0.commits != place.commits || $0.offset != place.offset
                    || $0.preview != place.preview
            }) ?? true
        else { return }
        all[ref.description] = place
        if all.count > Self.placesKept {
            for (key, _) in all.sorted(by: { $0.value.date > $1.value.date }).dropFirst(Self.placesKept) {
                all[key] = nil
            }
        }
        placesCache = all
        // Coalesce writes so rapid file switching doesn't JSON-encode and flush UserDefaults on every click.
        placesSave?.cancel()
        placesSave = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            self?.flushPlaces()
        }
    }

    func flushPlaces() {
        placesSave?.cancel()
        placesSave = nil
        guard let placesCache else { return }
        defaults.set(try? JSONEncoder().encode(placesCache), forKey: Self.placesKey)
    }

    private func places() -> [String: PullPlace] {
        if let placesCache { return placesCache }
        let loaded =
            defaults.data(forKey: Self.placesKey).flatMap { try? JSONDecoder().decode([String: PullPlace].self, from: $0) }
            ?? [:]
        placesCache = loaded
        return loaded
    }

    // MARK: Sections

    static let savedSectionIDs = ["pinned", "recents"]
    /// The sessions pinned in Cursor on this Mac.
    static let cursorSectionID = "cursor"

    /// Every sidebar section, in the order the viewer arranged them.
    var sectionIDs: [String] {
        orderSections(
            sectionOrder,
            ids: Self.savedSectionIDs + [Self.cursorSectionID] + customSections.map(\.id)
                + InboxSectionID.allCases.map(\.rawValue))
    }

    /// The sections the sidebar lists, in order.
    var shownSectionIDs: [String] {
        sectionIDs.filter { !hiddenSections.contains($0) }
    }

    func setSectionOrder(_ order: [String]) {
        sectionOrder = order
        defaults.set(order, forKey: "sectionOrder")
    }

    func setSectionHidden(_ id: String, _ hidden: Bool) {
        guard hiddenSections.contains(id) != hidden else { return }
        if hidden {
            hiddenSections.insert(id)
            inbox[id] = nil
            inboxErrors[id] = nil
            if sidebarSection == id { setSidebarSection(nil) }
        } else {
            hiddenSections.remove(id)
        }
        defaults.set(hiddenSections.sorted(), forKey: "hiddenSections")
        guard !hidden else { return }
        if id == Self.cursorSectionID { refreshSessions() } else { refreshInbox([id]) }
    }

    func addCustomSection() {
        let section = CustomSection()
        setCustomSections(customSections + [section])
        editingSectionID = section.id
    }

    func updateCustomSection(_ id: String, _ change: (inout CustomSection) -> Void) {
        setCustomSections(customSections.map { section in
            guard section.id == id else { return section }
            var changed = section
            change(&changed)
            return changed
        })
    }

    func deleteCustomSection(_ id: String) {
        setCustomSections(customSections.filter { $0.id != id })
        setSectionOrder(sectionOrder.filter { $0 != id })
        setSectionHidden(id, false)
        if sidebarSection == id { setSidebarSection(nil) }
        if editingSectionID == id { editingSectionID = nil }
    }

    private func setCustomSections(_ sections: [CustomSection]) {
        guard sections != customSections else { return }
        let old = Dictionary(customSections.map { ($0.id, $0.rules) }, uniquingKeysWith: { $1 })
        customSections = sections
        defaults.set(try? JSONEncoder().encode(sections), forKey: "customSections")
        let kept = Set(sections.map(\.id))
        for id in old.keys where !kept.contains(id) {
            inbox[id] = nil
            inboxErrors[id] = nil
        }
        let changed = sections.filter { old[$0.id] != $0.rules }.map(\.id)
        for id in changed {
            inbox[id] = nil
            inboxErrors[id] = nil
        }
        if !changed.isEmpty { refreshInbox(changed) }
    }

    /// What GitHub suggested for each lookup, kept for the session.
    @ObservationIgnored private var suggestionCache: [String: [String]] = [:]

    /// Candidates for the entry being typed in a custom section's rule field: people and repositories from
    /// the inbox first, then what GitHub knows. `listedRepos` scopes people and labels to the rule's
    /// repositories when it has any.
    func suggestions(_ kind: SuggestionKind, for text: String, listedRepos: [String]) async -> [String] {
        let known = inbox.values.flatMap(\.pulls)
        let seenRepos = known.map { "\($0.ref.owner)/\($0.ref.repo)" }
        let scope = suggestionRepos(listedRepos, seen: seenRepos)
        let candidates: [String]
        switch kind {
        case .people:
            let query = parsePeople(typedEntry(text)).first ?? ""
            let found = query.isEmpty ? [] : await remoteSuggestions("people|\(query)|\(scope)") {
                try await $0.peopleSuggestions(query, repos: scope)
            }
            candidates = known.compactMap(\.author?.login) + found
        case .repos:
            candidates = seenRepos + (await remoteSuggestions("repos") { try await $0.repoSuggestions() })
        case .labels:
            candidates = await remoteSuggestions("labels|\(scope)") { try await $0.labelSuggestions(scope) }
        }
        return matchSuggestions(candidates, text: text)
    }

    private func remoteSuggestions(
        _ key: String, _ fetch: (GitHubClient) async throws -> [String]
    ) async -> [String] {
        if let cached = suggestionCache[key] { return cached }
        guard let client, let found = try? await fetch(client) else { return [] }
        suggestionCache[key] = found
        return found
    }

    // MARK: Session

    /// Signs in according to `githubLoginMethod` (defaulting to auto-detection). What was kept from last time
    /// shows while the token is checked.
    func start() async {
        let askedCLI = cliToken
        cliToken = nil
        let probedCLIToken: String? =
            if let askedCLI {
                await askedCLI.value
            } else if Credentials.cliPath != nil {
                await Credentials.cliToken()
            } else {
                nil
            }
        detectedGitHubLogins = await Credentials.detectGitHubLogins(cliTokenResult: probedCLIToken, probeCLI: false)

        let explicitlySignedOut = defaults.bool(forKey: "signedOut")

        switch githubLoginMethod {
        case .auto:
            if let token = Credentials.environmentToken {
                await signIn(token: token, source: .environment)
            } else if !explicitlySignedOut, let token = probedCLIToken {
                await signIn(token: token, source: .cli)
            } else if !explicitlySignedOut, let token = Credentials.keychainToken() {
                await signIn(token: token, source: .keychain)
            } else {
                Logger.session.info("No sign-in to resume")
            }
        case .environment:
            if let token = Credentials.environmentToken {
                await signIn(token: token, source: .environment)
            }
        case .cli:
            if !explicitlySignedOut, let token = probedCLIToken {
                await signIn(token: token, source: .cli)
            }
        case .token:
            if !explicitlySignedOut, let token = Credentials.keychainToken() {
                await signIn(token: token, source: .keychain)
            }
        }
        if case .starting = session { session = .signedOut }
    }

    /// Re-probes available GitHub, Cursor, and fx login sources (for example when opening Settings → Logins).
    func refreshDetectedLogins() async {
        async let github = Credentials.detectGitHubLogins()
        async let fx: Void = refreshFXStatus()
        detectedGitHubLogins = await github
        cursorLocalDatabaseAvailable = CursorStore.hasLocalDatabase()
        cursorDesktopBridgeAvailable = !CursorDesktopBridge.discover().isEmpty
        _ = await fx
    }

    /// Changes the GitHub login method override and attempts to sign in with the newly selected source.
    func setGitHubLoginMethod(_ method: GitHubLoginMethod) async {
        githubLoginMethod = method
        defaults.set(method.rawValue, forKey: "githubLoginMethod")
        defaults.set(false, forKey: "signedOut")
        signInError = nil

        switch method {
        case .auto:
            await refreshDetectedLogins()
            if let token = Credentials.environmentToken {
                await signIn(token: token, source: .environment)
            } else if let token = await Credentials.cliToken() {
                await signIn(token: token, source: .cli)
            } else if let token = Credentials.keychainToken() {
                await signIn(token: token, source: .keychain)
            }
        case .cli:
            await signInWithCLI()
        case .token:
            if let token = Credentials.keychainToken() {
                await signIn(token: token, source: .keychain)
            }
        case .environment:
            if let token = Credentials.environmentToken {
                await signIn(token: token, source: .environment)
            } else {
                signInError = "GITHUB_TOKEN is not set in this process’s environment."
            }
        }
    }

    func removeGitHubKeychainToken() async {
        Credentials.deleteFromKeychain()
        await refreshDetectedLogins()
        if case .signedIn(_, .keychain) = session {
            if githubLoginMethod == .auto {
                await setGitHubLoginMethod(.auto)
            } else {
                forgetSession()
                session = .signedOut
            }
        }
    }

    func signInWithCLI() async {
        isSigningIn = true
        defer { isSigningIn = false }
        let asked = cliToken
        cliToken = nil
        var token = await asked?.value
        if token == nil { token = await Credentials.cliToken() }
        detectedGitHubLogins = await Credentials.detectGitHubLogins(cliTokenResult: token, probeCLI: false)
        guard let token else {
            Logger.session.notice("The GitHub CLI gave no token")
            signInError = detectedGitHubLogins.cliInstalled
                ? "The GitHub CLI is not signed in. Click Sign In… to run “gh auth login”, then check again."
                : "GitHub CLI (gh) was not found on this Mac."
            if case .starting = session { session = .signedOut }
            return
        }
        await signIn(token: token, source: .cli)
    }

    func signIn(pastedToken: String) async {
        let token = pastedToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return }
        // If another higher-priority method is detected under Auto, switch to Personal Access Token
        // so the user's explicit pasted token is respected on future launches.
        if githubLoginMethod == .auto,
           detectedGitHubLogins.hasEnvironmentToken || detectedGitHubLogins.cliAuthenticated
        {
            githubLoginMethod = .token
            defaults.set(GitHubLoginMethod.token.rawValue, forKey: "githubLoginMethod")
        }
        await signIn(token: token, source: .keychain)
    }

    private func signIn(token: String, source: TokenSource) async {
        isSigningIn = true
        defer { isSigningIn = false }
        let client = GitHubClient(token: token, cache: cache, api: githubAPIURL)
        if case .signedIn(let shown, _) = session, self.client == nil {
            await resume(as: shown, with: client)
            return
        }
        do {
            let viewer = try await client.viewer()
            Logger.session.notice("Signed in as \(viewer.login) with the \(source.rawValue, privacy: .public) token")
            if source == .keychain, !Credentials.saveToKeychain(token) {
                Logger.session.error("Could not save the token to the Keychain")
                showToast("Signed in, but the token could not be saved to the Keychain.")
            }
            if githubAPIURL == GitHubClient.defaultAPI {
                defaults.set(source.rawValue, forKey: "tokenSource")
                defaults.set(false, forKey: "signedOut")
            }
            if let shown = self.viewer, shown.login != viewer.login {
                // The token is now someone else's: what was kept was not theirs to see.
                Logger.session.notice("The token is \(viewer.login)'s, not \(shown.login)'s; dropping what was kept")
                await cache.removeAll()
                inbox = [:]
                inboxErrors = [:]
                pull = nil
                history.clear()
            }
            self.client = client
            signInError = nil
            session = .signedIn(viewer, source)
            detectedGitHubLogins = DetectedGitHubLogins(
                hasEnvironmentToken: Credentials.environmentToken != nil,
                cliInstalled: Credentials.cliPath != nil,
                cliAuthenticated: source == .cli ? true : detectedGitHubLogins.cliAuthenticated,
                hasKeychainToken: source == .keychain ? true : Credentials.keychainToken() != nil
            )
            refreshInbox()
            refreshSaved()
            if let pull { pull.reload() } else { restoreLastPull() }
        } catch {
            let rejected = (error as? GitHubError)?.status == 401
            if rejected {
                Logger.session.notice("GitHub rejected the \(source.rawValue, privacy: .public) token")
            } else {
                Logger.session.error("Could not check the \(source.rawValue, privacy: .public) token: \(error)")
            }
            if !rejected, case .signedIn = session {
                // GitHub could not be reached: keep showing what was kept, and try again on the next refresh.
                self.client = client
                showToast(error.localizedDescription)
                return
            }
            signInError = rejected ? "GitHub did not accept that token." : error.localizedDescription
            if rejected { forgetSession() }
            session = .signedOut
        }
    }

    /// Refreshes what was restored straight away, assuming the token is still the one it was fetched with,
    /// and checks that alongside: a rejected token ends the session, and another account's starts afresh.
    private func resume(as shown: Viewer, with client: GitHubClient) async {
        self.client = client
        refreshInbox()
        refreshSaved()
        if let pull { pull.reload() } else { restoreLastPull() }
        do {
            let viewer = try await client.viewer()
            guard viewer.login != shown.login else {
                Logger.session.notice("Resumed as \(viewer.login)")
                return
            }
            Logger.session.notice("The token is \(viewer.login)'s, not \(shown.login)'s; dropping what was kept")
            await cache.removeAll()
            inbox = [:]
            inboxErrors = [:]
            pull = nil
            history.clear()
            if case .signedIn(_, let source) = session { session = .signedIn(viewer, source) }
            refreshInbox()
            refreshSaved()
        } catch {
            if (error as? GitHubError)?.status == 401 {
                handleAuthFailure(error)
            } else {
                Logger.session.error("Could not check the token: \(error)")
                showToast(error.localizedDescription)
            }
        }
    }

    func signOut() {
        Logger.session.notice("Signed out")
        Credentials.deleteFromKeychain()
        defaults.removeObject(forKey: "tokenSource")
        defaults.set(true, forKey: "signedOut")
        defaults.removeObject(forKey: "lastPull")
        defaults.removeObject(forKey: Self.placesKey)
        setSaved(SavedPulls())
        forgetSession()
        session = .signedOut
        detectedGitHubLogins.hasKeychainToken = false
    }

    /// Drops everything shown and kept for the account that was signed in.
    private func forgetSession() {
        client = nil
        pull = nil
        history.clear()
        previewCache.removeAll()
        agentCache.removeAll()
        inbox = [:]
        inboxErrors = [:]
        suggestionCache = [:]
        let cache = cache
        Task { await cache.removeAll() }
    }

    // MARK: Inbox

    /// Loads the sections with these ids, or all of them for nil. Before a token is at hand, only what was
    /// kept shows.
    func refreshInbox(_ ids: [String]? = nil, asked: Bool = false) {
        let client = client
        let kept = keptClient
        let wanted = { (id: String) in !self.hiddenSections.contains(id) && (ids?.contains(id) ?? true) }
        let builtIn = InboxSectionID.allCases.filter { wanted($0.rawValue) }
        let custom = customSections.filter { !$0.rules.isEmpty && wanted($0.id) }
        guard !builtIn.isEmpty || !custom.isEmpty else { return }
        if client != nil { inboxLoading = true }
        if client != nil, asked { sidebarRefreshAsked = true }
        if client != nil, ids == nil { inboxRefreshedAt = .now }
        Task {
            // The searches run side by side; each section fills in as it arrives.
            await withTaskGroup(of: Void.self) { group in
                for id in builtIn {
                    group.addTask { @MainActor in
                        await self.fill(id.rawValue, from: client, kept: kept) { try await $0.inboxSection(id) }
                    }
                }
                for section in custom {
                    group.addTask { @MainActor in
                        await self.fill(section.id, from: client, kept: kept) {
                            try await $0.inboxSection(section)
                        } isCurrent: {
                            // Rules changed while this was loading; a newer request is on its way.
                            self.customSections.first { $0.id == section.id }?.rules == section.rules
                        }
                    }
                }
            }
            if client != nil { inboxLoading = false }
            if !savedLoading { sidebarRefreshAsked = false }
        }
    }

    /// Shows the section as it was kept, if it is not showing yet, then as GitHub has it now.
    private func fill(
        _ id: String, from client: GitHubClient?, kept: GitHubClient,
        _ fetch: (GitHubClient) async throws -> InboxSection, isCurrent: () -> Bool = { true }
    ) async {
        if inbox[id] == nil, let section = try? await fetch(kept), inbox[id] == nil, isCurrent() {
            inbox[id] = section
            coalesceSavedSessions(animated: false)
        }
        guard let client else { return }
        do {
            let section = try await fetch(client)
            guard isCurrent() else { return }
            withSidebarAnimation(if: inbox[id] != nil) {
                inbox[id] = section
                coalesceSavedSessions(animated: false)
            }
            inboxErrors[id] = nil
        } catch {
            Logger.session.error("Could not load the inbox section \(id, privacy: .public): \(error)")
            inboxErrors[id] = error.localizedDescription
            handleAuthFailure(error)
        }
    }

    // MARK: Pinned and recent

    func visit(_ pull: PullSummary) {
        setSaved(saved.visiting(pull).coalescingSessions(with: [pull]))
    }

    func visit(_ session: CursorSession) {
        setSaved(saved.visiting(session).coalescingSessions(with: knownPulls))
    }

    func togglePin(_ pull: PullSummary) {
        setSaved(saved.togglingPin(pull))
    }

    func togglePin(_ session: CursorSession) {
        setSaved(saved.togglingPin(session))
    }

    func reorderPins(_ order: [String]) {
        // The drag gesture already animated the rows into `order`.
        setSaved(saved.reorderingPins(order), animated: false)
    }

    private func setSaved(_ new: SavedPulls, animated: Bool = true) {
        guard new != saved else { return }
        withSidebarAnimation(if: animated) { saved = new }
        defaults.set(try? JSONEncoder().encode(new), forKey: "savedPulls")
    }

    static let sidebarAnimation = Animation.snappy(duration: 0.25)

    /// Animates sidebar additions, removals, and pins while leaving initial loads and reduced motion un-animated.
    private func withSidebarAnimation(if animated: Bool = true, _ change: () -> Void) {
        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            withAnimation(Self.sidebarAnimation, change)
        } else {
            change()
        }
    }

    /// Closes or reopens a pull request. The open one shows the change at once; elsewhere it follows from GitHub.
    func setClosed(_ pull: PullSummary, _ closed: Bool) {
        if let open = self.pull, open.ref == pull.ref { return open.setClosed(closed) }
        changeState(of: pull, .closed(closed), current: pull.state == .closed)
    }

    /// Makes a pull request a draft, or ready for review, as `setClosed` does.
    func setDraft(_ pull: PullSummary, _ draft: Bool) {
        if let open = self.pull, open.ref == pull.ref { return open.setDraft(draft) }
        changeState(of: pull, .draft(draft), current: pull.isDraft)
    }

    /// Updates the title shown in the sidebar lists right away while a rename is in flight (or rolls it back).
    func applyTitle(_ title: String, to ref: PullRef) {
        var updatedInbox = inbox
        var changedInbox = false
        for (key, var section) in updatedInbox {
            var sectionChanged = false
            for index in section.pulls.indices where section.pulls[index].ref == ref {
                section.pulls[index].title = title
                sectionChanged = true
            }
            if sectionChanged {
                updatedInbox[key] = section
                changedInbox = true
            }
        }
        if changedInbox { inbox = updatedInbox }
        let updatedSaved = saved.renaming(ref, to: title)
        if updatedSaved != saved { setSaved(updatedSaved, animated: false) }
    }

    /// Renames a pull request on GitHub, updating open and sidebar titles optimistically.
    @discardableResult
    func rename(_ pull: PullSummary, to title: String) async -> Bool {
        if let open = self.pull, open.ref == pull.ref { return await open.rename(title) }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, pull.viewerCanUpdate == true else { return false }
        if trimmed == pull.title { return true }
        guard let client else { return false }
        let previous = pull.title
        applyTitle(trimmed, to: pull.ref)
        do {
            try await client.send(.rename(title: trimmed), to: pull.ref)
            await invalidate([.inbox, .saved], for: pull.ref)
            return true
        } catch {
            applyTitle(previous, to: pull.ref)
            Logger.session.error("Could not rename \(pull.ref): \(error)")
            handleAuthFailure(error)
            showToast(error.localizedDescription)
            return false
        }
    }

    /// Which way each state change on a pull request that isn't open was asked for last, while it is on its way.
    @ObservationIgnored private var stateChanges: [String: Bool] = [:]

    /// Sends the latest of quick changes only, one at a time, as the open pull request does.
    private func changeState(of pull: PullSummary, _ change: PullChange, current: Bool) {
        guard let client, let (key, on) = change.toggle else { return }
        let id = "\(pull.id) \(key)"
        let sending = stateChanges[id] != nil
        stateChanges[id] = on
        guard !sending else { return }
        Task {
            let (sent, error) = await sendLatest(from: current, wanted: { stateChanges[id] ?? current }) {
                try await client.send(change.turned($0), to: pull.ref)
            }
            stateChanges[id] = nil
            if let error {
                Logger.session.error("Could not change the state of \(pull.ref): \(error)")
                handleAuthFailure(error)
                showToast(error.localizedDescription)
            }
            if sent != current { await invalidate(change.affects, for: pull.ref) }
        }
    }

    /// Loads again what a change to a pull request on GitHub made out of date: the lists, and the pull request
    /// itself if it is the one open.
    func invalidate(_ records: Set<Record>, for ref: PullRef) async {
        if records.contains(.inbox) { refreshInbox() }
        if records.contains(.saved) { refreshSaved() }
        if let pull, pull.ref == ref { await pull.loadAgain(records) }
    }

    /// Brings pinned and recent pull requests up to date; any GitHub cannot find stay as they were.
    func refreshSaved(asked: Bool = false) {
        guard let client, !saved.ids.isEmpty else { return }
        let ids = saved.ids
        savedLoading = true
        if asked { sidebarRefreshAsked = true }
        Task {
            do {
                let fresh = try await client.summaries(ids)
                setSaved(saved.refreshed(with: fresh).coalescingSessions(with: knownPulls + fresh))
            } catch {
                Logger.session.error("Could not refresh pinned and recent pull requests: \(error)")
                handleAuthFailure(error)
            }
            savedLoading = false
            if !inboxLoading { sidebarRefreshAsked = false }
        }
    }

    @ObservationIgnored private var inboxRefreshedAt: ContinuousClock.Instant?
    @ObservationIgnored private var notificationsTag: String?
    @ObservationIgnored private var notificationsCheckedAt: ContinuousClock.Instant?
    /// GitHub asks for its notifications no more often than this, or than its answers say.
    @ObservationIgnored private var notificationsInterval: Duration = .seconds(60)
    /// Set once GitHub refuses to show the token's notifications, so it stops being asked.
    @ObservationIgnored private var notificationsRefused = false

    /// Refreshes the inbox as soon as the viewer has a new notification, which GitHub sends for review requests,
    /// comments, reviews and pushes on what they follow, and when it was last refreshed longer ago than `staleAfter`.
    func checkInbox(staleAfter: Duration = .seconds(120)) async {
        guard let client else { return }
        let now = ContinuousClock.now
        if inboxRefreshedAt.map({ $0.duration(to: now) > staleAfter }) ?? true {
            refreshInbox()
            refreshSaved()
            return
        }
        let due = notificationsCheckedAt.map { $0.duration(to: now) >= notificationsInterval } ?? true
        guard due, !notificationsRefused else { return }
        notificationsCheckedAt = now
        do {
            let answer = try await client.notificationsTag(since: notificationsTag)
            notificationsInterval = .seconds(max(60, answer.pollInterval ?? 0))
            let previous = notificationsTag
            notificationsTag = answer.etag
            guard previous != nil, answer.etag != previous else { return }
            Logger.session.info("A notification came; refreshing the inbox")
            refreshInbox()
            refreshSaved()
        } catch {
            if let status = (error as? GitHubError)?.status, status == 403 || status == 404 {
                Logger.session.notice("GitHub won't show this token's notifications; the inbox refreshes on a timer")
                notificationsRefused = true
            } else {
                Logger.session.debug("Could not ask for notifications: \(error)")
            }
        }
    }

    func summary(for ref: PullRef) -> PullSummary? {
        for section in inbox.values {
            if let match = section.pulls.first(where: { $0.ref == ref }) { return match }
        }
        return (saved.pinnedPulls + saved.recentPulls).first { $0.ref == ref }
    }

    /// Every pull request currently known to the sidebar, for matching against local Cursor sessions.
    var knownPulls: [PullSummary] {
        saved.pinnedPulls + saved.recentPulls + inbox.values.flatMap(\.pulls)
    }

    /// The local Cursor session working on `pull`, if any.
    func session(for pull: PullSummary) -> CursorSession? {
        guard let sessions else { return nil }
        return ReviewCore.session(for: pull, in: sessions)
    }

    /// Cursor sessions that are neither pinned nor matched to an open pull request.
    var inDevelopmentSessions: [CursorSession]? {
        guard let sessions else { return nil }
        return saved.withoutPinned(sessionsWithoutPull(sessions, pulls: knownPulls))
    }

    // MARK: Cursor sessions

    /// The sessions pinned in Cursor; nil until first read.
    private(set) var sessions: [CursorSession]?
    /// Whether Cursor's local Desktop Bridge is currently running and accepting messages.
    private(set) var desktopBridgeAvailable = false

    func refreshSessions() {
        Task {
            let (found, bridge) = await Task.detached(priority: .utility) {
                (CursorStore.pinnedSessions(), !CursorDesktopBridge.discover().isEmpty)
            }.value
            desktopBridgeAvailable = bridge
            if found != sessions { withSidebarAnimation(if: sessions != nil) { sessions = found } }
            setSaved(saved.refreshed(withSessions: found).coalescingSessions(with: knownPulls), animated: false)
        }
    }

    private func coalesceSavedSessions(animated: Bool = true) {
        setSaved(saved.coalescingSessions(with: knownPulls), animated: animated)
    }

    @discardableResult
    private func openSession(_ id: String) -> Bool {
        guard let session = sessions?.first(where: { $0.id == id }) ?? saved.session(for: id) else { return false }
        visit(session)
        pull = PullModel(session: session, app: self)
        defaults.set(PullRef.session(id).description, forKey: "lastPull")
        pull?.reload()
        return true
    }

    // MARK: Pull request

    var backTarget: NavigationLocation? { history.back.last(where: isReachable) }
    var forwardTarget: NavigationLocation? { history.forward.last(where: isReachable) }
    var canGoBack: Bool { backTarget != nil }
    var canGoForward: Bool { forwardTarget != nil }

    func navigationLabel(for location: NavigationLocation) -> String {
        if location.pull == pull?.ref, let file = location.file {
            let name = (file as NSString).lastPathComponent
            if let line = location.line { return "\(name):\(line)" }
            return name
        }
        if let id = location.pull.sessionID {
            return sessions?.first(where: { $0.id == id })?.name ?? saved.session(for: id)?.name ?? "Session"
        }
        return "#\(location.pull.number)"
    }

    private func isReachable(_ location: NavigationLocation) -> Bool {
        guard let id = location.pull.sessionID else { return true }
        return sessions?.first(where: { $0.id == id }) != nil || saved.session(for: id) != nil
    }

    /// Records a Go-to-Definition (or similar) code jump so Back returns to the exact origin file and line.
    func recordNavigationJump(fromFile: String, fromLine: Int?, toFile: String, toLine: Int?) {
        guard let ref = pull?.ref else { return }
        history.replaceCurrent(NavigationLocation(pull: ref, file: fromFile, line: fromLine))
        history.visit(NavigationLocation(pull: ref, file: toFile, line: toLine))
    }

    func goBack() {
        guard let target = history.goBack(where: isReachable) else { return }
        navigate(to: target)
    }

    func goForward() {
        guard let target = history.goForward(where: isReachable) else { return }
        navigate(to: target)
    }

    private func navigate(to location: NavigationLocation) {
        if pull?.ref != location.pull {
            open(location.pull, recordHistory: false)
        }
        if let file = location.file, let pull {
            let position: InitialPosition = location.line.map { .line($0) } ?? .automatic
            pull.navigateToFile(file, position: position)
        }
    }

    func open(_ ref: PullRef?) {
        open(ref, recordHistory: true)
    }

    private func open(_ ref: PullRef?, recordHistory: Bool) {
        let outgoing = pull?.ref
        guard let ref, viewer != nil else {
            if let outgoing {
                previewCache.touch(outgoing, activeKey: nil)
                agentCache.touch(outgoing, activeKey: nil)
            }
            pull = nil
            return
        }
        if pull?.ref == ref { return }
        if let outgoing {
            previewCache.touch(outgoing, activeKey: ref)
            agentCache.touch(outgoing, activeKey: ref)
        }
        if let id = ref.sessionID {
            if openSession(id), recordHistory {
                history.visit(NavigationLocation(pull: ref))
            }
            return
        }
        if recordHistory { history.visit(NavigationLocation(pull: ref)) }
        pull = PullModel(ref: ref, app: self)
        defaults.set(ref.description, forKey: "lastPull")
        pull?.reload()
    }

    private func restoreLastPull() {
        guard pull == nil, let saved = defaults.string(forKey: "lastPull") else { return }
        open(PullRef(parsing: saved))
    }

    func refresh() {
        refreshInbox(asked: true)
        refreshSaved(asked: true)
        refreshSessions()
        pull?.refresh()
    }

    // MARK: Feedback

    func showToast(_ message: String, kind: Toast.Kind = .warning) {
        Logger.session.info("Told the user: \(message)")
        let toast = Toast(message: message, kind: kind)
        self.toast = toast
        toastTask?.cancel()
        toastTask = Task {
            try? await Task.sleep(for: .seconds(kind == .success ? 3 : 6))
            if !Task.isCancelled, self.toast == toast { self.toast = nil }
        }
    }

    /// A rejected token means the session is over, whatever the user was doing.
    func handleAuthFailure(_ error: Error) {
        guard (error as? GitHubError)?.status == 401, client != nil else { return }
        Logger.session.notice("GitHub rejected the token; the session has ended")
        forgetSession()
        signInError = "Your GitHub session has ended. Sign in again."
        session = .signedOut
    }
}
