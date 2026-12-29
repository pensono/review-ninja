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
        didSet {
            MarkdownImageLoader.shared.setClient(client)
            replaceEventSubscriptionPool(for: client)
        }
    }
    /// Manages GitHub Event Streams subscriptions with bounded LRU retention, ownership tracking, and cleanup.
    @ObservationIgnored private(set) var eventSubscriptions: EventSubscriptionPool?
    /// Incremented whenever `eventSubscriptions` is created or torn down so active PR watchers rebind cleanly.
    private(set) var eventSubscriptionsGeneration = 0
    @ObservationIgnored private let githubAPIURL: URL
    @ObservationIgnored let cache: ResponseCache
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
    /// Whether the Triage dashboard is currently shown in the detail pane.
    private(set) var showingTriage = false
    /// Configurable pull request lists shown on the Triage dashboard.
    private(set) var triageLists: [TriageList]
    /// Currently selected Triage list tab ID, persisted across navigation.
    private(set) var selectedTriageListID: String?
    /// Hide already-pinned pull requests inside Triage to focus on untriaged ones.
    private(set) var triageHidePinned: Bool
    /// Row density for Triage pull request lists (two-line comfortable or single-line compact).
    private(set) var triageRowStyle: TriageRowStyle
    /// By `TriageList.id`.
    private(set) var triageResults: [String: InboxSection] = [:]
    private(set) var triageErrors: [String: String] = [:]
    private(set) var triageLoading = false
    private(set) var triageRefreshAsked = false
    @ObservationIgnored private var triageRefreshedAt: Date?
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
        triageLists =
            defaults.data(forKey: "triageLists").flatMap { try? JSONDecoder().decode([TriageList].self, from: $0) }
            ?? []
        selectedTriageListID = defaults.string(forKey: "selectedTriageListID")
        triageHidePinned = defaults.bool(forKey: "triageHidePinned")
        triageRowStyle =
            defaults.string(forKey: "triageRowStyle").flatMap(TriageRowStyle.init(rawValue:)) ?? .comfortable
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
            MainActor.assumeIsolated {
                self?.pull?.rememberScroll()
                self?.shutdownEventSubscriptionsBeforeTermination()
            }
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
                history.visit(.pull(ref))
            }
            return
        }
        let model = PullModel(ref: ref, app: self)
        if let detail = waitForKept({ try await kept.pull(ref) }) { model.restore(detail) }
        pull = model
        history.visit(.pull(ref))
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

    /// A suggestion shown in a token or rule dropdown, optionally enriched with display name, avatar, color, and group.
    struct SuggestionItem: Identifiable, Hashable {
        var value: String
        var name: String?
        var avatarURL: URL?
        var color: String?
        var group: ReviewerCandidate.Group?
        var id: String { value.lowercased() }
    }

    /// What GitHub suggested for each lookup, kept for the session.
    @ObservationIgnored private var suggestionCache: [String: [String]] = [:]
    @ObservationIgnored private var repoPeopleCache: [String: [ReviewerCandidate]] = [:]
    @ObservationIgnored private var githubUserSearchCache: [String: [ReviewerCandidate]] = [:]
    private var repoLabelsCache: [String: [PullLabel]] = [:]

    /// Pulls known to the app, ordered most recently updated first (with recently visited pulls prioritized).
    private var pullsByRecency: [PullSummary] {
        var byID: [String: (pull: PullSummary, rank: Date)] = [:]
        func record(_ pull: PullSummary, boost: TimeInterval = 0) {
            let score = pull.updatedAt.addingTimeInterval(boost)
            if let existing = byID[pull.id], existing.rank >= score { return }
            byID[pull.id] = (pull, score)
        }
        // Most recently visited pulls get a gentle tie-breaker / recency boost in visit order.
        for (idx, pull) in saved.recentPulls.enumerated() {
            record(pull, boost: TimeInterval(max(0, 100 - idx)) * 60)
        }
        for pull in saved.pinnedPulls { record(pull) }
        for section in inbox.values {
            for pull in section.pulls { record(pull) }
        }
        for section in triageResults.values {
            for pull in section.pulls { record(pull) }
        }
        return byID.values.sorted { $0.rank > $1.rank }.map(\.pull)
    }

    /// Synchronously builds quick suggestions from local pulls and already-cached remote lookups
    /// so inline pickers render at their steady height on frame 0 without a delayed layout jump.
    func cachedSuggestionItems(_ kind: SuggestionKind, listedRepos: [String]) -> [SuggestionItem] {
        let recent = pullsByRecency
        let recentUniqueRepos = uniqueRecentRepos(from: recent)
        let scope = concreteScope(listedRepos: listedRepos, fallback: recentUniqueRepos)
        let scopeKey = scope.map { $0.lowercased() }.joined(separator: ",")
        return buildSuggestionItems(
            kind,
            text: "",
            excluding: [],
            recent: recent,
            recentUniqueRepos: recentUniqueRepos,
            repoCandidates: repoPeopleCache[scopeKey] ?? [],
            globalCandidates: [],
            remoteRepoEntries: suggestionCache["repos"] ?? [],
            remoteLabels: repoLabelsCache[scopeKey] ?? []
        )
    }

    /// Candidates for a rule or triage token field, ordered by recency: recently active repositories and
    /// people from the app first, grouped into team/org members, repo participants, and other GitHub users.
    /// `listedRepos` scopes people and labels to the rule's repositories when it has any.
    func suggestionItems(
        _ kind: SuggestionKind,
        for text: String,
        listedRepos: [String],
        excluding: [String] = []
    ) async -> [SuggestionItem] {
        let recent = pullsByRecency
        let recentUniqueRepos = uniqueRecentRepos(from: recent)
        let scope = concreteScope(listedRepos: listedRepos, fallback: recentUniqueRepos)
        let scopeKey = scope.map { $0.lowercased() }.joined(separator: ",")
        switch kind {
        case .people:
            let query = typedEntry(text)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let stripped = query.hasPrefix("@") ? String(query.dropFirst()) : query
            async let repoTask: [ReviewerCandidate] = remoteRepoPeople(scopeKey) {
                try await $0.repoPeopleCandidates(scope)
            }
            async let globalTask: [ReviewerCandidate] =
                stripped.isEmpty
                ? []
                : remoteGitHubUsers(stripped.lowercased()) {
                    try await $0.searchGitHubUsers(stripped, includeBots: true)
                }
            let (repoCandidates, globalCandidates) = await (repoTask, globalTask)
            return buildSuggestionItems(
                kind,
                text: text,
                excluding: excluding,
                recent: recent,
                recentUniqueRepos: recentUniqueRepos,
                repoCandidates: repoCandidates,
                globalCandidates: globalCandidates,
                remoteRepoEntries: [],
                remoteLabels: []
            )
        case .repos:
            let remote = await remoteSuggestions("repos") { try await $0.repoSuggestions() }
            return buildSuggestionItems(
                kind,
                text: text,
                excluding: excluding,
                recent: recent,
                recentUniqueRepos: recentUniqueRepos,
                repoCandidates: [],
                globalCandidates: [],
                remoteRepoEntries: remote,
                remoteLabels: []
            )
        case .labels:
            let remote = await remoteRepoLabels(scopeKey) { try await $0.repoLabels(scope) }
            return buildSuggestionItems(
                kind,
                text: text,
                excluding: excluding,
                recent: recent,
                recentUniqueRepos: recentUniqueRepos,
                repoCandidates: [],
                globalCandidates: [],
                remoteRepoEntries: [],
                remoteLabels: remote
            )
        }
    }

    private func uniqueRecentRepos(from recent: [PullSummary]) -> [String] {
        var seen = Set<String>()
        return recent.map { "\($0.ref.owner)/\($0.ref.repo)" }
            .filter { seen.insert($0.lowercased()).inserted }
    }

    private func buildSuggestionItems(
        _ kind: SuggestionKind,
        text: String,
        excluding: [String],
        recent: [PullSummary],
        recentUniqueRepos: [String],
        repoCandidates: [ReviewerCandidate],
        globalCandidates: [ReviewerCandidate],
        remoteRepoEntries: [String],
        remoteLabels: [PullLabel]
    ) -> [SuggestionItem] {
        switch kind {
        case .people:
            let query = typedEntry(text)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let stripped = query.hasPrefix("@") ? String(query.dropFirst()) : query

            // Record recency order from local pulls so recent teammates/collaborators float to the top
            // within their group while preserving team vs participant grouping.
            var recencyRank: [String: Int] = [:]
            var localAuthors: [String: Actor] = [:]
            for pull in recent {
                guard let author = pull.author else { continue }
                let key = author.searchLogin.lowercased()
                if recencyRank[key] == nil {
                    recencyRank[key] = recencyRank.count
                    localAuthors[key] = author
                }
            }

            // Merge all candidates keyed by lowercased login; `.org` > `.participant` > `.github`.
            func priority(_ g: ReviewerCandidate.Group) -> Int {
                switch g {
                case .org: 0
                case .participant: 1
                case .github: 2
                }
            }
            var merged: [ReviewerCandidate] = []
            var indexByKey: [String: Int] = [:]
            func merge(_ candidate: ReviewerCandidate) {
                let key = candidate.login.lowercased()
                guard !key.isEmpty else { return }
                if let idx = indexByKey[key] {
                    if priority(candidate.group) < priority(merged[idx].group) {
                        merged[idx].group = candidate.group
                    }
                    if merged[idx].name == nil { merged[idx].name = candidate.name }
                    if merged[idx].avatarURL == nil { merged[idx].avatarURL = candidate.avatarURL }
                } else {
                    indexByKey[key] = merged.count
                    merged.append(candidate)
                }
            }

            for candidate in repoCandidates { merge(candidate) }
            if let viewer {
                merge(
                    ReviewerCandidate(
                        login: viewer.login, name: viewer.name, avatarURL: viewer.avatarURL, group: .org))
            }
            for pull in recent {
                if let author = pull.author {
                    // Local PR authors already in `.org` stay in `.org`; otherwise `.participant`.
                    merge(
                        ReviewerCandidate(
                            login: author.searchLogin, avatarURL: author.avatarURL, group: .participant))
                }
            }
            for candidate in globalCandidates { merge(candidate) }

            let taken = Set(
                excluding.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                    + text.split(separator: ",", omittingEmptySubsequences: false).dropLast().map {
                        let trimmed = $0.trimmingCharacters(in: .whitespaces)
                        return (trimmed.hasPrefix("@") ? String(trimmed.dropFirst()) : trimmed).lowercased()
                    }
            )
            let hasQuery = !stripped.isEmpty

            func rankGroup(_ group: ReviewerCandidate.Group, limit: Int) -> [SuggestionItem] {
                let scored: [(index: Int, score: Int, recency: Int, candidate: ReviewerCandidate)] =
                    merged.enumerated().compactMap { index, candidate in
                        guard candidate.group == group else { return nil }
                        let key = candidate.login.lowercased()
                        guard !taken.contains(key) else { return nil }
                        guard let score = reviewerMatchScore(stripped, candidate) else { return nil }
                        let rec = recencyRank[key] ?? Int.max
                        return (index, score, rec, candidate)
                    }
                let ordered = scored.sorted { a, b in
                    if hasQuery && a.score != b.score { return a.score > b.score }
                    if a.recency != b.recency { return a.recency < b.recency }
                    return a.index < b.index
                }
                return ordered.prefix(limit).map { entry in
                    let c = entry.candidate
                    let fallbackAvatar =
                        c.avatarURL
                        ?? localAuthors[c.login.lowercased()]?.avatarURL
                        ?? {
                            if c.login.lowercased().hasSuffix("[bot]") {
                                let appName = String(c.login.dropLast(5))
                                return appName.isEmpty
                                    ? nil : URL(string: "https://github.com/apps/\(appName).png?size=64")
                            }
                            return c.login.contains("[")
                                ? nil : URL(string: "https://github.com/\(c.login).png?size=64")
                        }()
                    return SuggestionItem(
                        value: c.login,
                        name: c.name,
                        avatarURL: fallbackAvatar,
                        group: c.group
                    )
                }
            }

            let orgItems = rankGroup(.org, limit: 20)
            let participantItems = rankGroup(.participant, limit: 10)
            let githubItems = hasQuery ? rankGroup(.github, limit: 6) : []
            return orgItems + participantItems + githubItems
        case .repos:
            let remoteOrgs = remoteRepoEntries.filter { isOrgScope($0) }
            let remoteRepos = remoteRepoEntries.filter { !isOrgScope($0) }

            // Order organizations by recency of repos in `recentUniqueRepos`, then remote order.
            let knownOrgSet = Set(remoteOrgs.map { $0.lowercased() })
            var orderedOrgs: [String] = []
            var seenOrgs = Set<String>()
            for repo in recentUniqueRepos {
                if let owner = repo.split(separator: "/", maxSplits: 1).first {
                    let orgEntry = "\(owner)/*"
                    let key = orgEntry.lowercased()
                    if knownOrgSet.contains(key), seenOrgs.insert(key).inserted {
                        orderedOrgs.append(orgEntry)
                    }
                }
            }
            for org in remoteOrgs where seenOrgs.insert(org.lowercased()).inserted {
                orderedOrgs.append(org)
            }

            let combinedText = excluding.isEmpty ? text : "\(excluding.joined(separator: ", ")), \(text)"
            let matchedOrgs = matchSuggestions(orderedOrgs, text: combinedText, limit: 12)
            let matchedRepos = matchSuggestions(recentUniqueRepos + remoteRepos, text: combinedText, limit: 18)
            return (matchedOrgs + matchedRepos).map { SuggestionItem(value: $0) }
        case .labels:
            // Merge labels seen on recent PRs first (for recency), then all repo labels, preserving colors.
            var colorByKey: [String: String] = [:]
            var orderedNames: [String] = []
            var seenNames: Set<String> = []
            func recordLabel(_ label: PullLabel) {
                let key = label.name.lowercased()
                if colorByKey[key] == nil, let color = label.color, !color.isEmpty {
                    colorByKey[key] = color
                }
                if seenNames.insert(key).inserted {
                    orderedNames.append(label.name)
                }
            }
            for pull in recent {
                for label in pull.labels ?? [] { recordLabel(label) }
            }
            for label in remoteLabels { recordLabel(label) }
            let combinedText = excluding.isEmpty ? text : "\(excluding.joined(separator: ", ")), \(text)"
            return matchSuggestions(orderedNames, text: combinedText, limit: 15).map { name in
                SuggestionItem(value: name, color: colorByKey[name.lowercased()])
            }
        }
    }

    /// Looks up a GitHub avatar URL for `login` from viewer, cached PR authors, cached people suggestions,
    /// or falls back to GitHub's standard avatar redirect URL.
    func avatarURL(for login: String) -> URL? {
        let key = login.lowercased()
        if let viewer, viewer.login.lowercased() == key, let url = viewer.avatarURL {
            return url
        }
        for pull in pullsByRecency {
            if let author = pull.author,
                author.searchLogin.lowercased() == key || author.login.lowercased() == key,
                let url = author.avatarURL
            {
                return url
            }
        }
        for candidates in repoPeopleCache.values {
            if let url = candidates.first(where: { $0.login.lowercased() == key })?.avatarURL {
                return url
            }
        }
        if key.hasSuffix("[bot]") {
            let appName = String(login.dropLast(5))
            if !appName.isEmpty {
                return URL(string: "https://github.com/apps/\(appName).png?size=40")
            }
        }
        return URL(string: "https://github.com/\(login).png?size=40")
    }

    /// Looks up the GitHub hex color for a label name from cached repo labels or known PR summaries.
    func labelColor(for name: String, listedRepos: [String]) -> String? {
        let key = name.lowercased()
        let scope = labelScope(listedRepos: listedRepos)
        let scopeKey = scope.map { $0.lowercased() }.joined(separator: ",")
        if let match = repoLabelsCache[scopeKey]?.first(where: { $0.name.lowercased() == key })?.color {
            return match
        }
        for labels in repoLabelsCache.values {
            if let match = labels.first(where: { $0.name.lowercased() == key })?.color {
                return match
            }
        }
        for pull in pullsByRecency {
            if let match = pull.labels?.first(where: { $0.name.lowercased() == key })?.color {
                return match
            }
        }
        return nil
    }

    /// Preloads repo labels (and colors) for `listedRepos` when not already cached.
    func ensureRepoLabels(listedRepos: [String]) async {
        let scope = labelScope(listedRepos: listedRepos)
        guard !scope.isEmpty else { return }
        let scopeKey = scope.map { $0.lowercased() }.joined(separator: ",")
        _ = await remoteRepoLabels(scopeKey) { try await $0.repoLabels(scope) }
    }

    private func concreteScope(listedRepos: [String], fallback: [String]) -> [String] {
        var resolved: [String] = []
        var seen = Set<String>()
        for entry in listedRepos {
            if let org = orgScopeName(entry) {
                let prefix = "\(org.lowercased())/"
                for repo in fallback where repo.lowercased().hasPrefix(prefix) {
                    if seen.insert(repo.lowercased()).inserted { resolved.append(repo) }
                }
            } else if seen.insert(entry.lowercased()).inserted {
                resolved.append(entry)
            }
        }
        return Array((resolved.isEmpty ? fallback : resolved).prefix(5))
    }

    private func labelScope(listedRepos: [String]) -> [String] {
        var seen = Set<String>()
        let recent = pullsByRecency
            .map { "\($0.ref.owner)/\($0.ref.repo)" }
            .filter { seen.insert($0.lowercased()).inserted }
        return concreteScope(listedRepos: listedRepos, fallback: recent)
    }

    func suggestions(
        _ kind: SuggestionKind,
        for text: String,
        listedRepos: [String],
        excluding: [String] = []
    ) async -> [String] {
        await suggestionItems(kind, for: text, listedRepos: listedRepos, excluding: excluding).map(\.value)
    }

    private func remoteSuggestions(
        _ key: String, _ fetch: (GitHubClient) async throws -> [String]
    ) async -> [String] {
        if let cached = suggestionCache[key] { return cached }
        guard let client, let found = try? await fetch(client) else { return [] }
        suggestionCache[key] = found
        return found
    }

    private func remoteRepoLabels(
        _ key: String, _ fetch: (GitHubClient) async throws -> [PullLabel]
    ) async -> [PullLabel] {
        if let cached = repoLabelsCache[key] { return cached }
        guard let client, let found = try? await fetch(client) else { return [] }
        repoLabelsCache[key] = found
        return found
    }

    private func remoteRepoPeople(
        _ key: String, _ fetch: (GitHubClient) async throws -> [ReviewerCandidate]
    ) async -> [ReviewerCandidate] {
        if let cached = repoPeopleCache[key] { return cached }
        guard let client, let found = try? await fetch(client) else { return [] }
        repoPeopleCache[key] = found
        return found
    }

    private func remoteGitHubUsers(
        _ key: String, _ fetch: (GitHubClient) async throws -> [ReviewerCandidate]
    ) async -> [ReviewerCandidate] {
        if let cached = githubUserSearchCache[key] { return cached }
        guard let client, let found = try? await fetch(client) else { return [] }
        githubUserSearchCache[key] = found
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
            if showingTriage {
                refreshTriage()
            } else if let pull {
                pull.reload()
            } else {
                restoreLastPull()
            }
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
        if showingTriage {
            refreshTriage()
        } else if let pull {
            pull.reload()
        } else {
            restoreLastPull()
        }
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
        triageResults = [:]
        triageErrors = [:]
        triageRefreshedAt = nil
        showingTriage = false
        suggestionCache = [:]
        repoPeopleCache = [:]
        githubUserSearchCache = [:]
        repoLabelsCache = [:]
        for task in reviewerCandidatesTasks.values { task.cancel() }
        reviewerCandidatesTasks = [:]
        let cache = cache
        Task { await cache.removeAll() }
    }

    private func replaceEventSubscriptionPool(for client: GitHubClient?) {
        let previous = eventSubscriptions
        if let previous {
            Task.detached { await previous.shutdown() }
        }
        if let client {
            let ledger = UserDefaultsEventSubscriptionLedger(
                defaults: defaults,
                scopeKey: client.eventSubscriptionScopeKey
            )
            let pool = EventSubscriptionPool(transport: client, ledger: ledger)
            eventSubscriptions = pool
            Task.detached { await pool.reapOrphansIfNeeded() }
        } else {
            eventSubscriptions = nil
        }
        eventSubscriptionsGeneration &+= 1
    }

    /// Best-effort bounded cleanup of Review Ninja-owned Event Streams subscriptions on normal app quit.
    /// Any subscription that could not be deleted before exit remains in the persisted ledger and is reaped on launch.
    private func shutdownEventSubscriptionsBeforeTermination() {
        guard let pool = eventSubscriptions else { return }
        eventSubscriptions = nil
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            await pool.shutdown()
            done.signal()
        }
        _ = done.wait(timeout: .now() + 1.2)
    }

    @ObservationIgnored private var reviewerCandidatesTasks: [String: Task<[ReviewerCandidate], Never>] = [:]

    /// Loads reviewer candidates for `ref`'s repository (`owner/repo`), returning fresh cached entries immediately
    /// and deduplicating concurrent fetches across pull requests in the same repository.
    func loadReviewerCandidates(
        for ref: PullRef,
        forceRefresh: Bool = false,
        staleAfter: TimeInterval = 5 * 60
    ) async -> [ReviewerCandidate] {
        let key = ResponseCache.repoKey(owner: ref.owner, repo: ref.repo)
        let cached = cache.reviewerCandidates(owner: ref.owner, repo: ref.repo)
        if !forceRefresh, let cached, Date.now.timeIntervalSince(cached.updatedAt) < staleAfter {
            return cached.candidates
        }
        if let existing = reviewerCandidatesTasks[key] {
            return await existing.value
        }
        guard let client else { return cached?.candidates ?? [] }
        let task = Task<[ReviewerCandidate], Never> { @MainActor in
            defer { self.reviewerCandidatesTasks.removeValue(forKey: key) }
            do {
                let loaded = try await client.reviewerCandidates(ref)
                self.cache.recordReviewerCandidates(loaded, owner: ref.owner, repo: ref.repo)
                return loaded
            } catch is CancellationError {
                return self.cache.reviewerCandidates(owner: ref.owner, repo: ref.repo)?.candidates ?? []
            } catch {
                Logger.pull.error("Could not load reviewer candidates for \(ref): \(error)")
                self.handleAuthFailure(error)
                return self.cache.reviewerCandidates(owner: ref.owner, repo: ref.repo)?.candidates ?? []
            }
        }
        reviewerCandidatesTasks[key] = task
        return await task.value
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
        for section in triageResults.values {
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
        switch location {
        case .triage:
            return "Triage"
        case .pull(let ref, let file, let line):
            if !showingTriage, ref == pull?.ref, let file {
                let name = (file as NSString).lastPathComponent
                if let line { return "\(name):\(line)" }
                return name
            }
            if let id = ref.sessionID {
                return sessions?.first(where: { $0.id == id })?.name ?? saved.session(for: id)?.name ?? "Session"
            }
            return "#\(ref.number)"
        }
    }

    private func isReachable(_ location: NavigationLocation) -> Bool {
        switch location {
        case .triage:
            return true
        case .pull(let ref, _, _):
            guard let id = ref.sessionID else { return true }
            return sessions?.first(where: { $0.id == id }) != nil || saved.session(for: id) != nil
        }
    }

    /// Records a Go-to-Definition (or similar) code jump so Back returns to the exact origin file and line.
    func recordNavigationJump(fromFile: String, fromLine: Int?, toFile: String, toLine: Int?) {
        guard !showingTriage, let ref = pull?.ref else { return }
        history.replaceCurrent(.pull(ref, file: fromFile, line: fromLine))
        history.visit(.pull(ref, file: toFile, line: toLine))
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
        switch location {
        case .triage:
            openTriage(recordHistory: false)
        case .pull(let ref, let file, let line):
            if showingTriage || pull?.ref != ref {
                open(ref, recordHistory: false)
            }
            if let file, let pull {
                let position: InitialPosition = line.map { .line($0) } ?? .automatic
                pull.navigateToFile(file, position: position)
            }
        }
    }

    func openTriage() {
        openTriage(recordHistory: true)
    }

    private func openTriage(recordHistory: Bool) {
        if recordHistory { history.visit(.triage) }
        showingTriage = true
        let stale = triageRefreshedAt.map { Date().timeIntervalSince($0) > 60 } ?? true
        if stale || triageLists.contains(where: { $0.isConfigured && triageResults[$0.id] == nil }) {
            refreshTriage()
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
        let wasShowingTriage = showingTriage
        showingTriage = false
        if pull?.ref == ref {
            if wasShowingTriage, recordHistory { history.visit(.pull(ref)) }
            return
        }
        if let outgoing {
            previewCache.touch(outgoing, activeKey: ref)
            agentCache.touch(outgoing, activeKey: ref)
        }
        if let id = ref.sessionID {
            if openSession(id), recordHistory {
                history.visit(.pull(ref))
            }
            return
        }
        if recordHistory { history.visit(.pull(ref)) }
        pull = PullModel(ref: ref, app: self)
        defaults.set(ref.description, forKey: "lastPull")
        pull?.reload()
    }

    private func restoreLastPull() {
        guard !showingTriage, pull == nil, let saved = defaults.string(forKey: "lastPull") else { return }
        open(PullRef(parsing: saved))
    }

    func refresh() {
        refreshInbox(asked: true)
        refreshSaved(asked: true)
        refreshSessions()
        if showingTriage { refreshTriage(asked: true) }
        pull?.refresh()
    }

    // MARK: Triage

    /// Most recently active repositories across saved PRs, inbox sections, triage lists, and custom sections.
    var knownRepos: [String] {
        var seen = Set<String>()
        var out: [String] = []
        for pull in pullsByRecency {
            let repo = "\(pull.ref.owner)/\(pull.ref.repo)"
            if seen.insert(repo.lowercased()).inserted { out.append(repo) }
        }
        for repo in customSections.flatMap(\.rules.repos) where !isOrgScope(repo) {
            if seen.insert(repo.lowercased()).inserted { out.append(repo) }
        }
        return Array(out.prefix(12))
    }

    /// Unique open pull requests across loaded triage lists that are not currently pinned.
    var triageUnpinnedCount: Int {
        var ids = Set<String>()
        for list in triageLists {
            guard let section = triageResults[list.id] else { continue }
            for pull in section.pulls where !saved.isPinned(pull.id) {
                ids.insert(pull.id)
            }
        }
        return ids.count
    }

    func setTriageHidePinned(_ hide: Bool) {
        guard hide != triageHidePinned else { return }
        triageHidePinned = hide
        defaults.set(hide, forKey: "triageHidePinned")
    }

    func setTriageRowStyle(_ style: TriageRowStyle) {
        guard style != triageRowStyle else { return }
        triageRowStyle = style
        defaults.set(style.rawValue, forKey: "triageRowStyle")
    }

    var activeTriageListID: String? {
        if let selectedTriageListID, triageLists.contains(where: { $0.id == selectedTriageListID }) {
            return selectedTriageListID
        }
        return triageLists.first?.id
    }

    func selectTriageList(_ id: String?) {
        guard id != selectedTriageListID else { return }
        selectedTriageListID = id
        if let id {
            defaults.set(id, forKey: "selectedTriageListID")
        } else {
            defaults.removeObject(forKey: "selectedTriageListID")
        }
    }

    @discardableResult
    func addTriageList(_ list: TriageList) -> TriageList {
        setTriageLists(triageLists + [list])
        selectTriageList(list.id)
        return list
    }

    func updateTriageList(_ id: String, _ change: (inout TriageList) -> Void) {
        setTriageLists(
            triageLists.map { list in
                guard list.id == id else { return list }
                var copy = list
                change(&copy)
                return copy
            })
    }

    func removeTriageList(_ id: String) {
        let removedIndex = triageLists.firstIndex { $0.id == id }
        triageResults[id] = nil
        triageErrors[id] = nil
        let remaining = triageLists.filter { $0.id != id }
        setTriageLists(remaining)
        if selectedTriageListID == id {
            if let removedIndex, !remaining.isEmpty {
                let nextIndex = min(removedIndex, remaining.count - 1)
                selectTriageList(remaining[nextIndex].id)
            } else {
                selectTriageList(remaining.first?.id)
            }
        }
    }

    func moveTriageList(_ id: String, by delta: Int) {
        let ids = triageLists.map(\.id)
        guard let reordered = moveSection(ids, id, by: delta) else { return }
        setTriageListOrder(reordered)
    }

    func setTriageListOrder(_ ids: [String]) {
        let byID = Dictionary(uniqueKeysWithValues: triageLists.map { ($0.id, $0) })
        let ordered = ids.compactMap { byID[$0] }
        let seen = Set(ordered.map(\.id))
        let remaining = triageLists.filter { !seen.contains($0.id) }
        setTriageLists(ordered + remaining)
    }

    private func setTriageLists(_ lists: [TriageList]) {
        guard lists != triageLists else { return }
        let old = Dictionary(uniqueKeysWithValues: triageLists.map { ($0.id, $0) })
        triageLists = lists
        defaults.set(try? JSONEncoder().encode(lists), forKey: "triageLists")
        let changed = lists.filter { list in
            guard let prev = old[list.id] else { return list.isConfigured }
            return prev.queries != list.queries || prev.sort != list.sort
        }.map(\.id)
        for id in changed {
            triageResults[id] = nil
            triageErrors[id] = nil
        }
        if !changed.isEmpty { refreshTriage(changed) }
    }

    func refreshTriage(_ ids: [String]? = nil, asked: Bool = false) {
        let client = client
        let kept = keptClient
        let lists = triageLists.filter { $0.isConfigured && (ids?.contains($0.id) ?? true) }
        guard !lists.isEmpty else { return }
        if client != nil { triageLoading = true }
        if client != nil, asked { triageRefreshAsked = true }
        if client != nil, ids == nil { triageRefreshedAt = .now }
        Task {
            await withTaskGroup(of: Void.self) { group in
                for list in lists {
                    group.addTask { @MainActor in
                        await self.fillTriage(list, from: client, kept: kept)
                    }
                }
            }
            if client != nil { triageLoading = false }
            triageRefreshAsked = false
        }
    }

    private func fillTriage(_ list: TriageList, from client: GitHubClient?, kept: GitHubClient) async {
        let isCurrent = {
            self.triageLists.first { $0.id == list.id }?.queries == list.queries
        }
        if triageResults[list.id] == nil, let section = try? await kept.triageList(list),
            triageResults[list.id] == nil, isCurrent()
        {
            triageResults[list.id] = section
        }
        guard let client else { return }
        do {
            let section = try await client.triageList(list)
            guard isCurrent() else { return }
            triageResults[list.id] = section
            triageErrors[list.id] = nil
        } catch {
            Logger.session.error("Could not load triage list \(list.id, privacy: .public): \(error)")
            triageErrors[list.id] = error.localizedDescription
            handleAuthFailure(error)
        }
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
