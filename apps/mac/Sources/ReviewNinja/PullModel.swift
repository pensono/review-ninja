import AppKit
import Observation
import ReviewCore
import os

enum PullSelection: Hashable {
    case overview
    case agent
    /// A changed file, or any other file of the repository opened from search.
    case file(String)
    case comments
    case preview
}

enum PullTab: Hashable {
    case overview, agent, changes, comments, preview
}

/// A review pass with the conversations in it the Comments tab lists.
struct ListedPass: Identifiable {
    var pass: ReviewPass
    var threads: [ReviewThread]

    var id: String { pass.id }
}

enum CommentsFilter: CaseIterable, Hashable {
    case all, open, resolved

    var label: String {
        switch self {
        case .all: "All"
        case .open: "Open"
        case .resolved: "Resolved"
        }
    }

    func shows(_ thread: ReviewThread) -> Bool {
        switch self {
        case .all: true
        case .open: !thread.isResolved
        case .resolved: thread.isResolved
        }
    }
}

/// Which changes are listed in the commit picker.
enum ChangePreset: Hashable {
    case all, prCommits, unreviewed, sinceReview, lastAgentTurn

    var label: String {
        switch self {
        case .all: "All Changes"
        case .prCommits: "Pushed Commits"
        case .unreviewed: "Unreviewed"
        case .sinceReview: "Since my last review"
        case .lastAgentTurn: "Last agent turn"
        }
    }
}

enum FileDiffState {
    case loading
    case ready(FileDiff, id: Int, isPreview: Bool = false)
    /// The file cannot be shown as text.
    case unavailable(String)
    case failed(String)
}

/// Lines picked out for a comment. Bounds are indices into the diff's rows.
struct LineSelection: Equatable {
    var side: DiffSide
    var start: Int
    var end: Int
}

/// Where the diff should be when a file first appears.
enum InitialPosition: Equatable {
    /// At the first change, if it would otherwise be out of sight.
    case automatic
    case firstChange
    case lastChange
    case thread(String)
    /// A line of the head file, by its one-based number.
    case line(Int)
}

/// A brief highlight on the symbol just jumped to via Go to Definition.
struct DefinitionHighlight: Equatable {
    var id: Int
    var path: String
    /// One-based line number in the head file.
    var line: Int
    var range: Range<Int>
}

/// Multiple candidate definitions shown in a popover anchored at the clicked symbol.
struct DefinitionPickerState: Equatable {
    var id: Int
    var symbol: String
    var fromPath: String
    var fromLine: Int?
    var targets: [DefinitionTarget]
    /// Rect in the diff table's coordinate space where the clicked identifier lives.
    var anchorRect: CGRect
}

/// Find within the open file.
struct FindState: Equatable {
    var query: SearchQuery
    /// The current match is the first at or after this row and UTF-16 offset.
    var row: Int
    var start: Int
}

/// A request for the diff to bring a row into view, and sideways to `start`.
struct RevealRequest: Equatable {
    var id: Int
    var row: Int
    var start: Int?
}

/// Find matches of the open file, by row, for drawing.
struct FindHighlights {
    var matches: [FindMatch] = []
    var byRow: [Int: [Range<Int>]] = [:]
    var current: FindMatch?
    var error: String?
}

/// Lets a cancelled search stop work running off the main actor.
final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }
}

enum ScrollTarget: Equatable {
    case item(Int)
    case top
}

struct ScrollRequest: Equatable {
    var id: Int
    var target: ScrollTarget
}

/// Lets commands reach the diff on screen, which owns the scroll position.
@MainActor
protocol DiffNavigating: AnyObject {
    /// Scrolls to the next or previous block of changes. Returns false when
    /// there is none in that direction, so the caller can move to another file.
    func goToChange(_ direction: Int) -> Bool
    func show(_ position: InitialPosition)
    /// The first row of code at the top of the view.
    func topVisibleRow() -> Int?
}

/// Precomputed per-row column widths and initial change index for a diff, computed off the main thread
/// so switching to even very large files avoids main-thread rescanning.
struct DiffMetrics: Sendable {
    var maxColumns: Int
    /// Conservative upper bound on displayed columns for each row (exact for ASCII; counts each non-ASCII
    /// scalar as 2 cells so short lines with symbols like `—` or `→` still skip CoreText wrapping).
    var upperColumns: [Int]
    var allDeleted: Bool
    /// Precomputed result of `firstChangeToShow(diff, skippingImports: true)`.
    var firstNonImportChange: Int?

    static func compute(for diff: FileDiff, tabColumns: Int) -> DiffMetrics {
        var maxColumns = 0
        var upperColumns: [Int] = []
        upperColumns.reserveCapacity(diff.rows.count)
        var allDeleted = !diff.rows.isEmpty
        for row in diff.rows {
            if row.kind != .del { allDeleted = false }
            var columns = 0
            var upper = 0
            for byte in row.text.utf8 {
                if byte < 0x80 {
                    let step = byte == 9 ? tabColumns - (columns % tabColumns) : 1
                    columns += step
                    upper += step
                } else if (byte & 0xC0) != 0x80 {
                    // UTF-8 leading byte for a non-ASCII scalar: at most 2 cells wide in monospace.
                    columns += 1
                    upper += 2
                }
            }
            upperColumns.append(upper)
            if columns > maxColumns { maxColumns = columns }
        }
        let firstNonImport = firstChangeToShow(diff, skippingImports: true)
        return DiffMetrics(
            maxColumns: min(2000, maxColumns), upperColumns: upperColumns, allDeleted: allDeleted,
            firstNonImportChange: firstNonImport)
    }
}

private struct StickyKey: Hashable {
    var diffID: Int
    var model: StickyScrollModel
}

private struct LayoutKey: Equatable, Sendable {
    var path: String
    var diffID: Int
    var mode: ViewMode
    var collapse: Bool
    var folds: Set<Int>
    var threads: [ReviewThread]
    var collapsedThreads: Set<String>
    var composer: ComposerPlacement?
    var floatingComments: Bool
    var approximateThreads: Bool
}

/// One open pull request: its data, which file is showing, and review actions.
@MainActor
@Observable
final class PullModel {
    let ref: PullRef
    private unowned let app: AppModel

    func openPull(_ target: PullRef) {
        app.open(target)
    }
    /// GitHub, or only what was kept from it until a token is at hand.
    private var client: GitHubClient { app.client ?? app.keptClient }
    /// For what a commit fixes, like a file's content, which once kept never needs asking for again.
    private var fixedClient: GitHubClient { app.client?.with(.cacheFirst) ?? app.keptClient }

    private(set) var detail: PullDetail?
    private(set) var loadError: String?
    private(set) var isLoading = false
    /// Whether the load running was asked for, as with Refresh, so it shows at once.
    private(set) var reloadAsked = false

    private(set) var tree: [TreeNode] = []
    /// `tree` with unchanged branch entries merged into folders where "Show Unchanged Files" is enabled.
    private(set) var displayTree: [TreeNode] = []
    /// Files in the order the tree shows them, which is the order navigation follows.
    private(set) var orderedFiles: [ChangedFile] = []
    var collapsedDirectories: Set<String> = []
    /// Folders where the user enabled "Show Unchanged Files" (or expanded an unchanged subfolder).
    private(set) var unchangedDirectories: Set<String> = []
    private(set) var loadingDirectories: Set<String> = []
    @ObservationIgnored private var directoryEntries: [String: [DirectoryEntry]] = [:]
    @ObservationIgnored private var directoryEntriesKey: String?
    var fileFilter = ""
    var focusFileFilter = 0
    /// The last focus request the filter field acted on. The field comes and goes with the
    /// changes, so it can miss a request made while it was gone.
    @ObservationIgnored var handledFileFilterFocus = 0
    /// The status item whose popover is showing: `stackStatus`, `checksStatus`, `reviewsStatus`, or a bot's name.
    var statusOpen: String?
    static let stackStatus = "stack"
    static let checksStatus = "checks"
    static let reviewsStatus = "reviews"

    func toggleStatus() {
        guard let detail else { return }
        statusOpen = statusOpen != nil ? nil : detail.checks.isEmpty ? Self.reviewsStatus : Self.checksStatus
    }

    private(set) var selection: PullSelection = .overview
    /// Files the viewer has marked as viewed. Kept apart from `detail` so it can change ahead of GitHub.
    private(set) var viewedPaths: Set<String> = []
    /// Files fully staged in the pull request's local checkout, kept apart from `viewedPaths`.
    private(set) var localStagedPaths: Set<String> = []
    private(set) var diffStates: [String: FileDiffState] = [:]
    private(set) var highlights: [String: (diffID: Int, value: DiffHighlight)] = [:]

    func highlight(for path: String, diffID: Int) -> DiffHighlight? {
        guard let entry = highlights[path], entry.diffID == diffID else { return nil }
        return entry.value
    }

    private(set) var expandedFolds: [String: Set<Int>] = [:]
    private(set) var composer: ComposerPlacement?
    private(set) var lineSelection: LineSelection?
    private(set) var scrollRequest: ScrollRequest?
    /// Text typed but not sent, by where it was being typed.
    var drafts: [String: String] = [:]
    /// Conversations the user has opened or closed, overriding the default.
    var threadExpanded: [String: Bool] = [:]

    /// Conversations there when the pull request first loaded, which start as a mark in the gutter.
    /// Ones that turn up later, such as one just posted, start open.
    private var seenThreads: Set<String>?

    func isExpanded(_ thread: ReviewThread) -> Bool {
        if let explicit = threadExpanded[thread.id] { return explicit }
        return app.commentDisplayStyle == .floating && !thread.isResolved
    }

    /// Which conversations the Comments tab lists; nil for open ones if there are any, otherwise all.
    var commentsFilter: CommentsFilter?
    /// The conversation the Comments tab shows; nil for the first listed.
    var selectedThreadID: String?

    var shownCommentsFilter: CommentsFilter {
        commentsFilter ?? (detail?.threads.contains { !$0.isResolved } == true ? .open : .all)
    }

    /// The Comments tab's list. The chosen conversation stays listed after it stops matching, such as once it is
    /// resolved.
    var listedPasses: [ListedPass] {
        guard let detail else { return [] }
        let filter = shownCommentsFilter
        let order = filesInTreeOrder(buildTree(detail.files)).map(\.path)
        return threadsByPass(detail.threads, order: order).compactMap { pass in
            let threads = pass.threads.filter { filter.shows($0) || $0.id == selectedThreadID }
            return threads.isEmpty ? nil : ListedPass(pass: pass, threads: threads)
        }
    }

    var selectedThread: ReviewThread? {
        let listed = listedPasses.flatMap(\.threads)
        return listed.first { $0.id == selectedThreadID } ?? listed.first
    }

    func setCommentsFilter(_ filter: CommentsFilter) {
        if let selected = selectedThread, !filter.shows(selected) { selectedThreadID = nil }
        commentsFilter = filter
    }

    /// Selects the next or previous conversation on the Comments tab. Returns false at either end.
    @discardableResult
    func selectAdjacentThread(_ direction: Int) -> Bool {
        let listed = listedPasses.flatMap(\.threads)
        let current = selectedThread.flatMap { selected in listed.firstIndex { $0.id == selected.id } }
        let index = (current ?? -1) + direction
        guard listed.indices.contains(index) else { return false }
        selectedThreadID = listed[index].id
        return true
    }
    var replyingTo: Set<String> = []
    /// Actions in flight, by an id naming what is being acted on.
    private(set) var busy: Set<String> = []

    /// The file the changes return to after a visit to another tab.
    @ObservationIgnored private(set) var lastFile: String?
    @ObservationIgnored var initialPosition: InitialPosition = .automatic
    @ObservationIgnored var scrollMemory: [String: CGFloat] = [:]
    @ObservationIgnored weak var diffNavigator: DiffNavigating?
    @ObservationIgnored private var patches: [String: String?] = [:]
    @ObservationIgnored private var nextID = 0
    @ObservationIgnored private var reloadAgain = false
    /// Set while `restore` runs, when diffs are built before returning rather than in the background.
    @ObservationIgnored private var restoring = false
    /// Files whose diffs could not be built from what was kept, to build again once GitHub can be asked.
    @ObservationIgnored private var unkeptDiffs: Set<String> = []
    @ObservationIgnored private var layoutCache: [(key: LayoutKey, layout: DiffLayout, version: Int)] = []
    @ObservationIgnored private var stickyCache: [StickyKey: StickyScopes] = [:]
    @ObservationIgnored private var metricsCache: [Int: DiffMetrics] = [:]
    @ObservationIgnored private var highlightKeys: [String: (key: String, token: Int, done: Bool)] = [:]
    @ObservationIgnored private var inFlightDiffs: Set<String> = []
    @ObservationIgnored private var warmTask: Task<Void, Never>?
    @ObservationIgnored private var warmedKey: String?

    init(ref: PullRef, app: AppModel) {
        self.ref = ref
        self.app = app
        session = nil
        cachedReviewerCandidates = app.cache.reviewerCandidates(owner: ref.owner, repo: ref.repo)?.candidates
        if let hydrated = app.cache.pull(
            for: ref,
            viewerLogin: app.viewer?.login,
            fallbackSummary: app.summary(for: ref)
        ) {
            if hydrated.isPartial {
                detail = hydrated
            } else {
                restoreCached(hydrated)
            }
        }
    }

    private func restoreCached(_ cached: PullDetail) {
        seenThreads = Set(cached.threads.map(\.id))
        detail = cached
        viewedPaths = Set(cached.files.filter(\.viewed).map(\.path))
        listFiles()
        restorePlace()
    }

    /// Shows a Cursor session's changes rather than a pull request's. Viewing a file stages it; nothing goes to
    /// GitHub, so conversations, search and everything else of a pull request's are left out.
    init(session: CursorSession, app: AppModel) {
        ref = .session(session.id)
        self.app = app
        self.session = session
    }

    // MARK: Cursor sessions

    let session: CursorSession?
    /// Which of the session's changes are on show.
    private(set) var sessionShown: SessionShown = .uncommitted
    private(set) var sessionChanges: SessionChanges?
    @ObservationIgnored private var versions: [String: String] = [:]
    /// Where the open file was in the list, for opening the one that takes its place when it leaves.
    @ObservationIgnored private var lastIndex = 0

    var isSession: Bool { session != nil }

    private func setSessionShown(_ shown: SessionShown) {
        guard shown != sessionShown else { return }
        sessionShown = shown
        openedUnchangedPath = nil
        lineSelection = nil
        find = nil
        reload()
    }

    /// A run of commits shown from a checkout, as indices into `commits`; nil for a preset.
    private func run(of shown: SessionShown?, in commits: [PullCommit]) -> CommitRange? {
        guard case .commits(let from, let to) = shown, let start = commits.firstIndex(where: { $0.oid == from }),
            let end = commits.firstIndex(where: { $0.oid == to })
        else { return nil }
        return CommitRange(from: start, to: end)
    }

    private func loadSession(_ session: CursorSession) async {
        guard let folder = session.folder else { return }
        let shown = sessionShown
        do {
            let changes = try await Checkout.changes(in: folder, shown: shown, sessionID: session.id)
            guard shown == sessionShown else { return }
            loadError = nil
            showSession(session, changes)
        } catch {
            guard shown == sessionShown else { return }
            Logger.pull.error("Could not read the changes of a Cursor session: \(error)")
            // The changes are read again every few seconds; one toast is enough until they can be.
            if detail != nil, loadError == nil { app.showToast(error.localizedDescription) }
            loadError = error.localizedDescription
        }
    }

    private func showSession(_ session: CursorSession, _ changes: SessionChanges) {
        sessionChanges = changes
        localChangeByPath = Dictionary(
            changes.files.compactMap { file in file.local.map { (file.file.path, $0) } },
            uniquingKeysWith: { $1 })
        // A file's text can change while its patch does not, as a new file's does.
        for file in changes.files where versions[file.file.path].map({ $0 != file.version }) ?? false {
            diffStates[file.file.path] = nil
            highlights[file.file.path] = nil
            highlightKeys[file.file.path] = nil
        }
        versions = Dictionary(changes.files.map { ($0.file.path, $0.version) }, uniquingKeysWith: { $1 })
        apply(.session(session, changes: changes, files: changes.files.map(\.file)))
        if selection == .preview {
            // Keep the Preview tab open across periodic session reloads.
        } else if case .file(let path) = selection, let index = orderedFiles.firstIndex(where: { $0.path == path }) {
            lastIndex = index
            if openedUnchangedPath == path { openedUnchangedPath = nil }
        } else if case .file(let path) = selection, openedUnchangedPath == path {
            // Keep an unchanged file opened from search visible across periodic reloads.
        } else if !orderedFiles.isEmpty {
            select(.file(orderedFiles[min(lastIndex, orderedFiles.count - 1)].path))
        }
    }

    private func setStaged(_ file: ChangedFile, _ staged: Bool, folder: String) {
        let path = file.path
        // A rename stages the path it came from too, so the index has the move rather than a copy.
        let paths = [path] + (file.previousPath.map { [$0] } ?? [])
        let local = !isSession
        turn(.viewed(path: path, staged), current: isViewed(path)) { [weak self] on in
            if local {
                if on { self?.localStagedPaths.insert(path) } else { self?.localStagedPaths.remove(path) }
            } else {
                if on { self?.viewedPaths.insert(path) } else { self?.viewedPaths.remove(path) }
            }
        } send: { change in
            try await Checkout.stage(in: folder, paths: paths, staged: change.toggle?.on == true)
        } done: { [weak self] in
            if local { self?.reloadCheckout() } else { self?.reload() }
        }
    }

    // MARK: A session on the pull request's branch

    /// A session pinned in Cursor whose checkout has the pull request's branch out. What it has that GitHub
    /// doesn't yet is listed after the pull request's commits.
    private(set) var branchSession: CursorSession?
    /// The session's changes: those of `pendingShown` once read, otherwise only what is not staged.
    private(set) var localChanges: SessionChanges?
    /// A run on show that reaches past the pull request's commits, which only the checkout can show.
    private(set) var pendingShown: SessionShown?
    /// What `localChanges` are of.
    @ObservationIgnored private var localShown: SessionShown?
    /// Map of file paths to their local (uncommitted or unpushed) status in the active checkout.
    private(set) var localChangeByPath: [String: LocalChangeKind] = [:]
    @ObservationIgnored private var readingCheckout = false
    @ObservationIgnored private var readCheckoutAgain = false

    /// What the session's checkout has on top of the pull request's head; nil when there is no session on the
    /// branch or its checkout lacks the head.
    var pending: [PullCommit]? {
        guard let detail, let localChanges else { return nil }
        return pendingCommits(head: detail.headOid, local: localChanges.commits)
    }

    /// The commits to choose from: the pull request's, then what a session on its branch has on top of them.
    var pickableCommits: [PullCommit] { (detail?.commits ?? []) + (pending ?? []) }
    /// The length `pickableCommits` would have with every commit of the pull request.
    var pickableTotal: Int { (detail?.commitCount ?? 0) + (pending?.count ?? 0) }
    /// Where what is not on GitHub yet starts in `pickableCommits`.
    var pendingFrom: Int? { pending == nil ? nil : detail?.commits.count }

    /// Index in `pickableCommits` where commits made locally but not yet pushed begin, or nil when none.
    var unpushedFrom: Int? {
        if isSession { return sessionChanges?.unpushedFrom }
        guard let pending, let detail else { return nil }
        return pending.contains(where: { !$0.isLocalChange }) ? detail.commits.count : nil
    }

    /// File counts for the uncommitted breakdown when a local checkout is attached.
    var uncommittedCounts: (total: Int, staged: Int, unstaged: Int)? {
        if isSession {
            return sessionChanges.map { ($0.uncommittedCount, $0.stagedCount, $0.unstagedCount) }
        }
        guard pending != nil, let localChanges else { return nil }
        return (localChanges.uncommittedCount, localChanges.stagedCount, localChanges.unstagedCount)
    }

    /// Whether an attached local checkout has unpushed commits or uncommitted changes on top of GitHub's PR head.
    private var hasLocalPendingChanges: Bool {
        guard !isSession, pending != nil, let localChanges else { return false }
        return unpushedFrom != nil || localChanges.uncommittedCount > 0
    }

    /// Whether all uncommitted changes (both staged and unstaged) are currently selected.
    var isUncommittedSelected: Bool {
        if isSession, sessionShown == .uncommitted { return true }
        guard let range = pickedRange,
            let staged = pickableCommits.firstIndex(where: { $0.oid == PullCommit.staged }),
            let unstaged = pickableCommits.firstIndex(where: { $0.oid == PullCommit.unstaged })
        else { return false }
        return range.from == staged && range.to == unstaged
    }

    func chooseUncommitted() {
        if isSession {
            setSessionShown(.uncommitted)
            return
        }
        guard
            let staged = pickableCommits.firstIndex(where: { $0.oid == PullCommit.staged }),
            let unstaged = pickableCommits.firstIndex(where: { $0.oid == PullCommit.unstaged })
        else { return }
        pickRange(CommitRange(from: staged, to: unstaged))
    }

    var pendingNote: String? {
        guard branchSession != nil, localChanges != nil, pending == nil else { return nil }
        return "A Grok Build session works on this branch, but its checkout doesn't have the latest commits, "
            + "so its changes aren't listed."
    }

    /// What is on show from a checkout: a session's changes, or those of a pull request not on GitHub yet.
    var checkoutShown: SessionShown? { isSession ? sessionShown : pendingShown }

    /// Whether the pull request is currently showing uncommitted local changes (uncommitted, staged, or unstaged).
    var showsUncommitted: Bool {
        guard !isSession, let pendingShown, branchSession?.folder != nil else { return false }
        switch pendingShown {
        case .uncommitted: return true
        case .commits(_, let to): return to == PullCommit.staged || to == PullCommit.unstaged
        case .all, .turns, .lastAgentTurn: return false
        }
    }

    /// Whether marking a file done stages/unstages it in the local checkout rather than marking it viewed on GitHub.
    var stagesFiles: Bool { isSession || showsUncommitted }

    /// Whether the current view exclusively shows uncommitted changes (Uncommitted, Staged, or Unstaged).
    var isUncommittedOnly: Bool {
        switch checkoutShown {
        case .uncommitted: return true
        case .commits(let from, _): return from == PullCommit.staged || from == PullCommit.unstaged
        case .all, .turns, .lastAgentTurn, nil: return false
        }
    }

    /// Local (uncommitted or unpushed) status for `path` when viewing a checkout that can mix pushed and local changes.
    func localChange(for path: String) -> LocalChangeKind? {
        guard readsCheckout, !isUncommittedOnly else { return nil }
        return localChangeByPath[path]
    }

    /// Highest-priority local change inside a tree directory (uncommitted over unpushed), or nil when none.
    func localChange(in node: TreeNode) -> LocalChangeKind? {
        guard readsCheckout, !isUncommittedOnly, !localChangeByPath.isEmpty else { return nil }
        if let file = node.file { return localChangeByPath[file.path] }
        var found: LocalChangeKind?
        for child in node.children ?? [] {
            switch localChange(in: child) {
            case .uncommitted: return .uncommitted
            case .unpushed: found = .unpushed
            case nil: break
            }
        }
        return found
    }

    /// Reads the checkout of a session on the branch again, finding the session first. Diffs of what it has that
    /// GitHub doesn't stay current with it.
    func reloadCheckout() {
        guard !isSession else { return }
        guard !readingCheckout else {
            readCheckoutAgain = true
            return
        }
        readingCheckout = true
        Task {
            repeat {
                readCheckoutAgain = false
                await readCheckout()
            } while readCheckoutAgain
            readingCheckout = false
        }
    }

    private func readCheckout() async {
        guard let detail else { return }
        let found = await branchSession(of: detail)
        if found?.id != branchSession?.id {
            branchSession = found
            localChanges = nil
            localShown = nil
            localStagedPaths = []
            localChangeByPath = [:]
            versions = [:]
            refreshPortlessPages()
        }
        guard let folder = found?.folder else {
            if pendingShown != nil { showCommits(nil) }
            return
        }
        let shown = pendingShown ?? .uncommitted
        do {
            let changes = try await Checkout.changes(
                in: folder, shown: shown, pushedHead: detail.headOid, sessionID: found?.id)
            guard shown == pendingShown ?? .uncommitted, branchSession?.id == found?.id else { return }
            showLocal(changes, of: shown)
        } catch {
            guard shown == pendingShown else { return }
            Logger.pull.error("Could not read the changes of the Cursor session on \(self.ref): \(error)")
            rangeError = error.localizedDescription
        }
    }

    /// Only an open pull request's branch is still being worked on.
    private func branchSession(of detail: PullDetail) async -> CursorSession? {
        guard detail.summary.state == .open else { return nil }
        let branch = detail.headBranch
        for session in app.sessions ?? [] where session.branch == branch {
            guard let folder = session.folder else { continue }
            if await Checkout.isCheckout(folder, of: detail.headRepos, on: branch) { return session }
        }
        return nil
    }

    private func showLocal(_ changes: SessionChanges, of shown: SessionShown) {
        if pendingShown != nil {
            for file in changes.files where versions[file.file.path].map({ $0 != file.version }) ?? false {
                diffStates[file.file.path] = nil
                highlights[file.file.path] = nil
                highlightKeys[file.file.path] = nil
            }
            versions = Dictionary(changes.files.map { ($0.file.path, $0.version) }, uniquingKeysWith: { $1 })
            rangeError = nil
            rangeTruncated = changes.truncated
        }
        localChanges = changes
        localShown = shown
        localStagedPaths = Set(changes.files.filter(\.file.viewed).map(\.file.path))
        localChangeByPath = Dictionary(
            changes.files.compactMap { file in file.local.map { (file.file.path, $0) } },
            uniquingKeysWith: { $1 })
        for change in unsent.values { change.show(change.on) }
        if !isSession, !prCommitsOnly, commitRange == nil, unreviewedPaths == nil {
            if hasLocalPendingChanges, pendingShown == nil {
                showPending(.all)
                return
            }
            if !hasLocalPendingChanges, pendingShown == .all {
                showCommits(nil)
                return
            }
        }
        if pendingShown != nil { listFiles() }
    }

    private func showPending(_ shown: SessionShown) {
        guard shown != pendingShown else { return }
        prCommitsOnly = false
        unreviewedPaths = nil
        clearCommits()
        pendingShown = shown
        composer = nil
        lineSelection = nil
        find = nil
        listFiles()
        reloadCheckout()
    }

    private func makeID() -> Int {
        nextID += 1
        return nextID
    }

    // MARK: Loading

    /// Shows what was kept as it was when the app quit, the open file's diff included, before returning.
    func restore(_ kept: PullDetail) {
        restoring = true
        defer { restoring = false }
        apply(kept)
    }

    @ObservationIgnored private var loadedAt: ContinuousClock.Instant?
    /// GitHub's tags as last asked after, to ask whether anything changed since.
    @ObservationIgnored private var tags: PullTags?
    /// True while a GitHub Event Streams SSE connection is live for this pull request.
    private(set) var isEventStreamConnected = false

    /// Subscribes to GitHub Event Streams for this pull request via `AppModel.eventSubscriptions`, debouncing burst
    /// notifications into a single reload and running one catch-up check whenever the stream attaches or reconnects.
    func watchEvents() async {
        guard !isSession, let pool = app.eventSubscriptions else {
            isEventStreamConnected = false
            return
        }
        var pendingReload: Task<Void, Never>?
        defer {
            pendingReload?.cancel()
            isEventStreamConnected = false
        }

        let stream = pool.watch(ref)
        for await update in stream {
            if Task.isCancelled { break }
            switch update {
            case .connected:
                isEventStreamConnected = true
                // Event Streams has no replay: check once after attach/reconnect to close the gap.
                await checkForChanges()
            case .event(let event):
                Logger.pull.info("\(self.ref) received GitHub event \(event.type, privacy: .public)")
                pendingReload?.cancel()
                pendingReload = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(350))
                    guard !Task.isCancelled, let self else { return }
                    self.reload()
                    if self.detail?.showsMergeInPopover == true {
                        await self.loadMergeOptions()
                    }
                }
            case .disconnected:
                isEventStreamConnected = false
            case .unavailable:
                isEventStreamConnected = false
                return
            case .authFailed(let error):
                isEventStreamConnected = false
                app.handleAuthFailure(error)
                return
            }
        }
    }

    /// Loads the pull request again as soon as GitHub says it, the checks on its head or their statuses changed.
    /// Some changes, like a conversation being resolved, change none of those, so it is also loaded again now and
    /// then.
    func checkForChanges() async {
        guard !isSession, !isLoading, let client = app.client, let head = detail?.headOid else { return }
        if let loadedAt, loadedAt.duration(to: .now) > .seconds(120) {
            reload()
            return
        }
        do {
            let previous = tags
            let next = try await client.pullTags(ref, head: head, since: previous)
            tags = next
            guard let previous, next.differ(from: previous) else { return }
            Logger.pull.info("\(self.ref) changed on GitHub")
            reload()
            if detail?.showsMergeInPopover == true { await loadMergeOptions() }
        } catch {
            Logger.pull.debug("Could not ask whether \(self.ref) changed: \(error)")
        }
    }

    /// Loads everything on show again: the pull request, how it can merge, and the preview's page.
    func refresh() {
        reload()
        if selection == .preview {
            app.cachedPreviewTabs(for: ref)?.current.reload()
        }
        guard !isSession else { return }
        reloadAsked = true
        if detail?.showsMergeInPopover == true { Task { await loadMergeOptions() } }
        if selection == .agent { app.cachedAgentTabs(for: ref)?.current.reload() }
    }

    /// A reload asked for while one is running, such as when signing in finishes, runs once that one is done.
    func reload() {
        guard !isLoading else {
            reloadAgain = true
            return
        }
        isLoading = true
        Task {
            repeat {
                reloadAgain = false
                await load()
            } while reloadAgain
            isLoading = false
            reloadAsked = false
            reloadCheckout()
        }
    }

    /// Shows what was kept from last time at once, then what GitHub says now.
    private func load() async {
        if let session {
            await loadSession(session)
            return
        }
        if detail == nil || detail?.isPartial == true,
            let kept = try? await app.keptClient.pull(ref),
            detail == nil || detail?.isPartial == true
        {
            Logger.pull.debug("Showing \(self.ref) as it was kept")
            apply(kept)
        }
        guard let client = app.client else { return }
        let started = ContinuousClock.now
        do {
            let fresh = try await client.pull(ref)
            let size = "\(fresh.files.count) files, \(fresh.threads.count) threads"
            let elapsed = started.duration(to: .now).milliseconds
            Logger.pull.info("Loaded \(self.ref) in \(elapsed, privacy: .public) ms: \(size, privacy: .public)")
            apply(fresh)
            loadedAt = .now
            loadError = nil
            prewarmReviewerCandidates()
            if !unkeptDiffs.isEmpty {
                for path in unkeptDiffs { diffStates[path] = nil }
                unkeptDiffs = []
                listFiles()
            }
        } catch {
            Logger.pull.error("Could not load \(self.ref): \(error)")
            app.handleAuthFailure(error)
            if detail == nil || detail?.isPartial == true {
                detail = nil
                loadError = error.localizedDescription
            } else {
                app.showToast(error.localizedDescription)
            }
        }
    }

    private func apply(_ new: PullDetail) {
        // The commits on show stay on show while the pull request still has them all,
        // and their diffs stay valid, since they don't depend on anything pushed later.
        if let range = commitRange, let detail {
            let kept = rangeOf(new.commits, oids: [detail.commits[range.from].oid, detail.commits[range.to].oid])
            if let kept, kept.count == range.count, narrowed(kept, commits: new.commits, total: new.commitCount) != nil {
                commitRange = kept
            } else {
                clearCommits()
            }
        }
        if commitRange == nil, pendingShown == nil {
            // A diff is only valid for the commit and patch it was built from.
            if detail?.headOid != new.headOid { resetDiffs() }
            for file in new.files where patches[file.path] != .some(file.patch) {
                diffStates[file.path] = nil
                highlights[file.path] = nil
                highlightKeys[file.path] = nil
            }
        }
        if let seenThreads {
            for thread in new.threads where !seenThreads.contains(thread.id) && threadExpanded[thread.id] == nil {
                threadExpanded[thread.id] = true
            }
        }
        seenThreads = (seenThreads ?? []).union(new.threads.map(\.id))
        detail = new
        viewedPaths = Set(new.files.filter(\.viewed).map(\.path))
        // Changes still on their way to GitHub are newer than what it just reported.
        if !optimisticComments.isEmpty, var overlaid = detail {
            for entry in optimisticComments { entry.apply(&overlaid) }
            detail = overlaid
        }
        for change in unsent.values { change.show(change.on) }
        runLinesCache = [:]
        loadLaterFiles()
        if let summary = detail?.summary, !isSession { app.visit(summary) }
        listFiles()
        refreshPortlessPages()
        restorePlace()
        rememberPlace()
    }

    /// Whether the place from an earlier visit has been returned to. Until then the place is the
    /// default one, which must not replace it.
    @ObservationIgnored private var restoredPlace = false
    /// Set when the saved place wanted `.preview` before async `portless` discovery finished.
    @ObservationIgnored private var pendingRestorePreview = false

    private func restorePlace() {
        guard !isSession, !restoredPlace, let detail, !detail.isPartial else { return }
        restoredPlace = true
        guard selection == .overview, commitRange == nil, let place = app.place(for: ref) else { return }
        if let oids = place.commits, oids.allSatisfy({ oid in detail.commits.contains { $0.oid == oid } }),
            let range = rangeOf(detail.commits, oids: oids)
        {
            showCommits(range)
        }
        if let file = place.file, showsCommits || isInPull(file) {
            lastFile = file
            if let offset = place.offset { scrollMemory[file] = offset }
        }
        switch place.tab {
        case .overview: break
        case .agent: showTab(.agent)
        case .changes: if let path = lastFile { select(.file(path)) }
        case .comments: select(.comments)
        case .preview:
            if hasPreview {
                showTab(.preview)
            } else {
                pendingRestorePreview = true
            }
        }
    }

    /// Records how far the open file is scrolled, for when the app opens again.
    func rememberScroll() {
        guard !isSession, restoredPlace, case .file(let path) = selection, var place = app.place(for: ref) else {
            return
        }
        place.offset = scrollMemory[path]
        app.remember(place, for: ref)
    }

    private func rememberPlace() {
        guard !isSession, restoredPlace, let detail else { return }
        let tab: AppModel.PullPlace.Tab =
            switch selection {
            case .overview: .overview
            case .agent: .agent
            case .file: .changes
            case .comments: .comments
            case .preview: .preview
            }
        let commits = commitRange.map { [detail.commits[$0.from].oid, detail.commits[$0.to].oid] }
        app.remember(
            .init(tab: tab, file: lastFile, commits: commits, preview: app.place(for: ref)?.preview), for: ref)
    }

    /// Rebuilds the file list from the files on show, and loads the open file's diff.
    private func listFiles() {
        let files = files
        patches = Dictionary(files.map { ($0.path, $0.patch) }, uniquingKeysWith: { $1 })
        tree = buildTree(files)
        orderedFiles = filesInTreeOrder(tree)
        syncUnchangedDirectoriesForRevision()
        rebuildDisplayTree()
        guard !isLoadingCommits else { return }
        if tab == .changes { warmFiles() }
        guard case .file(let path) = selection else { return }
        if commitRange != nil || pendingShown != nil || unreviewedPaths != nil,
            file(at: path) == nil, openedUnchangedPath != path,
            let first = orderedFiles.first
        {
            select(.file(first.path))
        } else if let file = displayedFile(at: path) {
            loadDiff(file, showPreview: true)
        }
    }

    private var currentDirectoryKey: String? {
        if let (folder, changes) = checkoutSource {
            return "checkout:\(folder):\(changes.head.name)"
        }
        if let revision {
            return "gh:\(revision.head)"
        }
        return nil
    }

    private func syncUnchangedDirectoriesForRevision() {
        let key = currentDirectoryKey
        guard key != directoryEntriesKey else { return }
        directoryEntriesKey = key
        directoryEntries.removeAll(keepingCapacity: true)
        loadingDirectories.removeAll(keepingCapacity: true)
        guard key != nil else { return }
        for path in unchangedDirectories {
            loadDirectoryEntries(for: path)
        }
    }

    private func rebuildDisplayTree() {
        let activeEntries = directoryEntries.filter { unchangedDirectories.contains($0.key) }
        displayTree = withUnchanged(tree, entriesByDir: activeEntries)
    }

    func isShowingUnchanged(in path: String) -> Bool {
        unchangedDirectories.contains(path)
    }

    func toggleShowUnchanged(in path: String) {
        if unchangedDirectories.contains(path) {
            unchangedDirectories.remove(path)
            // Also collapse any unchanged subdirectories opened beneath this folder.
            let changedDirs = Self.directoryPaths(in: tree)
            let prefix = path + "/"
            unchangedDirectories = unchangedDirectories.filter { candidate in
                !candidate.hasPrefix(prefix) || changedDirs.contains(candidate)
            }
            rebuildDisplayTree()
        } else {
            unchangedDirectories.insert(path)
            collapsedDirectories.remove(path)
            if directoryEntries[path] != nil {
                collapseNewUnchangedSubdirs(in: directoryEntries[path] ?? [])
                rebuildDisplayTree()
            } else {
                loadDirectoryEntries(for: path)
            }
        }
    }

    func expandUnchangedDirectory(_ path: String) {
        collapsedDirectories.remove(path)
        unchangedDirectories.insert(path)
        if directoryEntries[path] != nil {
            collapseNewUnchangedSubdirs(in: directoryEntries[path] ?? [])
            rebuildDisplayTree()
        } else {
            loadDirectoryEntries(for: path)
        }
    }

    private func collapseNewUnchangedSubdirs(in entries: [DirectoryEntry]) {
        let changedDirs = Self.directoryPaths(in: tree)
        for entry in entries where entry.kind == .dir {
            if !changedDirs.contains(entry.path), !unchangedDirectories.contains(entry.path) {
                collapsedDirectories.insert(entry.path)
            }
        }
    }

    private static func directoryPaths(in nodes: [TreeNode]) -> Set<String> {
        var out = Set<String>()
        func walk(_ list: [TreeNode]) {
            for node in list where node.file == nil {
                out.insert(node.path)
                if let children = node.children { walk(children) }
            }
        }
        walk(nodes)
        return out
    }

    private func loadDirectoryEntries(for path: String) {
        guard let key = currentDirectoryKey, !loadingDirectories.contains(path) else { return }
        let checkout = checkoutSource
        let revision = revision
        let pullRef = ref
        let client = fixedClient
        loadingDirectories.insert(path)
        Task { @MainActor [weak self] in
            defer { self?.loadingDirectories.remove(path) }
            do {
                let entries: [DirectoryEntry]
                if let (folder, changes) = checkout {
                    entries = try await Checkout.directoryEntries(in: folder, path: path, side: changes.head)
                } else if let revision {
                    entries = try await client.directoryEntries(pullRef, path: path, sha: revision.head)
                } else {
                    return
                }
                guard let self, self.currentDirectoryKey == key else { return }
                self.directoryEntries[path] = entries
                if self.unchangedDirectories.contains(path) {
                    self.collapseNewUnchangedSubdirs(in: entries)
                    self.rebuildDisplayTree()
                }
            } catch {
                guard let self, self.currentDirectoryKey == key else { return }
                self.unchangedDirectories.remove(path)
                self.app.showToast("Could not list files in \(path): \(error.localizedDescription)")
            }
        }
    }

    private func resetDiffs() {
        diffStates = [:]
        highlights = [:]
        highlightKeys = [:]
        layoutCache = []
        stickyCache = [:]
        metricsCache = [:]
        inFlightDiffs = []
        warmTask?.cancel()
        warmTask = nil
        warmedKey = nil
    }

    /// The files the changes list: the pull request's, only those not yet viewed, or those of the commits on show.
    var files: [ChangedFile] {
        if pendingShown != nil { return localShown == pendingShown ? localChanges?.files.map(\.file) ?? [] : [] }
        guard commitRange == nil else { return rangeFiles ?? [] }
        let all = detail?.files ?? []
        guard let unreviewedPaths else { return all }
        return all.filter { !viewedPaths.contains($0.path) || unreviewedPaths.contains($0.path) }
    }

    func file(at path: String) -> ChangedFile? {
        files.first { $0.path == path }
    }

    func isInPull(_ path: String) -> Bool {
        detail?.files.contains { $0.path == path } ?? false
    }

    /// The changed file at a path, or a stand-in for a file the pull request did not change.
    func displayedFile(at path: String) -> ChangedFile? {
        guard detail != nil else { return nil }
        return file(at: path) ?? ChangedFile(path: path, status: "unchanged")
    }

    var selectedFile: ChangedFile? {
        if case .file(let path) = selection { file(at: path) } else { nil }
    }

    func threads(for path: String) -> [ReviewThread] {
        guard let all = detail?.threads else { return [] }
        guard showsCommits else { return all.filter { $0.path == path } }
        if commitRange != nil, let lines = runLines(for: path) {
            return all.filter { $0.path == lines.headPath }.map(lines.placeApproximate)
        }
        return all.filter { $0.path == path }
    }

    /// Unresolved review threads on this file in the pull request, even while viewing local changes
    /// or a commit range where individual lines cannot be placed onto the diff.
    func openThreadCount(for path: String) -> Int {
        threads(for: path).filter { !$0.isResolved }.count
    }

    // MARK: Commits

    /// The run of commits whose changes are on show; nil for the whole pull request.
    private(set) var commitRange: CommitRange?
    /// The files the commits change; nil while they load.
    private(set) var rangeFiles: [ChangedFile]?
    private(set) var rangeTruncated = false
    private(set) var rangeError: String?

    /// The files changed after the commits on show, up to the head they were
    /// compared with. Nil files when the commits end at that head.
    private(set) var laterFiles: (head: String, files: CompareResult?)?
    @ObservationIgnored private var runLinesCache: [String: RunLines?] = [:]

    /// Whether the diffs are of some commits only. Their lines are not the
    /// pull request's, which conversations and comments are on.
    var showsCommits: Bool { commitRange != nil || pendingShown != nil }

    /// How the commits on show line up with the pull request's head, for a file
    /// they change. Nil when that is unknown, and the file takes no comments.
    func runLines(for path: String) -> RunLines? {
        guard let detail, let revision, let later = laterFiles, later.head == detail.headOid,
            later.files != nil || revision.head == detail.headOid
        else { return nil }
        if let cached = runLinesCache[path] { return cached }
        let lines = ReviewCore.runLines(
            path: path, pullFiles: detail.files, later: later.files?.files, laterComplete: later.files?.truncated != true)
        runLinesCache[path] = lines
        return lines
    }

    /// Compares the commits on show with the pull request's head, where comments on them go.
    private func loadLaterFiles() {
        guard let detail, let revision, let range = commitRange, laterFiles?.head != detail.headOid else { return }
        let head = detail.headOid
        guard revision.head != head else {
            laterFiles = (head, nil)
            runLinesCache = [:]
            return
        }
        let ref = ref
        let client = fixedClient
        Task {
            guard let result = try? await client.compare(ref, base: revision.head, head: head),
                commitRange == range, self.detail?.headOid == head
            else { return }
            laterFiles = (head, result)
            runLinesCache = [:]
        }
    }

    var isLoadingCommits: Bool {
        guard rangeError == nil else { return false }
        return pendingShown != nil ? localShown != pendingShown : commitRange != nil && rangeFiles == nil
    }

    /// The commits the diffs are between.
    var revision: Revision? {
        guard let detail else { return nil }
        if pendingShown != nil {
            guard localShown == pendingShown, let localChanges else { return nil }
            return Revision(base: localChanges.base.name, head: localChanges.head.name)
        }
        if let commitRange { return rangeRevision(detail.commits, commitRange) }
        return Revision(base: detail.baseOid, head: detail.headOid)
    }

    /// Shows the changes of a run of commits, or of the whole pull request for nil.
    func showCommits(_ range: CommitRange?) {
        guard let detail else { return }
        if range != nil { prCommitsOnly = false }
        unreviewedPaths = nil
        let next = narrowed(
            range.flatMap { rangeRevision(detail.commits, $0) != nil ? $0 : nil }, commits: detail.commits,
            total: detail.commitCount)
        guard next != commitRange || pendingShown != nil else { return }
        clearCommits()
        commitRange = next
        composer = nil
        lineSelection = nil
        find = nil
        listFiles()
        loadLaterFiles()
        rememberPlace()
        guard let next, let revision else { return }
        let ref = ref
        let client = fixedClient
        Task {
            do {
                let result = try await client.compare(ref, base: revision.base, head: revision.head)
                guard commitRange == next, self.revision == revision else { return }
                rangeFiles = result.files
                rangeTruncated = result.truncated
                listFiles()
            } catch {
                guard commitRange == next, self.revision == revision else { return }
                Logger.pull.error("Could not compare the commits on show in \(ref): \(error)")
                app.handleAuthFailure(error)
                rangeError = error.localizedDescription
            }
        }
    }

    // MARK: Presets

    /// While only unreviewed files are listed: those that were when that was chosen, so a file viewed on the way
    /// stays, checked, and reads as done.
    private(set) var unreviewedPaths: Set<String>?
    /// True when the reviewer explicitly chose `Pushed Commits` (only commits pushed to GitHub).
    private(set) var prCommitsOnly = false

    private var pushedSinceReview: PushedSince? {
        guard let detail, let reviewed = detail.viewerReviewedOid else { return nil }
        return pushedSince(detail.commits, reviewed: reviewed)
    }

    /// The preset matching what is on show; nil for a run of commits chosen some other way.
    var preset: ChangePreset? {
        if isSession {
            switch sessionShown {
            case .all: return .all
            case .uncommitted: return .unreviewed
            case .lastAgentTurn: return .lastAgentTurn
            case .commits, .turns: return nil
            }
        }
        if pendingShown == .all { return .all }
        if pendingShown == .lastAgentTurn { return .lastAgentTurn }
        if pendingShown != nil { return nil }
        guard let commitRange else {
            if unreviewedPaths != nil { return .unreviewed }
            return prCommitsOnly ? .prCommits : .all
        }
        if case .commits(let since) = pushedSinceReview, since == commitRange { return .sinceReview }
        return nil
    }

    var presets: [ChangePreset] {
        var options: [ChangePreset] = isSession ? [.all] : [.all, .prCommits, .unreviewed, .sinceReview]
        if !pickableTurns.isEmpty || preset == .lastAgentTurn { options.append(.lastAgentTurn) }
        return options
    }

    /// A session's changes are reviewed by staging them, so what is left to review is what is not committed.
    func label(for preset: ChangePreset) -> String {
        isSession && preset == .unreviewed ? "Uncommitted" : preset.label
    }

    func help(for preset: ChangePreset) -> String {
        if let reason = unavailability(of: preset) { return reason }
        switch (preset, isSession) {
        case (.all, true):
            let since = sessionChanges?.baseName.map { "since it left \($0)" } ?? "since its first commit"
            return "Everything on the branch \(since)"
        case (.unreviewed, true): return "Changes not committed yet, staged or not"
        case (.all, false):
            return pending != nil ? "Every change, including local work" : "Every change in the pull request"
        case (.prCommits, _): return "Only commits pushed to GitHub"
        case (.unreviewed, false): return "Files you haven't marked as viewed"
        case (.sinceReview, _): return "Commits pushed since your last review"
        case (.lastAgentTurn, _): return "Latest agent turn that changed files"
        }
    }

    /// Why a preset can't be chosen, if it can't.
    func unavailability(of preset: ChangePreset) -> String? {
        guard preset == .sinceReview else { return nil }
        switch pushedSinceReview {
        case nil: return "You haven't reviewed this pull request yet"
        case .nothing: return "Nothing has been pushed since your last review"
        case .unknown: return "The commit you last reviewed is no longer among this pull request's commits"
        case .commits: return nil
        }
    }

    func choosePreset(_ preset: ChangePreset) {
        if isSession {
            switch preset {
            case .all: setSessionShown(.all)
            case .lastAgentTurn: setSessionShown(.lastAgentTurn)
            case .unreviewed: setSessionShown(.uncommitted)
            case .prCommits, .sinceReview: break
            }
            return
        }
        if let reason = unavailability(of: preset) {
            app.showToast(reason)
            return
        }
        guard let detail else { return }
        switch preset {
        case .all:
            prCommitsOnly = false
            if hasLocalPendingChanges {
                showPending(.all)
            } else {
                showCommits(nil)
            }
        case .prCommits:
            prCommitsOnly = true
            showCommits(nil)
        case .unreviewed:
            prCommitsOnly = false
            showCommits(nil)
            unreviewedPaths = Set(detail.files.map(\.path).filter { !viewedPaths.contains($0) })
        case .sinceReview:
            prCommitsOnly = false
            if case .commits(let range) = pushedSinceReview { showCommits(range) }
        case .lastAgentTurn:
            return showPending(.lastAgentTurn)
        }
        listFiles()
    }

    /// Recent Cursor turns that modified files in the active local session, oldest first.
    var pickableTurns: [CursorTurn] {
        (isSession ? sessionChanges?.turns : localChanges?.turns) ?? []
    }

    /// Index into `pickableTurns` where turns for work not yet pushed begin.
    var unpushedTurnsFrom: Int {
        let turns = pickableTurns
        let raw = (isSession ? sessionChanges?.unpushedTurnsFrom : localChanges?.unpushedTurnsFrom) ?? 0
        return min(max(raw, 0), turns.count)
    }

    /// The turns on show, including the current match for Last agent turn.
    var pickedTurnRange: TurnRange? {
        checkoutShown?.turnRange(in: pickableTurns)
    }

    /// Shows the changes of a run of Cursor turns, inclusive.
    func pickTurnRange(_ range: TurnRange) {
        let turns = pickableTurns
        guard turns.indices.contains(range.from), turns.indices.contains(range.to) else { return }
        let shown: SessionShown = .turns(from: turns[range.from].id, to: turns[range.to].id)
        if isSession {
            setSessionShown(shown)
        } else {
            showPending(shown)
        }
    }

    /// The run of commits on show, as indices into `pickableCommits`; nil for a preset or all the changes.
    var pickedRange: CommitRange? {
        if isSession { return run(of: sessionShown, in: detail?.commits ?? []) }
        return pendingShown == nil ? commitRange : run(of: pendingShown, in: pickableCommits)
    }

    /// Shows the changes of a run of commits, which may end with what is staged and what is not.
    func pickRange(_ range: CommitRange) {
        guard let detail else { return }
        guard isSession else {
            let commits = pickableCommits
            guard range.to >= detail.commits.count, commits.indices.contains(range.to) else {
                return showCommits(range)
            }
            return showPending(.commits(from: commits[range.from].oid, to: commits[range.to].oid))
        }
        guard narrowed(range, commits: detail.commits, total: detail.commitCount) != nil else {
            return setSessionShown(.all)
        }
        setSessionShown(.commits(from: detail.commits[range.from].oid, to: detail.commits[range.to].oid))
    }

    func retryCommits() {
        if pendingShown != nil {
            rangeError = nil
            return reloadCheckout()
        }
        let range = commitRange
        clearCommits()
        showCommits(range)
    }

    private func clearCommits() {
        commitRange = nil
        pendingShown = nil
        rangeFiles = nil
        rangeError = nil
        rangeTruncated = false
        laterFiles = nil
        runLinesCache = [:]
        resetDiffs()
        expandedFolds = [:]
    }

    /// Shows the changes of the commits from the activity, in the file last open.
    func openCommits(_ oids: [String]) {
        guard let detail, let range = rangeOf(detail.commits, oids: oids) else {
            app.showToast("These commits are no longer in the pull request.")
            return
        }
        showCommits(range)
        if tab != .changes, let path = lastFile ?? detail.files.first?.path {
            select(.file(path))
        }
    }

    /// Opens a conversation, in the commits on show if it is on their lines, otherwise in the whole pull request.
    func openThread(path: String, id: String) {
        // A collapsed conversation has no place in the diff to scroll to.
        threadExpanded[id] = true
        if showsCommits, file(at: path) == nil || !threads(for: path).contains(where: { $0.id == id }) {
            showCommits(nil)
            // The diff is reloading, so the position applies once it is back.
            initialPosition = .thread(id)
        }
        select(.file(path), position: .thread(id))
    }

    /// Opens the Comments tab focused on the first unresolved conversation (or first conversation) from a review.
    func openComments(for inline: [InlineComment]) {
        guard let target = inline.first(where: { !$0.isResolved }) ?? inline.first else {
            select(.comments)
            return
        }
        if inline.allSatisfy(\.isResolved), shownCommentsFilter == .open {
            commentsFilter = .all
        }
        selectedThreadID = target.threadID
        select(.comments)
    }

    // MARK: Selection

    func select(_ new: PullSelection, position: InitialPosition = .automatic) {
        if new == selection {
            // Already showing this file: just move within it.
            if position != .automatic { diffNavigator?.show(position) }
            return
        }
        // A file already viewed is listed again, rather than shown as one the pull request doesn't change.
        if case .file(let path) = new, unreviewedPaths != nil, file(at: path) == nil, isInPull(path) {
            unreviewedPaths = nil
            listFiles()
        }
        selection = new
        if case .file(let path) = new {
            if file(at: path) == nil {
                openedUnchangedPath = path
            } else if openedUnchangedPath != path {
                openedUnchangedPath = nil
            }
        } else {
            openedUnchangedPath = nil
        }
        composer = nil
        lineSelection = nil
        scrollRequest = nil
        find = nil
        selectedText = nil
        definitionPicker = nil
        initialPosition = position
        if case .file(let path) = new { lastFile = path }
        if case .file(let path) = new, let file = displayedFile(at: path) {
            loadDiff(file, showPreview: true)
            if case .ready(let diff, let id, _) = diffStates[path] {
                ensureHighlight(path: path, diff: diff, diffID: id, priority: .high)
            }
            // Neighbors are the likeliest next stops; have their diffs and highlights ready.
            if let index = orderedFiles.firstIndex(where: { $0.path == path }) {
                for offset in [1, 2, -1] {
                    let neighbor = index + offset
                    if orderedFiles.indices.contains(neighbor) { loadDiff(orderedFiles[neighbor]) }
                }
            }
            warmFiles()
        }
        rememberPlace()
    }

    var tab: PullTab {
        switch selection {
        case .overview: isSession ? .changes : .overview
        case .agent: .agent
        case .file: .changes
        case .comments: .comments
        case .preview: .preview
        }
    }

    /// Shows the overview, the agent session, the comments, the preview, or the changes at the file last open there.
    func showTab(_ new: PullTab) {
        if isSession, new != .changes && new != .preview { return }
        switch new {
        case .overview: select(.overview)
        case .agent: if agentTabs != nil { select(.agent) }
        case .comments: select(.comments)
        case .preview:
            guard hasPreview else { return }
            select(.preview)
        case .changes:
            guard tab != .changes else { return }
            if let path = lastFile, file(at: path) != nil || openedUnchangedPath == path {
                select(.file(path))
            } else if let path = orderedFiles.first?.path {
                select(.file(path))
            } else if isSession {
                select(.overview)
            }
        }
    }

    /// Whether the Agent tab can be shown for this pull request (a linked web agent session exists).
    var hasAgent: Bool {
        !isSession && (detail?.agentSessions.isEmpty == false || app.cachedAgentTabs(for: ref) != nil)
    }

    /// The Agent tab's web view, made on first need and retained across pull request switches.
    var agentTabs: PreviewTabs? {
        if let cached = app.cachedAgentTabs(for: ref) { return cached }
        guard let home = detail?.agentSessions.first?.url else { return nil }
        return app.agentTabs(for: ref, home: home)
    }

    /// Live `portless` dev servers discovered for this branch or local checkout.
    private(set) var portlessPages: [PreviewPage] = []

    /// All preview pages for this branch: pages detected from the PR combined with live local `portless` dev servers.
    var previewPages: [PreviewPage] {
        combinePreviewPages(detail?.previewPages ?? [], with: portlessPages, description: detail?.body ?? "")
    }

    /// Checks `~/.portless/routes.json` for live dev servers running on this branch/checkout.
    func refreshPortlessPages() {
        let folder = previewFolder
        let repos: [String] = isSession ? (session?.repos ?? []) : (detail?.headRepos ?? ["\(ref.owner)/\(ref.repo)"])
        let branch: String? = isSession ? (sessionChanges?.branch ?? session?.branch) : detail?.headBranch
        guard folder != nil || (!repos.isEmpty && branch != nil) else {
            if !portlessPages.isEmpty { portlessPages = [] }
            return
        }
        Task { [weak self] in
            let found = await Task.detached(priority: .utility) {
                PortlessStore.previewPages(folder: folder, repos: repos, branch: branch)
            }.value
            guard let self else { return }
            if self.portlessPages != found {
                self.portlessPages = found
            }
            if self.pendingRestorePreview, self.hasPreview {
                self.pendingRestorePreview = false
                if self.selection == .overview {
                    self.showTab(.preview)
                }
            }
        }
    }

    /// Whether this pull request has opened a preview tab (even without a Vercel deployment).
    private(set) var openedPreview = false

    var previewFolder: String? { isSession ? session?.folder : branchSession?.folder }
    /// Whether the Preview tab can be shown for this pull request or local session.
    var hasPreview: Bool {
        !previewPages.isEmpty || openedPreview || app.cachedPreviewTabs(for: ref) != nil
    }

    /// The Preview tab's browsers, made on first need, at the pages they showed last time, and retained in the app's
    /// in-memory preview cache so switching pull requests keeps them alive until they age out or hit the memory cap.
    var previewTabs: PreviewTabs? {
        let tabs: PreviewTabs
        if let cached = app.cachedPreviewTabs(for: ref) {
            tabs = cached
        } else if let home = previewPages.first?.url {
            tabs = app.previewTabs(for: ref, home: home)
        } else {
            return nil
        }
        tabs.mcpFolderProvider = { [weak self] in self?.previewFolder }
        tabs.mcpPagesProvider = { [weak self] in self?.previewPages ?? [] }
        return tabs
    }

    func openInPreview(_ url: URL) {
        let home = previewPages.first?.url ?? url
        let tabs = app.previewTabs(for: ref, home: home)
        tabs.mcpFolderProvider = { [weak self] in self?.previewFolder }
        tabs.mcpPagesProvider = { [weak self] in self?.previewPages ?? [] }
        tabs.open(url)
        openedPreview = true
        statusOpen = nil
        select(.preview)
    }

    func newPreviewTab() {
        guard let previewTabs else { return }
        select(.preview)
        previewTabs.add()
    }

    /// Closes the active popup sub-tab if one is showing, or the preview tab in front if another exists.
    func closePreviewTab() -> Bool {
        if selection == .agent, let tabs = app.cachedAgentTabs(for: ref) {
            return tabs.activeRoot.closeActivePopup()
        }
        guard selection == .preview, let tabs = app.cachedPreviewTabs(for: ref) else {
            return false
        }
        if tabs.activeRoot.closeActivePopup() {
            return true
        }
        guard tabs.browsers.count > 1 else {
            return false
        }
        tabs.close(tabs.active)
        return true
    }

    /// Moves to the next or previous file. Returns false at either end.
    @discardableResult
    func selectAdjacentFile(_ direction: Int, position: InitialPosition = .automatic) -> Bool {
        guard !orderedFiles.isEmpty else { return false }
        let index: Int
        switch selection {
        case .overview, .agent, .comments, .preview:
            // Forward goes back to the changes; backward goes nowhere.
            guard direction > 0 else { return false }
            if position == .automatic {
                showTab(.changes)
                return true
            }
            index = 0
        case .file(let path):
            guard let current = orderedFiles.firstIndex(where: { $0.path == path }) else { return false }
            index = current + direction
        }
        guard index >= 0, index < orderedFiles.count else { return false }
        select(.file(orderedFiles[index].path), position: position)
        return true
    }

    /// Moves to the next or previous change within the current file without crossing file boundaries.
    func goToChange(_ direction: Int) {
        guard case .file = selection else { return }
        if diffNavigator?.goToChange(direction) != true {
            NSSound.beep()
        }
    }

    // MARK: Diffs

    func diffState(for path: String) -> FileDiffState {
        diffStates[path] ?? .loading
    }

    private typealias LoadContent = @Sendable () async throws -> FileContent

    /// Where the two sides of a file come from: GitHub, or the session's checkout.
    private func contentSources(_ file: ChangedFile, _ revision: Revision) -> (head: LoadContent, base: LoadContent) {
        let basePath = file.previousPath ?? file.path
        if let source = checkoutSource {
            let (folder, changes) = source
            return (
                { try await Checkout.fileContent(in: folder, path: file.path, side: changes.head) },
                { try await Checkout.fileContent(in: folder, path: basePath, side: changes.base) }
            )
        }
        let ref = ref
        let client = fixedClient
        return (
            { try await client.fileContent(ref, path: file.path, sha: revision.head) },
            {
                let mergeBase = try await client.mergeBase(ref, base: revision.base, head: revision.head)
                return try await client.fileContent(ref, path: basePath, sha: mergeBase)
            }
        )
    }

    /// The checkout the changes on show are read from, if they aren't GitHub's.
    private var checkoutSource: (folder: String, changes: SessionChanges)? {
        if let folder = session?.folder, let sessionChanges { return (folder, sessionChanges) }
        guard pendingShown != nil, let folder = branchSession?.folder, let localChanges else { return nil }
        return (folder, localChanges)
    }

    /// Whether the changes on show come from a checkout on this Mac rather than from GitHub.
    var readsCheckout: Bool { isSession || pendingShown != nil }

    private struct BuiltDiff: Sendable {
        var state: FileDiffState
        var metrics: DiffMetrics?
        var stickyModel: StickyScrollModel
        var stickyScopes: StickyScopes?
        var layoutKey: LayoutKey?
        var layout: DiffLayout?
    }

    private func makeLayoutKey(for path: String, diffID: Int) -> LayoutKey {
        let fileThreads = threads(for: path)
        return LayoutKey(
            path: path, diffID: diffID, mode: app.viewMode, collapse: app.collapseUnchanged,
            folds: expandedFolds[path] ?? [], threads: fileThreads,
            collapsedThreads: Set(fileThreads.filter { !isExpanded($0) }.map(\.id)),
            composer: selection == .file(path) ? composer : nil,
            floatingComments: app.commentDisplayStyle == .floating,
            approximateThreads: showsCommits)
    }

    /// Warms a file's diff and highlight ahead of time, e.g. when hovering its row in the file tree.
    func prefetch(_ file: ChangedFile) {
        loadDiff(file)
    }

    /// Loads all files' contents, diffs, layouts, sticky scopes, and syntax highlights in the background when the
    /// Changes tab is open so switching to any file (including large files) for the first time is instant.
    private func warmFiles() {
        guard !isLoadingCommits, let revision, !orderedFiles.isEmpty else { return }
        let key = "\(revision.base):\(revision.head):\(readsCheckout):\(orderedFiles.count):\(orderedFiles.first?.path ?? ""):\(orderedFiles.last?.path ?? "")"
        guard warmedKey != key else { return }
        warmedKey = key
        warmTask?.cancel()
        warmTask = nil

        let filesToWarm = orderedFiles
        let stickyModel = app.stickyModel
        let computeSticky = app.stickySignatures
        let tabColumns = Theme.tabColumns

        if readsCheckout {
            let sourcesByPath: [(file: ChangedFile, id: Int, layoutKey: LayoutKey, head: LoadContent, base: LoadContent)] =
                filesToWarm.compactMap { file in
                    guard diffStates[file.path] == nil, !inFlightDiffs.contains(file.path) else { return nil }
                    let sources = contentSources(file, revision)
                    let id = makeID()
                    return (file, id, makeLayoutKey(for: file.path, diffID: id), sources.head, sources.base)
                }
            guard !sourcesByPath.isEmpty else { return }
            warmTask = Task(priority: .utility) { [weak self] in
                await withTaskGroup(of: (ChangedFile, BuiltDiff).self) { group in
                    var nextIndex = 0
                    let concurrency = 6
                    while nextIndex < min(concurrency, sourcesByPath.count) {
                        let entry = sourcesByPath[nextIndex]
                        nextIndex += 1
                        group.addTask {
                            let built = await Self.buildDiff(
                                entry.file, id: entry.id, head: entry.head, base: entry.base,
                                stickyModel: stickyModel, computeSticky: computeSticky, tabColumns: tabColumns,
                                layoutKey: entry.layoutKey)
                            return (entry.file, built)
                        }
                    }
                    for await (file, built) in group {
                        guard !Task.isCancelled else { return }
                        await MainActor.run {
                            guard let self, self.revision == revision, self.patches[file.path] ?? nil == file.patch else { return }
                            if case .ready(_, _, false) = self.diffStates[file.path] { return }
                            self.finishDiff(built, of: file, cacheOnly: false)
                        }
                        if nextIndex < sourcesByPath.count {
                            let entry = sourcesByPath[nextIndex]
                            nextIndex += 1
                            group.addTask {
                                let built = await Self.buildDiff(
                                    entry.file, id: entry.id, head: entry.head, base: entry.base,
                                    stickyModel: stickyModel, computeSticky: computeSticky, tabColumns: tabColumns,
                                    layoutKey: entry.layoutKey)
                                return (entry.file, built)
                            }
                        }
                    }
                }
            }
            return
        }

        guard fixedClient.policy != .cacheOnly else { return }
        let client = fixedClient
        let pullRef = ref
        typealias BatchEntry = (file: ChangedFile, id: Int, layoutKey: LayoutKey, head: LoadContent, base: LoadContent)
        var regularEntries: [BatchEntry] = []
        var heavyEntries: [BatchEntry] = []
        for file in filesToWarm {
            if case .ready(_, _, false) = diffStates[file.path] { continue }
            let sources = contentSources(file, revision)
            let id = makeID()
            let entry: BatchEntry = (file, id, makeLayoutKey(for: file.path, diffID: id), sources.head, sources.base)
            // Keep large or patchless files in smaller separate batches so one multi-MB blob never stalls 14 small files.
            if file.patch == nil || file.additions + file.deletions > 1000 {
                heavyEntries.append(entry)
            } else {
                regularEntries.append(entry)
            }
        }
        guard !regularEntries.isEmpty || !heavyEntries.isEmpty else { return }

        var chunks: [[BatchEntry]] = stride(from: 0, to: regularEntries.count, by: 15).map {
            Array(regularEntries[$0..<min($0 + 15, regularEntries.count)])
        }
        chunks.append(
            contentsOf: stride(from: 0, to: heavyEntries.count, by: 5).map {
                Array(heavyEntries[$0..<min($0 + 5, heavyEntries.count)])
            })

        warmTask = Task(priority: .utility) { [weak self] in
            // Run up to 3 GraphQL blob batches in parallel, then build each chunk's diffs, layouts & scopes off-main.
            await withTaskGroup(of: Void.self) { group in
                var nextChunk = 0
                let maxConcurrentChunks = 3
                func enqueueChunk(_ chunk: [BatchEntry]) {
                    group.addTask {
                        guard !Task.isCancelled else { return }
                        let pathsToFetch = chunk
                            .filter { $0.file.status != "removed" }
                            .map(\.file.path)
                            .filter { client.cachedFileContent(pullRef, path: $0, sha: revision.head) == nil }
                        if !pathsToFetch.isEmpty {
                            _ = try? await client.fileContents(pullRef, paths: pathsToFetch, sha: revision.head)
                        }
                        guard !Task.isCancelled else { return }
                        for entry in chunk {
                            guard !Task.isCancelled else { return }
                            let built = await Self.buildDiff(
                                entry.file, id: entry.id, head: entry.head, base: entry.base,
                                stickyModel: stickyModel, computeSticky: computeSticky, tabColumns: tabColumns,
                                layoutKey: entry.layoutKey)
                            guard !Task.isCancelled else { return }
                            await MainActor.run {
                                guard let self, self.revision == revision,
                                    self.patches[entry.file.path] ?? nil == entry.file.patch
                                else { return }
                                if case .ready(_, _, false) = self.diffStates[entry.file.path] { return }
                                self.finishDiff(built, of: entry.file, cacheOnly: false)
                            }
                        }
                    }
                }
                while nextChunk < min(maxConcurrentChunks, chunks.count) {
                    enqueueChunk(chunks[nextChunk])
                    nextChunk += 1
                }
                for await _ in group {
                    if !Task.isCancelled, nextChunk < chunks.count {
                        enqueueChunk(chunks[nextChunk])
                        nextChunk += 1
                    }
                }
            }
        }
    }

    private func loadDiff(_ file: ChangedFile, showPreview: Bool = false) {
        guard !isLoadingCommits, let revision else { return }
        switch diffStates[file.path] {
        case .ready(_, _, false), .unavailable, .failed:
            return
        default:
            break
        }

        // Fast path: when head content is already in memory and small enough (~<800 lines),
        // build diff + metrics + scopes + layout synchronously so first-time switches render complete on frame 1.
        if !readsCheckout, file.status != "removed", let patch = file.patch,
            let cachedHead = fixedClient.cachedFileContent(ref, path: file.path, sha: revision.head),
            let headText = cachedHead.text, headText.utf8.count <= 30_000,
            let full = buildFileDiff(status: file.status, patch: patch, headText: headText, baseText: nil),
            full.source == .patch, !full.rows.isEmpty
        {
            let id = makeID()
            let layoutKey = makeLayoutKey(for: file.path, diffID: id)
            let layout = buildLayout(
                diff: full, mode: layoutKey.mode, collapseUnchanged: layoutKey.collapse,
                expandedFolds: layoutKey.folds, threads: layoutKey.threads,
                collapsedThreads: layoutKey.collapsedThreads, composer: layoutKey.composer,
                floatingComments: layoutKey.floatingComments,
                approximateThreads: layoutKey.approximateThreads)
            let scopes = app.stickySignatures
                ? computeStickyScopes(full, path: file.path, model: app.stickyModel)
                : nil
            let built = BuiltDiff(
                state: .ready(full, id: id, isPreview: false),
                metrics: DiffMetrics.compute(for: full, tabColumns: Theme.tabColumns),
                stickyModel: app.stickyModel,
                stickyScopes: scopes,
                layoutKey: layoutKey,
                layout: layout)
            inFlightDiffs.remove(file.path)
            finishDiff(built, of: file, cacheOnly: false)
            return
        }

        // Show the already-available patch hunks immediately while full file content loads in the background,
        // avoiding a spinner and keeping DiffTable mounted.
        if showPreview, let patch = file.patch {
            let alreadyPreviewing: Bool =
                if case .ready(_, _, true) = diffStates[file.path] { true } else { false }
            if !alreadyPreviewing,
                let preview = buildFileDiff(status: file.status, patch: patch, headText: nil, baseText: nil),
                !preview.rows.isEmpty
            {
                let previewID = makeID()
                diffStates[file.path] = .ready(preview, id: previewID, isPreview: true)
            }
        }

        guard !inFlightDiffs.contains(file.path) else { return }
        let sources = contentSources(file, revision)
        let cacheOnly = !readsCheckout && fixedClient.policy == .cacheOnly
        let stickyModel = app.stickyModel
        let computeSticky = app.stickySignatures
        let tabColumns = Theme.tabColumns
        let id = makeID()
        let layoutKey = makeLayoutKey(for: file.path, diffID: id)
        let build = { @Sendable in
            await Self.buildDiff(
                file, id: id, head: sources.head, base: sources.base,
                stickyModel: stickyModel, computeSticky: computeSticky, tabColumns: tabColumns,
                layoutKey: layoutKey)
        }
        if restoring, let built = waitForKept(build) {
            finishDiff(built, of: file, cacheOnly: cacheOnly)
            return
        }
        if diffStates[file.path] == nil {
            diffStates[file.path] = .loading
        }
        inFlightDiffs.insert(file.path)
        Task {
            let built = await build()
            inFlightDiffs.remove(file.path)
            // A reload, or other commits put on show, may have replaced the file while this was running.
            guard self.revision == revision, patches[file.path] ?? nil == file.patch else { return }
            finishDiff(built, of: file, cacheOnly: cacheOnly)
        }
    }

    private func finishDiff(_ built: BuiltDiff, of file: ChangedFile, cacheOnly: Bool) {
        let state = built.state
        if case .failed = state, cacheOnly {
            // Not everything needed was kept; it is built again once GitHub can be asked.
            diffStates[file.path] = .loading
            unkeptDiffs.insert(file.path)
            return
        }
        if case .failed(let message) = state { Logger.pull.error("Could not show \(file.path): \(message)") }
        if case .ready(let diff, let id, _) = state {
            if let metrics = built.metrics {
                if metricsCache.count >= 512 { metricsCache.removeAll(keepingCapacity: true) }
                metricsCache[id] = metrics
            }
            if let scopes = built.stickyScopes {
                if stickyCache.count >= 512 { stickyCache.removeAll(keepingCapacity: true) }
                stickyCache[StickyKey(diffID: id, model: built.stickyModel)] = scopes
            }
            if let layoutKey = built.layoutKey, let layout = built.layout {
                layoutCache.append((layoutKey, layout, makeID()))
                if layoutCache.count > 256 { layoutCache.removeFirst() }
            }
            if highlights[file.path]?.diffID != id {
                highlights[file.path] = nil
            }
            diffStates[file.path] = state
            diffDidLoad(path: file.path, diff: diff)
            let priority: HighlightPriority = selection == .file(file.path) ? .high : .low
            ensureHighlight(path: file.path, diff: diff, diffID: id, priority: priority)
        } else {
            diffStates[file.path] = state
        }
    }

    func retryDiff(_ file: ChangedFile) {
        inFlightDiffs.remove(file.path)
        diffStates[file.path] = nil
        loadDiff(file, showPreview: selection == .file(file.path))
    }

    /// Loads what is needed to show a changed file and builds its diff.
    ///
    /// The head file plus GitHub's patch is enough in the common case. The base
    /// file is fetched only when that fails: GitHub sent no patch, or the file
    /// was deleted without one. When no patch was provided at all, both sides
    /// are fetched in parallel.
    private nonisolated static func buildDiff(
        _ file: ChangedFile, id: Int, head: LoadContent, base: LoadContent,
        stickyModel: StickyScrollModel, computeSticky: Bool, tabColumns: Int,
        layoutKey: LayoutKey? = nil
    ) async -> BuiltDiff {
        var headContent: FileContent?
        var baseContent: FileContent?
        var failure: Error?
        // A rename or mode change with no line changes has no diff to recover.
        let hasLineChanges = file.additions + file.deletions > 0
        let needsBaseUpfront = file.patch == nil && hasLineChanges && file.status != "added"

        if file.status != "removed", needsBaseUpfront {
            async let headFetch: Result<FileContent, Error> = {
                do { return .success(try await head()) } catch { return .failure(error) }
            }()
            async let baseFetch: Result<FileContent, Error> = {
                do { return .success(try await base()) } catch { return .failure(error) }
            }()
            switch await headFetch {
            case .success(let content): headContent = content
            case .failure(let error): failure = error
            }
            switch await baseFetch {
            case .success(let content): baseContent = content
            case .failure(let error): failure = failure ?? error
            }
        } else if file.status != "removed" {
            do {
                headContent = try await head()
            } catch {
                failure = error
            }
        }
        let headText = headContent?.text
        var diff = buildFileDiff(
            status: file.status, patch: file.patch, headText: headText, baseText: baseContent?.text)

        let headUnreadable = headContent?.reason == .binary || headContent?.reason == .tooLarge
        let incomplete = diff == nil || diff?.source == .hunks || diff?.source == .content
        if baseContent == nil, incomplete, hasLineChanges, !headUnreadable, file.status != "added" {
            do {
                baseContent = try await base()
                if let baseText = baseContent?.text {
                    diff =
                        buildFileDiff(status: file.status, patch: file.patch, headText: headText, baseText: baseText)
                        ?? diff
                }
            } catch {
                failure = failure ?? error
            }
        }

        if let diff, !diff.rows.isEmpty {
            let metrics = DiffMetrics.compute(for: diff, tabColumns: tabColumns)
            let scopes = computeSticky ? computeStickyScopes(diff, path: file.path, model: stickyModel) : nil
            let layout = layoutKey.map { key in
                buildLayout(
                    diff: diff, mode: key.mode, collapseUnchanged: key.collapse, expandedFolds: key.folds,
                    threads: key.threads, collapsedThreads: key.collapsedThreads, composer: key.composer,
                    floatingComments: key.floatingComments, approximateThreads: key.approximateThreads)
            }
            return BuiltDiff(
                state: .ready(diff, id: id), metrics: metrics, stickyModel: stickyModel, stickyScopes: scopes,
                layoutKey: layoutKey, layout: layout)
        }
        switch headContent?.reason ?? baseContent?.reason {
        case .binary:
            return BuiltDiff(
                state: .unavailable("Binary file"), metrics: nil, stickyModel: stickyModel, stickyScopes: nil,
                layoutKey: nil, layout: nil)
        case .tooLarge:
            return BuiltDiff(
                state: .unavailable("This file is too large to show"), metrics: nil, stickyModel: stickyModel,
                stickyScopes: nil, layoutKey: nil, layout: nil)
        case .missing:
            return BuiltDiff(
                state: .unavailable("This file's content is not available"), metrics: nil, stickyModel: stickyModel,
                stickyScopes: nil, layoutKey: nil, layout: nil)
        case nil: break
        }
        if let failure {
            return BuiltDiff(
                state: .failed(failure.localizedDescription), metrics: nil, stickyModel: stickyModel, stickyScopes: nil,
                layoutKey: nil, layout: nil)
        }
        return BuiltDiff(
            state: .ready(diff ?? .empty, id: id), metrics: nil, stickyModel: stickyModel, stickyScopes: nil,
            layoutKey: nil, layout: nil)
    }

    /// Precomputed column metrics for a diff, cached by diff ID.
    func metrics(for diff: FileDiff, diffID: Int) -> DiffMetrics {
        if let cached = metricsCache[diffID] { return cached }
        let computed = DiffMetrics.compute(for: diff, tabColumns: Theme.tabColumns)
        if metricsCache.count >= 512 { metricsCache.removeAll(keepingCapacity: true) }
        metricsCache[diffID] = computed
        return computed
    }

    /// Enclosing scopes for sticky headers, cached by diff ID and model.
    func stickyScopes(for path: String, diff: FileDiff, diffID: Int) -> StickyScopes {
        guard app.stickySignatures else { return .empty }
        let key = StickyKey(diffID: diffID, model: app.stickyModel)
        if let cached = stickyCache[key] { return cached }
        let computed = computeStickyScopes(diff, path: path, model: app.stickyModel)
        if stickyCache.count >= 512 { stickyCache.removeAll(keepingCapacity: true) }
        stickyCache[key] = computed
        return computed
    }

    /// The rows to display for a file, rebuilt only when something they depend on changes.
    func layout(for path: String, diff: FileDiff, diffID: Int) -> (layout: DiffLayout, version: Int) {
        let threads = threads(for: path)
        let key = LayoutKey(
            path: path, diffID: diffID, mode: app.viewMode, collapse: app.collapseUnchanged,
            folds: expandedFolds[path] ?? [], threads: threads,
            collapsedThreads: Set(threads.filter { !isExpanded($0) }.map(\.id)), composer: composer,
            floatingComments: app.commentDisplayStyle == .floating, approximateThreads: showsCommits)
        if let index = layoutCache.firstIndex(where: { $0.key == key }) {
            let entry = layoutCache[index]
            if index != layoutCache.count - 1 {
                layoutCache.remove(at: index)
                layoutCache.append(entry)
            }
            return (entry.layout, entry.version)
        }
        let layout = buildLayout(
            diff: diff, mode: key.mode, collapseUnchanged: key.collapse, expandedFolds: key.folds,
            threads: key.threads, collapsedThreads: key.collapsedThreads, composer: key.composer,
            floatingComments: key.floatingComments, approximateThreads: key.approximateThreads)
        let version = makeID()
        layoutCache.append((key, layout, version))
        if layoutCache.count > 256 { layoutCache.removeFirst() }
        return (layout, version)
    }

    func expandFold(_ id: Int) {
        guard case .file(let path) = selection else { return }
        expandedFolds[path, default: []].insert(id)
    }

    func ensureHighlight(path: String, diff: FileDiff, diffID: Int, priority: HighlightPriority = .high) {
        let key = "\(diffID)"
        if let existing = highlightKeys[path], existing.key == key {
            if existing.done || priority == .low { return }
        }
        let token = makeID()
        highlightKeys[path] = (key, token, false)
        Task {
            let outcome = await SyntaxHighlighter.shared.highlight(diff, path: path, priority: priority)
            guard let current = highlightKeys[path], current.key == key else { return }
            switch outcome {
            case .done(let result):
                highlightKeys[path] = (key, token, true)
                highlights[path] = result.map { (diffID, $0) }
            case .cancelled:
                // Only clear if no newer request for this path superseded us.
                if current.token == token, !current.done { highlightKeys[path] = nil }
            }
        }
    }

    func requestScroll(_ target: ScrollTarget) {
        scrollRequest = ScrollRequest(id: makeID(), target: target)
    }

    // MARK: Find in file

    private(set) var find: FindState? {
        didSet {
            if find == nil { findFocus = 0 }
        }
    }
    private(set) var findFocus = 0
    private(set) var revealRequest: RevealRequest?
    /// The text selected in the diff, if it is on one line. Find and search start from it.
    @ObservationIgnored var selectedText: String?
    @ObservationIgnored private var lastFindQuery = SearchQuery()
    @ObservationIgnored private var findCache: (diffID: Int, query: SearchQuery, value: FindHighlights)?

    private static let maxFindMatches = 10_000

    /// Matches of the find query in the open file, and which one is current.
    func findHighlights() -> FindHighlights? {
        guard let find, case .file(let path) = selection, case .ready(let diff, let id, _) = diffState(for: path) else {
            return nil
        }
        var value: FindHighlights
        if let cached = findCache, cached.diffID == id, cached.query == find.query {
            value = cached.value
        } else {
            value = FindHighlights()
            do {
                if let regex = try compileQuery(find.query) {
                    value.matches = findMatches(in: diff.rows.map(\.text), regex, limit: Self.maxFindMatches)
                    for match in value.matches { value.byRow[match.line, default: []].append(match.range) }
                }
            } catch {
                value.error = error.localizedDescription
            }
            findCache = (id, find.query, value)
        }
        value.current =
            value.matches.first { $0.line > find.row || ($0.line == find.row && $0.range.lowerBound >= find.start) }
            ?? value.matches.first
        return value
    }

    func openFind() {
        guard case .file = selection else {
            NSSound.beep()
            return
        }
        let seed = selectedText
        var query = find?.query ?? lastFindQuery
        if let seed { query.text = seed }
        if find == nil {
            find = FindState(query: query, row: diffNavigator?.topVisibleRow() ?? 0, start: 0)
        } else {
            find?.query = query
        }
        lastFindQuery = query
        findFocus += 1
        revealCurrentMatch()
    }

    func setFindQuery(_ query: SearchQuery) {
        guard find != nil, find?.query != query else { return }
        find?.query = query
        lastFindQuery = query
        revealCurrentMatch()
    }

    /// Moves to the next or previous match, wrapping around the file.
    func stepFind(_ direction: Int) {
        if find == nil {
            guard case .file = selection else { return }
            find = FindState(query: lastFindQuery, row: diffNavigator?.topVisibleRow() ?? 0, start: 0)
        }
        guard let highlights = findHighlights(), let current = highlights.current,
            let index = highlights.matches.firstIndex(of: current)
        else {
            NSSound.beep()
            return
        }
        let count = highlights.matches.count
        let next = highlights.matches[((index + direction) % count + count) % count]
        find?.row = next.line
        find?.start = next.range.lowerBound
        revealCurrentMatch()
    }

    func closeFind() {
        find = nil
    }

    private func revealCurrentMatch() {
        guard let current = findHighlights()?.current else { return }
        revealRequest = RevealRequest(id: makeID(), row: current.line, start: current.range.lowerBound)
    }

    // MARK: Search in repository

    private(set) var searchOpen = false
    /// Path of an unchanged file explicitly opened from search, kept visible across session reloads.
    private(set) var openedUnchangedPath: String?
    var searchQuery = SearchQuery()
    private(set) var searchFocus = 0
    private(set) var searchResults: SearchResults?
    /// The query `searchResults` answers, which can lag behind `searchQuery` while typing.
    private(set) var searchedQuery = SearchQuery()
    private(set) var searchError: String?
    private(set) var isSearching = false

    /// Identifies the tree being searched so `SearchPanel` re-runs when switching PRs or sessions.
    var searchScope: String? {
        isSession ? session?.folder : detail?.headOid
    }

    func openSearch() {
        guard !isSession || session?.folder != nil else {
            NSSound.beep()
            return
        }
        if let seed = selectedText { searchQuery.text = seed }
        searchOpen = true
        searchFocus += 1
    }

    func closeSearch() {
        searchOpen = false
    }

    func toggleSearch() {
        if searchOpen { closeSearch() } else { openSearch() }
    }

    /// Searches the repository: via grep in the local checkout for a session, or the head commit's
    /// archive for a pull request. Waits briefly first so typing cancels rather than searching per keystroke.
    func search(_ query: SearchQuery, context: Int) async {
        guard !query.text.isEmpty else {
            searchResults = nil
            searchError = nil
            isSearching = false
            return
        }
        if isSession {
            guard let folder = session?.folder else {
                searchResults = nil
                searchError = nil
                isSearching = false
                return
            }
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            isSearching = true
            defer { if !Task.isCancelled { isSearching = false } }
            do {
                let cancellation = SearchCancellation()
                let work = Task.detached(priority: .userInitiated) {
                    try Checkout.search(in: folder, query: query, context: context, cancellation: cancellation)
                }
                let results = try await withTaskCancellationHandler {
                    try await work.value
                } onCancel: {
                    cancellation.cancel()
                }
                guard !Task.isCancelled, self.session?.folder == folder else { return }
                searchResults = results
                searchedQuery = query
                searchError = nil
            } catch {
                guard !Task.isCancelled else { return }
                Logger.pull.error("Local search failed: \(error)")
                searchResults = nil
                searchError = error.localizedDescription
            }
            return
        }

        guard let detail else {
            searchResults = nil
            searchError = nil
            isSearching = false
            return
        }
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        isSearching = true
        defer { if !Task.isCancelled { isSearching = false } }
        let ref = ref
        let client = client
        let head = detail.headOid
        do {
            let files = try await RepositoryFilesCache.shared.files(ref, sha: head) {
                try await client.repositoryFiles(ref, sha: head)
            }
            guard !Task.isCancelled else { return }
            let flag = CancelFlag()
            let work = Task.detached(priority: .userInitiated) {
                try searchFiles(files, query: query, context: context, isCancelled: { flag.isCancelled })
            }
            let results = try await withTaskCancellationHandler {
                try await work.value
            } onCancel: {
                flag.cancel()
            }
            guard !Task.isCancelled, self.detail?.headOid == head else { return }
            searchResults = results
            searchedQuery = query
            searchError = nil
        } catch {
            guard !Task.isCancelled else { return }
            Logger.pull.error("Search failed: \(error)")
            app.handleAuthFailure(error)
            searchResults = nil
            searchError = error.localizedDescription
        }
    }

    /// Opens a file and jumps to a position (used by Back/Forward navigation and Go to Definition).
    func navigateToFile(_ path: String, position: InitialPosition) {
        if isSession {
            if sessionChanges?.head != .worktree { setSessionShown(.all) }
            openedUnchangedPath = file(at: path) == nil ? path : nil
        } else {
            showCommits(nil)
            openedUnchangedPath = nil
        }
        select(.file(path), position: position)
    }

    // MARK: Go to Definition

    private(set) var definitionPicker: DefinitionPickerState?
    private(set) var definitionHighlight: DefinitionHighlight?
    @ObservationIgnored private var definitionTask: Task<Void, Never>?
    @ObservationIgnored private var definitionHighlightTask: Task<Void, Never>?
    @ObservationIgnored private var definitionID = 0

    func dismissDefinitionPicker() {
        definitionPicker = nil
    }

    /// Resolves and jumps to the definition of `token` clicked in `path` at `line` (1-based head line, if any).
    func goToDefinition(
        token: SymbolToken, in path: String, line: Int?, diff: FileDiff, anchorRect: CGRect
    ) {
        definitionTask?.cancel()
        definitionPicker = nil

        // Reconstruct full head text only when the diff has no gaps; otherwise let repo archive/checkout supply it.
        let fullText: String? =
            diff.gaps.isEmpty
            ? diff.rows.compactMap { $0.kind == .del ? nil : $0.text }.joined(separator: "\n")
            : nil

        definitionTask = Task { [weak self] in
            guard let self else { return }
            let result: DefinitionResult
            if isSession {
                guard let folder = session?.folder else { return }
                let cancellation = SearchCancellation()
                let work = Task.detached(priority: .userInitiated) {
                    try Checkout.findDefinitions(
                        in: folder, token: token, currentPath: path, currentLine: line, currentText: fullText,
                        cancellation: cancellation)
                }
                do {
                    result = try await withTaskCancellationHandler {
                        try await work.value
                    } onCancel: {
                        cancellation.cancel()
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    app.showToast("Could not search for \"\(token.name)\": \(error.localizedDescription)")
                    return
                }
            } else {
                guard let detail else { return }
                let ref = ref
                let client = client
                let head = detail.headOid
                // Show a subtle loading notice only if downloading the repo archive takes a moment.
                let slowToast = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(350))
                    guard !Task.isCancelled else { return }
                    self?.app.showToast("Loading repository files for \"\(token.name)\"…")
                }
                defer { slowToast.cancel() }
                do {
                    let files = try await RepositoryFilesCache.shared.files(ref, sha: head) {
                        try await client.repositoryFiles(ref, sha: head)
                    }
                    slowToast.cancel()
                    guard !Task.isCancelled, self.detail?.headOid == head else { return }
                    result = await Task.detached(priority: .userInitiated) {
                        findDefinitions(
                            in: files, token: token, currentPath: path, currentLine: line, currentText: fullText)
                    }.value
                } catch {
                    slowToast.cancel()
                    guard !Task.isCancelled else { return }
                    app.handleAuthFailure(error)
                    app.showToast("Could not look up \"\(token.name)\": \(error.localizedDescription)")
                    return
                }
            }

            guard !Task.isCancelled else { return }
            if let immediate = result.immediateTarget {
                jumpToDefinition(immediate, fromPath: path, fromLine: line)
            } else if !result.targets.isEmpty {
                definitionID += 1
                definitionPicker = DefinitionPickerState(
                    id: definitionID,
                    symbol: token.name,
                    fromPath: path,
                    fromLine: line,
                    targets: result.targets,
                    anchorRect: anchorRect)
            } else if result.alreadyAtDefinition {
                app.showToast("Already at definition of \(token.name)")
            } else {
                app.showToast("No definition found for \"\(token.name)\"")
            }
        }
    }

    func jumpToDefinition(_ target: DefinitionTarget, fromPath: String, fromLine: Int?) {
        definitionPicker = nil
        app.recordNavigationJump(fromFile: fromPath, fromLine: fromLine, toFile: target.path, toLine: target.line)
        navigateToFile(target.path, position: .line(target.line))

        if target.length > 0 {
            definitionID += 1
            let highlightID = definitionID
            let range = target.column..<(target.column + target.length)
            definitionHighlight = DefinitionHighlight(id: highlightID, path: target.path, line: target.line, range: range)
            definitionHighlightTask?.cancel()
            definitionHighlightTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(1600))
                guard !Task.isCancelled, self?.definitionHighlight?.id == highlightID else { return }
                self?.definitionHighlight = nil
            }
        }
    }

    /// Opens a search result, with find set to the match so that stepping continues from it.
    func openSearchResult(path: String, line: Int, start: Int?) {
        let query = searchedQuery
        if isSession {
            if sessionChanges?.head != .worktree { setSessionShown(.all) }
            openedUnchangedPath = file(at: path) == nil ? path : nil
        } else {
            // Results are lines of the head commit, which the commits on show may predate.
            showCommits(nil)
            openedUnchangedPath = nil
        }
        select(.file(path), position: .line(line))
        guard let start else { return }
        lastFindQuery = query
        if case .ready(let diff, _, _) = diffState(for: path), let row = diff.rows.firstIndex(where: { $0.newLine == line }) {
            findFocus = 0
            find = FindState(query: query, row: row, start: start)
            revealCurrentMatch()
        } else {
            pendingFind = (path, line, FindState(query: query, row: 0, start: start))
        }
    }

    /// Find for a search result whose file was still loading when it was opened.
    @ObservationIgnored private var pendingFind: (path: String, line: Int, state: FindState)?

    private func diffDidLoad(path: String, diff: FileDiff) {
        guard let pending = pendingFind else { return }
        pendingFind = nil
        guard pending.path == path, selection == .file(path) else { return }
        var state = pending.state
        state.row = diff.rows.firstIndex { $0.newLine == pending.line } ?? 0
        findFocus = 0
        find = state
    }

    // MARK: Line selection and comments

    /// The Cursor session to send diff replies to: this session itself, or the matching
    /// session on an open pull request authored by the viewer — only when we have a direct API
    /// to send into that existing chat (Cloud Agents API for `bc-*`, or Cursor Desktop Bridge for local chats).
    var cursorSession: CursorSession? {
        let candidate: CursorSession?
        if let session {
            candidate = session
        } else if let detail, detail.viewerDidAuthor, detail.summary.state == .open {
            candidate = branchSession ?? app.session(for: detail.summary)
        } else {
            candidate = nil
        }
        guard let candidate else { return nil }
        return candidate.isCloud || app.desktopBridgeAvailable ? candidate : nil
    }

    /// Whether a row takes part in a selection on the given side.
    private func onSide(_ row: DiffRow, _ side: DiffSide) -> Bool {
        side == .left ? row.kind != .add : row.kind != .del
    }

    /// Whether a line can receive a GitHub review comment. Of the commits on show,
    /// only new lines that are still at the pull request's head do.
    private func isGitHubCommentable(_ row: DiffRow, side: DiffSide) -> Bool {
        if isSession || pendingShown != nil { return false }
        guard showsCommits else { return row.commentable }
        guard side == .right, let line = row.newLine, case .file(let path) = selection else { return false }
        return runLines(for: path)?.headLine(line) != nil
    }

    /// Whether a line of the open file can be highlighted and commented on (either for Cursor or GitHub).
    func isCommentable(_ row: DiffRow, side: DiffSide) -> Bool {
        if cursorSession != nil { return onSide(row, side) }
        return isGitHubCommentable(row, side: side)
    }

    /// Whether the active composer placement can also be posted as a GitHub review comment.
    func canPostToGitHub(_ placement: ComposerPlacement, in diff: FileDiff) -> Bool {
        guard !isSession, pendingShown == nil, let file = selectedFile else { return false }
        switch placement {
        case .file:
            return !showsCommits || runLines(for: file.path) != nil
        case .line(let anchor):
            guard diff.rows.indices.contains(anchor.startRowIndex), diff.rows.indices.contains(anchor.rowIndex) else {
                return false
            }
            for i in anchor.startRowIndex...anchor.rowIndex where onSide(diff.rows[i], anchor.side) {
                if !isGitHubCommentable(diff.rows[i], side: anchor.side) { return false }
            }
            return true
        }
    }

    var canCommentOnFile: Bool {
        guard let file = selectedFile else { return false }
        if cursorSession != nil { return true }
        guard !isSession, pendingShown == nil else { return false }
        return !showsCommits || runLines(for: file.path) != nil
    }

    func isSelected(_ rowIndex: Int, side: DiffSide, in diff: FileDiff) -> Bool {
        guard let selection = lineSelection, selection.side == side else { return false }
        return rowIndex >= selection.start && rowIndex <= selection.end && onSide(diff.rows[rowIndex], side)
    }

    func selectLine(_ rowIndex: Int, side: DiffSide, extend: Bool, in diff: FileDiff) {
        if extend, let current = lineSelection, current.side == side {
            // Extend from whichever end is farther from the click.
            let anchor = abs(rowIndex - current.start) >= abs(rowIndex - current.end) ? current.start : current.end
            lineSelection = validRange(diff.rows, side, anchor, rowIndex)
        } else if lineSelection == LineSelection(side: side, start: rowIndex, end: rowIndex) {
            lineSelection = nil
        } else {
            lineSelection = LineSelection(side: side, start: rowIndex, end: rowIndex)
        }
    }

    /// Selects the lines from where a drag began to where it is, unless one
    /// comment cannot span them, in which case the selection stays as it was.
    func dragLines(from anchor: Int, to rowIndex: Int, side: DiffSide, in diff: FileDiff) {
        let range = validRange(diff.rows, side, anchor, rowIndex)
        guard range.start == min(anchor, rowIndex), range.end == max(anchor, rowIndex), range != lineSelection else {
            return
        }
        lineSelection = range
    }

    /// GitHub accepts a multi-line comment only when every line of the range is
    /// part of the diff. Returns the range if it qualifies, otherwise just its end.
    private func validRange(_ rows: [DiffRow], _ side: DiffSide, _ a: Int, _ b: Int) -> LineSelection {
        let start = min(a, b)
        let end = max(a, b)
        let single = LineSelection(side: side, start: b, end: b)
        for i in start...end where onSide(rows[i], side) && !isCommentable(rows[i], side: side) { return single }
        // The range must begin and end on lines that exist on this side.
        guard onSide(rows[start], side), onSide(rows[end], side) else { return single }
        return LineSelection(side: side, start: start, end: end)
    }

    func openComposer(at rowIndex: Int, side: DiffSide) {
        var range = LineSelection(side: side, start: rowIndex, end: rowIndex)
        if let current = lineSelection, current.side == side, rowIndex >= current.start, rowIndex <= current.end {
            range = current
        }
        lineSelection = range
        composer = .line(ComposerAnchor(rowIndex: range.end, startRowIndex: range.start, side: side))
    }

    /// Opens the comment box for the selected lines, or for the whole file when none are selected.
    func comment() {
        guard cursorSession != nil || !isSession, case .file = selection,
            case .ready = selectedFile.map({ diffState(for: $0.path) })
        else {
            return
        }
        if let current = lineSelection {
            composer = .line(ComposerAnchor(rowIndex: current.end, startRowIndex: current.start, side: current.side))
        } else {
            commentOnFile()
        }
    }

    func commentOnFile() {
        guard canCommentOnFile else { return }
        composer = .file
        requestScroll(.top)
    }

    func closeComposer() {
        composer = nil
        lineSelection = nil
    }

    /// Dismisses the innermost thing that is open. Returns false if there was nothing.
    func cancel() -> Bool {
        if composer != nil || lineSelection != nil {
            closeComposer()
            return true
        }
        if find != nil {
            closeFind()
            return true
        }
        return false
    }

    var commentsStartReview: Bool { app.commentsStartReview }

    var newCommentDraftKey: String {
        if case .file(let path) = selection { "new:\(path)" } else { "new" }
    }

    func isBusy(_ id: String) -> Bool {
        busy.contains(id)
    }

    func submitNewComment(publish: Bool) async {
        guard case .file(let path) = selection, let composer, case .ready(let diff, _, _) = diffState(for: path) else {
            return
        }
        let key = newCommentDraftKey
        let body = (drafts[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return }

        // The commits on show have lines of their own, which comments go on at the pull request's head.
        let run = showsCommits ? runLines(for: path) : nil
        if showsCommits && run == nil { return }
        let target: CommentTarget
        switch composer {
        case .file:
            target = .file
        case .line(let anchor):
            let line = { (index: Int) -> Int? in
                let row = diff.rows[index]
                guard let line = anchor.side == .left ? row.oldLine : row.newLine else { return nil }
                guard let run else { return line }
                return run.headLine(line)
            }
            guard let end = line(anchor.rowIndex) else { return }
            if let start = line(anchor.startRowIndex), start != end {
                target = .lines(start: start, startSide: anchor.side, line: end, side: anchor.side)
            } else {
                target = .line(end, side: anchor.side)
            }
        }
        let headPath = run?.headPath ?? path
        let change = PullChange.addThread(path: headPath, target: target, body: body, publish: publish)
        let optimisticID = "optimistic-\(UUID().uuidString)"
        let isPending = !publish || detail?.pendingReviewID != nil
        let optimisticComment = ReviewComment(
            id: optimisticID,
            author: viewerActor,
            body: body,
            createdAt: .now,
            isPending: isPending,
            viewerCanDelete: false,
            isSending: true
        )
        let optimisticThread: ReviewThread
        switch target {
        case .file:
            optimisticThread = ReviewThread(
                id: optimisticID,
                path: headPath,
                line: nil,
                isFileLevel: true,
                viewerCanReply: false,
                viewerCanResolve: false,
                viewerCanUnresolve: false,
                comments: [optimisticComment]
            )
        case .line(let line, let side):
            optimisticThread = ReviewThread(
                id: optimisticID,
                path: headPath,
                line: line,
                side: side,
                viewerCanReply: false,
                viewerCanResolve: false,
                viewerCanUnresolve: false,
                comments: [optimisticComment]
            )
        case .lines(let start, let startSide, let line, let side):
            optimisticThread = ReviewThread(
                id: optimisticID,
                path: headPath,
                line: line,
                startLine: start,
                side: side,
                startSide: startSide,
                viewerCanReply: false,
                viewerCanResolve: false,
                viewerCanUnresolve: false,
                comments: [optimisticComment]
            )
        }
        threadExpanded[optimisticID] = true
        drafts[key] = nil
        closeComposer()

        let ok = await sendOptimistic(
            change,
            id: optimisticID,
            apply: { detail in
                guard !detail.threads.contains(where: { $0.id == optimisticID }) else { return }
                detail.threads.append(optimisticThread)
            },
            remove: { detail in
                detail.threads.removeAll { $0.id == optimisticID }
            }
        )
        threadExpanded.removeValue(forKey: optimisticID)
        if !ok, (drafts[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            drafts[key] = body
        }
    }

    /// Sends the open composer's highlighted section and reply directly into the existing Cursor chat:
    /// via the Cloud Agents API for `bc-*` sessions (when an API key is set) or via Cursor Desktop Bridge.
    func submitToCursor() async {
        guard let session = cursorSession, case .file(let path) = selection, let composer,
            case .ready(let diff, _, _) = diffState(for: path)
        else {
            return
        }
        let key = newCommentDraftKey
        let body = (drafts[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return }

        let target: CursorChatTarget
        switch composer {
        case .file:
            target = .file
        case .line(let anchor):
            let lineNumber = { (index: Int) -> Int? in
                guard diff.rows.indices.contains(index) else { return nil }
                return anchor.side == .left ? diff.rows[index].oldLine : diff.rows[index].newLine
            }
            guard let end = lineNumber(anchor.rowIndex) else { return }
            let start = lineNumber(anchor.startRowIndex) ?? end
            let lines = (anchor.startRowIndex...anchor.rowIndex)
                .filter { diff.rows.indices.contains($0) && onSide(diff.rows[$0], anchor.side) }
                .map { diff.rows[$0].text }
            target = .lines(start: start, end: end, side: anchor.side, lines: lines)
        }

        let pullRef: PullRef? = isSession ? nil : ref
        let message = CursorChat.formatMessage(path: path, target: target, reply: body, pull: pullRef)

        guard !busy.contains("composer") else { return }
        busy.insert("composer")
        defer { busy.remove("composer") }

        do {
            let delivery: CursorChatDelivery
            if session.isCloud, let apiKey = app.cursorAPIKey {
                delivery = try await CursorChat.sendToCloudAgent(id: session.id, text: message, apiKey: apiKey)
            } else if app.desktopBridgeAvailable {
                delivery = try await CursorDesktopBridge.sendMessage(threadId: session.id, text: message)
            } else {
                app.showToast("Add a Grok Build API key in Settings → Logins to send to Cloud Agents.")
                return
            }
            drafts[key] = nil
            closeComposer()
            switch delivery {
            case .started: app.showToast("Sent to Grok Build", kind: .success)
            case .steered: app.showToast("Sent to Grok Build (steered)", kind: .success)
            case .queued: app.showToast("Queued in Grok Build", kind: .success)
            }
        } catch {
            Logger.pull.error("Send to Grok Build failed: \(error)")
            app.showToast(error.localizedDescription)
        }
    }

    /// Posts `drafts["comment"]` on the whole pull request.
    func comment() async {
        let key = "comment"
        let body = (drafts[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return }
        drafts[key] = nil
        let ok = await postComment(body)
        if !ok, (drafts[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            drafts[key] = body
        }
    }

    /// Posts a comment body directly on the pull request with optimistic activity insertion.
    @discardableResult
    func postComment(_ rawBody: String) async -> Bool {
        let body = rawBody.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return false }
        let optimisticID = "optimistic-\(UUID().uuidString)"
        let entry = ActivityEntry(
            id: optimisticID,
            author: viewerActor,
            date: .now,
            kind: .comment,
            body: body,
            isSending: true
        )
        return await sendOptimistic(
            .comment(body: body),
            id: optimisticID,
            apply: { detail in
                guard !detail.activity.contains(where: { $0.id == optimisticID }) else { return }
                detail.activity.append(entry)
            },
            remove: { detail in
                detail.activity.removeAll { $0.id == optimisticID }
            }
        )
    }

    func reply(to thread: ReviewThread, publish: Bool) async {
        let key = "reply:\(thread.id)"
        let body = (drafts[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return }
        let optimisticID = "optimistic-\(UUID().uuidString)"
        let threadID = thread.id
        let isPending = !publish || detail?.pendingReviewID != nil
        let optimisticComment = ReviewComment(
            id: optimisticID,
            author: viewerActor,
            body: body,
            createdAt: .now,
            isPending: isPending,
            viewerCanDelete: false,
            isSending: true
        )
        drafts[key] = nil
        replyingTo.remove(threadID)

        let ok = await sendOptimistic(
            .reply(threadID: threadID, body: body, publish: publish),
            id: optimisticID,
            apply: { detail in
                guard let index = detail.threads.firstIndex(where: { $0.id == threadID }),
                    !detail.threads[index].comments.contains(where: { $0.id == optimisticID })
                else { return }
                detail.threads[index].comments.append(optimisticComment)
            },
            remove: { detail in
                guard let index = detail.threads.firstIndex(where: { $0.id == threadID }) else { return }
                detail.threads[index].comments.removeAll { $0.id == optimisticID }
            }
        )
        if !ok, (drafts[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            drafts[key] = body
            replyingTo.insert(threadID)
        }
    }

    func isDeletingComment(_ id: String) -> Bool {
        isBusy("delete:\(id)")
    }

    func deleteComment(id: String, kind: CommentKind) async {
        _ = await send(.deleteComment(id: id, kind: kind), id: "delete:\(id)")
    }

    /// Updates the body of a comment authored by the viewer, showing the new text immediately and rolling back on failure.
    @discardableResult
    func updateComment(id: String, kind: CommentKind, body: String) async -> Bool {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let previousBody = currentCommentBody(id: id, kind: kind)
        let optimisticID = "edit:\(id):\(UUID().uuidString)"
        return await sendOptimistic(
            .updateComment(id: id, kind: kind, body: body),
            id: optimisticID,
            apply: { detail in
                Self.setCommentBody(in: &detail, id: id, kind: kind, body: body)
            },
            remove: { detail in
                if let previousBody {
                    Self.setCommentBody(in: &detail, id: id, kind: kind, body: previousBody)
                }
            }
        )
    }

    private func currentCommentBody(id: String, kind: CommentKind) -> String? {
        guard let detail else { return nil }
        switch kind {
        case .reviewComment:
            for thread in detail.threads {
                if let comment = thread.comments.first(where: { $0.id == id }) { return comment.body }
            }
            for entry in detail.activity {
                if case .review(_, _, let inline) = entry.kind,
                    let item = inline.first(where: { $0.comment.id == id })
                {
                    return item.comment.body
                }
            }
            return nil
        case .issueComment, .review:
            return detail.activity.first(where: { $0.id == id })?.body
        }
    }

    private static func setCommentBody(in detail: inout PullDetail, id: String, kind: CommentKind, body: String) {
        switch kind {
        case .reviewComment:
            for i in detail.threads.indices {
                for j in detail.threads[i].comments.indices where detail.threads[i].comments[j].id == id {
                    detail.threads[i].comments[j].body = body
                }
            }
            for i in detail.activity.indices {
                if case .review(let state, let count, var inline) = detail.activity[i].kind {
                    var changed = false
                    for j in inline.indices where inline[j].comment.id == id {
                        inline[j].comment.body = body
                        changed = true
                    }
                    if changed {
                        detail.activity[i].kind = .review(state, inlineComments: count, inline: inline)
                    }
                }
            }
        case .issueComment, .review:
            for i in detail.activity.indices where detail.activity[i].id == id {
                detail.activity[i].body = body
            }
        }
    }

    func setResolved(_ thread: ReviewThread, _ resolved: Bool) {
        // A conversation that was just resolved gets out of the way; reopening shows it.
        threadExpanded[thread.id] = !resolved
        let current = detail?.threads.first { $0.id == thread.id }?.isResolved ?? thread.isResolved
        send(.resolved(threadID: thread.id, resolved), current: current) { [weak self] on in
            self?.detail?.setThreadResolved(id: thread.id, resolved: on)
        }
    }

    func setReaction(subjectID: String, content: ReactionContent, _ reacted: Bool) {
        guard !isSession, let detail else { return }
        let current = hasReacted(subjectID: subjectID, content: content, in: detail)
        let viewerLogin = app.viewer?.login
        send(.react(subjectID: subjectID, content: content, reacted), current: current) { [weak self] on in
            guard let self, var currentDetail = self.detail else { return }
            if currentDetail.summary.id == subjectID {
                currentDetail.reactions = togglingReaction(
                    content, on: on, viewer: viewerLogin, in: currentDetail.reactions)
            }
            for i in currentDetail.activity.indices {
                if currentDetail.activity[i].id == subjectID {
                    currentDetail.activity[i].reactions = togglingReaction(
                        content, on: on, viewer: viewerLogin, in: currentDetail.activity[i].reactions)
                }
                if case .review(let state, let count, var inline) = currentDetail.activity[i].kind {
                    var inlineChanged = false
                    for j in inline.indices where inline[j].comment.id == subjectID {
                        inline[j].comment.reactions = togglingReaction(
                            content, on: on, viewer: viewerLogin, in: inline[j].comment.reactions)
                        inlineChanged = true
                    }
                    if inlineChanged {
                        currentDetail.activity[i].kind = .review(state, inlineComments: count, inline: inline)
                    }
                }
            }
            for i in currentDetail.threads.indices {
                for j in currentDetail.threads[i].comments.indices
                where currentDetail.threads[i].comments[j].id == subjectID {
                    currentDetail.threads[i].comments[j].reactions = togglingReaction(
                        content, on: on, viewer: viewerLogin, in: currentDetail.threads[i].comments[j].reactions)
                }
            }
            self.detail = currentDetail
        }
    }

    private func hasReacted(subjectID: String, content: ReactionContent, in detail: PullDetail) -> Bool {
        if detail.summary.id == subjectID {
            return detail.reactions.contains { $0.content == content && $0.viewerHasReacted }
        }
        if let entry = detail.activity.first(where: { $0.id == subjectID }) {
            return entry.reactions.contains { $0.content == content && $0.viewerHasReacted }
        }
        for thread in detail.threads {
            if let comment = thread.comments.first(where: { $0.id == subjectID }) {
                return comment.reactions.contains { $0.content == content && $0.viewerHasReacted }
            }
        }
        return false
    }

    func isViewed(_ path: String) -> Bool {
        showsUncommitted ? localStagedPaths.contains(path) : viewedPaths.contains(path)
    }

    func setViewed(_ path: String, _ viewed: Bool) {
        if let folder = isSession ? session?.folder : (showsUncommitted ? branchSession?.folder : nil) {
            if let file = file(at: path) { setStaged(file, viewed, folder: folder) }
            return
        }
        send(.viewed(path: path, viewed), current: isViewed(path)) { [weak self] on in
            if on { self?.viewedPaths.insert(path) } else { self?.viewedPaths.remove(path) }
        }
    }

    // MARK: Changes on GitHub

    /// On/off changes on their way, by key: which way was asked for last, and how to show it. Every load is shown
    /// with them on top.
    @ObservationIgnored private var unsent: [String: (on: Bool, show: (Bool) -> Void)] = [:]
    /// Comments currently being posted to GitHub, re-applied on top of any refresh until their send succeeds.
    @ObservationIgnored private var optimisticComments: [(id: String, apply: (inout PullDetail) -> Void)] = []
    /// The one-off change sent last, which the next waits for, so that they reach GitHub in the order they were
    /// made: a comment added just before submitting the review is in it.
    @ObservationIgnored private var lastOneOff: Task<Void, Never>?

    private var viewerActor: Actor? {
        app.viewer.map { Actor(login: $0.login, avatarURL: $0.avatarURL) }
    }
    /// On/off changes that have been on their way long enough to show it, which a quick one never does.
    private(set) var slow: Set<String> = []
    private static let slowAfter = Duration.seconds(2)

    func isSlow(_ change: PullChange) -> Bool {
        change.toggle.map { slow.contains($0.key) } ?? false
    }

    /// Shows an on/off change at once, then sends it to GitHub, one request at a time per key. Changes made while
    /// one is out go in the next, as the latest only, so quick toggles end where the last one left them. If a
    /// request fails, what it changed goes back to what GitHub has. `current` is what is showing before the change.
    private func send(_ change: PullChange, current: Bool, show: @escaping (Bool) -> Void) {
        let client = client
        let ref = ref
        turn(change, current: current, show: show) { try await client.send($0, to: ref) } done: { [weak self] in
            await self?.app.invalidate(change.affects, for: ref)
        }
    }

    /// `send` with a way of sending of its own, for changes that go to a checkout rather than to GitHub.
    private func turn(
        _ change: PullChange, current: Bool, show: @escaping (Bool) -> Void,
        send: @escaping (PullChange) async throws -> Void, done: @escaping () async -> Void
    ) {
        guard let (key, on) = change.toggle else { return }
        unsent[key] = (on, show)
        show(on)
        guard !busy.contains(key) else { return }
        busy.insert(key)
        let slowly = Task {
            try? await Task.sleep(for: Self.slowAfter)
            if !Task.isCancelled { slow.insert(key) }
        }
        Task {
            let (sent, error) = await sendLatest(
                from: current, wanted: { unsent[key]?.on ?? current }, send: { try await send(change.turned($0)) })
            slowly.cancel()
            slow.remove(key)
            unsent[key] = nil
            busy.remove(key)
            if let error {
                Logger.pull.error("\(key, privacy: .public) failed: \(error)")
                show(sent)
                app.handleAuthFailure(error)
                app.showToast(error.localizedDescription)
            }
            if sent != current { await done() }
        }
    }

    /// Sends a change whose result only GitHub can tell, after any sent before it, then loads again what it affects.
    /// Returns whether GitHub took it. `id` names it while it is out, which keeps it from being sent twice.
    private func send(_ change: PullChange, id: String) async -> Bool {
        guard !busy.contains(id) else { return false }
        busy.insert(id)
        defer { busy.remove(id) }
        let client = client
        let ref = ref
        let previous = lastOneOff
        let request = Task { () -> (any Error)? in
            await previous?.value
            do {
                try await client.send(change, to: ref)
                return nil
            } catch {
                return error
            }
        }
        lastOneOff = Task { _ = await request.value }
        if let error = await request.value {
            Logger.pull.error("\(id, privacy: .public) failed: \(error)")
            app.handleAuthFailure(error)
            app.showToast(error.localizedDescription)
            return false
        }
        Logger.pull.info("\(id, privacy: .public) done")
        await app.invalidate(change.affects, for: ref)
        return true
    }

    /// Shows a new comment optimistically with a sending indicator, posts it in order after any earlier one-off
    /// changes, then refreshes from GitHub so the confirmed comment replaces it without flickering.
    private func sendOptimistic(
        _ change: PullChange,
        id: String,
        apply: @escaping (inout PullDetail) -> Void,
        remove: @escaping (inout PullDetail) -> Void
    ) async -> Bool {
        optimisticComments.append((id: id, apply: apply))
        if var current = detail {
            apply(&current)
            detail = current
        }

        let client = client
        let ref = ref
        let previous = lastOneOff
        let request = Task { () -> (any Error)? in
            await previous?.value
            do {
                try await client.send(change, to: ref)
                return nil
            } catch {
                return error
            }
        }
        lastOneOff = Task { _ = await request.value }

        if let error = await request.value {
            optimisticComments.removeAll { $0.id == id }
            if var current = detail {
                remove(&current)
                detail = current
            }
            Logger.pull.error("\(id, privacy: .public) failed: \(error)")
            app.handleAuthFailure(error)
            app.showToast(error.localizedDescription)
            return false
        }

        Logger.pull.info("\(id, privacy: .public) done")
        // Drop the overlay before invalidating (without removing it from the current `detail` yet) so the
        // optimistic comment stays visible while the refresh fetches, then swaps cleanly to GitHub's version.
        optimisticComments.removeAll { $0.id == id }
        await app.invalidate(change.affects, for: ref)
        return true
    }

    /// Loads again the pull request and how it can merge, as far as `records` asks.
    func loadAgain(_ records: Set<Record>) async {
        if records.contains(.pull) { await load() }
        if records.contains(.mergeOptions), detail?.showsMergeInPopover == true { await loadMergeOptions() }
    }

    /// Marks the current file viewed (or staged for uncommitted changes) and, with `advance`, moves on to the next one still to review.
    func toggleViewed(advance: Bool = true) {
        guard let file = selectedFile else { return }
        guard stagesFiles || isInPull(file.path) else {
            if pendingShown != nil {
                app.showToast("This file isn't in the pull request on GitHub yet, so it can't be marked as viewed.")
            }
            return
        }
        let wasViewed = isViewed(file.path)
        setViewed(file.path, !wasViewed)
        guard advance, !wasViewed, let index = orderedFiles.firstIndex(where: { $0.path == file.path }) else { return }
        let later = orderedFiles[(index + 1)...].first { !isViewed($0.path) }
        if let next = later ?? orderedFiles[..<index].first(where: { !isViewed($0.path) }) {
            select(.file(next.path))
        }
    }

    func submitReview(_ event: ReviewEvent, body: String) async -> Bool {
        await send(.submitReview(event, body: body), id: "review")
    }

    func discardReview() async -> Bool {
        await send(.discardReview, id: "review")
    }

    // MARK: Reviewers & Mentions

    private(set) var cachedReviewerCandidates: [ReviewerCandidate]?
    private(set) var isLoadingMentionCandidates = false

    var initialReviewerCandidates: [ReviewerCandidate] {
        guard !isSession else { return [] }
        if let cachedReviewerCandidates { return cachedReviewerCandidates }
        return app.cache.reviewerCandidates(owner: ref.owner, repo: ref.repo)?.candidates ?? []
    }

    var mentionCandidates: [MentionCandidate] {
        let participants = detail.map { pullMentionParticipants(from: $0) } ?? []
        return mergeMentionCandidates(participants: participants, remote: initialReviewerCandidates)
    }

    func ensureMentionCandidatesLoaded() {
        guard !isSession else { return }
        if let cached = app.cache.reviewerCandidates(owner: ref.owner, repo: ref.repo) {
            cachedReviewerCandidates = cached.candidates
            if Date.now.timeIntervalSince(cached.updatedAt) < 5 * 60 { return }
        }
        Task { _ = await loadReviewerCandidates() }
    }

    func prewarmReviewerCandidates() {
        guard !isSession else { return }
        if let cached = app.cache.reviewerCandidates(owner: ref.owner, repo: ref.repo) {
            if cachedReviewerCandidates == nil { cachedReviewerCandidates = cached.candidates }
            if Date.now.timeIntervalSince(cached.updatedAt) < 5 * 60 { return }
        }
        Task { _ = await loadReviewerCandidates() }
    }

    func loadReviewerCandidates(forceRefresh: Bool = false) async -> [ReviewerCandidate] {
        guard !isSession else { return [] }
        isLoadingMentionCandidates = initialReviewerCandidates.isEmpty
        defer { isLoadingMentionCandidates = false }
        let loaded = await app.loadReviewerCandidates(for: ref, forceRefresh: forceRefresh)
        if !loaded.isEmpty || cachedReviewerCandidates == nil {
            cachedReviewerCandidates = loaded
        }
        return cachedReviewerCandidates ?? loaded
    }

    func searchGitHubUsers(_ query: String) async -> [ReviewerCandidate] {
        guard !isSession else { return [] }
        do {
            return try await client.searchGitHubUsers(query)
        } catch is CancellationError {
            return []
        } catch {
            Logger.pull.error("Could not search GitHub users for \(query): \(error)")
            app.handleAuthFailure(error)
            return []
        }
    }

    /// Uploads an image attachment to GitHub for embedding in a PR or review comment.
    func uploadCommentImage(filename: String, contentType: String, data: Data) async throws -> URL {
        guard !isSession else {
            throw GitHubError("Image uploads are only available on GitHub pull requests.", status: 400)
        }
        guard let client = app.client else {
            throw GitHubError("Sign in to GitHub to upload images.", status: 401)
        }
        do {
            return try await client.uploadAttachment(
                owner: ref.owner,
                repo: ref.repo,
                filename: filename,
                contentType: contentType,
                data: data
            )
        } catch {
            app.handleAuthFailure(error)
            throw error
        }
    }

    @discardableResult
    func requestReviewer(_ login: String, avatarURL: URL? = nil, isTeam: Bool = false) async -> Bool {
        let trimmed = login.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isSession else { return false }
        let previous = detail?.reviewers
        if var current = detail?.reviewers {
            let lowered = trimmed.lowercased()
            if let index = current.firstIndex(where: {
                (isTeam ? $0.teamSlug?.lowercased() : $0.reviewer.login.lowercased()) == lowered
            }) {
                current[index].state = nil
            } else {
                current.append(
                    ReviewerState(
                        reviewer: Actor(login: trimmed, avatarURL: avatarURL),
                        state: nil,
                        teamSlug: isTeam ? trimmed : nil))
            }
            detail?.reviewers = current
        }
        let ok = await send(
            .requestReviewer(login: trimmed, isTeam: isTeam),
            id: "reviewer:\(isTeam ? "team:" : "")\(trimmed.lowercased())")
        if !ok, let previous { detail?.reviewers = previous }
        return ok
    }

    @discardableResult
    func removeReviewer(_ entry: ReviewerState) async -> Bool {
        guard entry.state == nil, !isSession else { return false }
        let isTeam = entry.teamSlug != nil
        let target = entry.teamSlug ?? entry.reviewer.login
        let previous = detail?.reviewers
        detail?.reviewers.removeAll { $0 == entry }
        let ok = await send(
            .removeReviewer(login: target, isTeam: isTeam),
            id: "reviewer:\(isTeam ? "team:" : "")\(target.lowercased())")
        if !ok, let previous { detail?.reviewers = previous }
        return ok
    }

    // MARK: Merging

    private(set) var mergeOptions: MergeOptions?
    private(set) var mergeOptionsError: String?

    /// Looks up how the viewer may merge. GitHub works out whether a pull request can merge only once asked,
    /// so an unknown answer is asked again a few times before it is shown.
    func loadMergeOptions() async {
        let client = client
        let ref = ref
        mergeOptionsError = nil
        do {
            var options = try await client.mergeOptions(ref)
            for _ in 0..<3 where options.status == .unknown {
                try await Task.sleep(for: .seconds(1.5))
                options = try await client.mergeOptions(ref)
            }
            mergeOptions = options
        } catch is CancellationError {
        } catch {
            Logger.pull.error("Could not look up how \(ref) can merge: \(error)")
            app.handleAuthFailure(error)
            mergeOptionsError = error.localizedDescription
        }
    }

    enum MergeActivity: Equatable {
        case merging
        case enablingAutoMerge
        case disablingAutoMerge
        case readying

        var label: String {
            switch self {
            case .merging: "Merging"
            case .enablingAutoMerge: "Enabling"
            case .disablingAutoMerge: "Disabling"
            case .readying: "Marking Ready"
            }
        }
    }

    private(set) var mergeActivity: MergeActivity?

    private var isStackedPull: Bool {
        detail?.stack != nil || mergeOptions?.isStacked == true
    }

    func startMerge(_ method: MergeMethod, bypass: Bool = false) {
        guard mergeActivity == nil, detail?.headOid != nil else { return }
        mergeActivity = .merging
        Task {
            defer { mergeActivity = nil }
            _ = await merge(method, bypass: bypass)
        }
    }

    func startEnableAutoMerge(_ method: MergeMethod) {
        guard mergeActivity == nil, detail?.headOid != nil else { return }
        mergeActivity = .enablingAutoMerge
        Task {
            defer { mergeActivity = nil }
            _ = await enableAutoMerge(method)
        }
    }

    func startDisableAutoMerge() {
        guard mergeActivity == nil else { return }
        mergeActivity = .disablingAutoMerge
        Task {
            defer { mergeActivity = nil }
            _ = await disableAutoMerge()
        }
    }

    func merge(_ method: MergeMethod, bypass: Bool = false) async -> Bool {
        guard let headOid = detail?.headOid else { return false }
        let useQueue = mergeOptions?.usesMergeQueue == true && !bypass
        let merged = await send(
            .merge(
                method, headOid: headOid, bypass: bypass, isStacked: isStackedPull,
                useMergeQueue: useQueue),
            id: "merge")
        if merged { mergeOptions = nil }
        return merged
    }

    func enableAutoMerge(_ method: MergeMethod) async -> Bool {
        guard let headOid = detail?.headOid else { return false }
        return await send(
            .enableAutoMerge(method, headOid: headOid, isStacked: isStackedPull),
            id: "merge")
    }

    func disableAutoMerge() async -> Bool {
        await send(.disableAutoMerge(isStacked: isStackedPull), id: "merge")
    }

    // MARK: Closing and drafts

    func setClosed(_ closed: Bool) {
        send(.closed(closed), current: detail?.summary.state == .closed) { [weak self] on in
            self?.detail?.summary.state = on ? .closed : .open
        }
    }

    func setDraft(_ draft: Bool) {
        send(.draft(draft), current: detail?.summary.isDraft == true) { [weak self] on in
            self?.detail?.summary.isDraft = on
        }
    }

    var editingTitle = false

    func beginTitleEdit() {
        guard !isSession, detail?.summary.viewerCanUpdate == true else { return }
        if tab != .overview { showTab(.overview) }
        editingTitle = true
    }

    @discardableResult
    func rename(_ title: String) async -> Bool {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isSession, let previous = detail?.summary.title,
            detail?.summary.viewerCanUpdate == true
        else { return false }
        if trimmed == previous { return true }
        detail?.summary.title = trimmed
        app.applyTitle(trimmed, to: ref)
        let ok = await send(.rename(title: trimmed), id: "rename")
        if !ok {
            detail?.summary.title = previous
            app.applyTitle(previous, to: ref)
        }
        return ok
    }

    var viewedCount: Int {
        showsUncommitted ? files.filter { localStagedPaths.contains($0.path) }.count : viewedPaths.count
    }
}
