import AppKit
import Observation
import ReviewCore

enum PullSelection: Hashable {
    case overview
    case file(String)
}

enum FileDiffState {
    case loading
    case ready(FileDiff, id: Int)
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
}

private struct LayoutKey: Equatable {
    var path: String
    var diffID: Int
    var mode: ViewMode
    var collapse: Bool
    var folds: Set<Int>
    var threads: [ReviewThread]
    var composer: ComposerPlacement?
}

/// One open pull request: its data, which file is showing, and review actions.
@MainActor
@Observable
final class PullModel {
    let ref: PullRef
    private let client: GitHubClient
    private unowned let app: AppModel

    private(set) var detail: PullDetail?
    private(set) var loadError: String?
    private(set) var isLoading = false

    private(set) var tree: [TreeNode] = []
    /// Files in the order the tree shows them, which is the order navigation follows.
    private(set) var orderedFiles: [ChangedFile] = []
    var collapsedDirectories: Set<String> = []
    var fileFilter = ""
    var focusFileFilter = 0

    private(set) var selection: PullSelection = .overview
    /// Files the viewer has marked as viewed. Kept apart from `detail` so it can change ahead of GitHub.
    private(set) var viewedPaths: Set<String> = []
    private(set) var diffStates: [String: FileDiffState] = [:]
    private(set) var highlights: [String: DiffHighlight] = [:]

    private(set) var expandedFolds: [String: Set<Int>] = [:]
    private(set) var composer: ComposerPlacement?
    private(set) var lineSelection: LineSelection?
    private(set) var scrollRequest: ScrollRequest?
    /// Text typed but not sent, by where it was being typed.
    var drafts: [String: String] = [:]
    /// Conversations the user has opened or closed, overriding the default.
    var threadExpanded: [String: Bool] = [:]
    var replyingTo: Set<String> = []
    /// Actions in flight, by an id naming what is being acted on.
    private(set) var busy: Set<String> = []

    @ObservationIgnored var initialPosition: InitialPosition = .automatic
    @ObservationIgnored var scrollMemory: [String: CGFloat] = [:]
    @ObservationIgnored weak var diffNavigator: DiffNavigating?
    @ObservationIgnored private var patches: [String: String?] = [:]
    @ObservationIgnored private var nextID = 0
    @ObservationIgnored private var layoutCache: (key: LayoutKey, layout: DiffLayout, version: Int)?
    @ObservationIgnored private var highlightKeys: [String: String] = [:]

    init(ref: PullRef, client: GitHubClient, app: AppModel) {
        self.ref = ref
        self.client = client
        self.app = app
    }

    private func makeID() -> Int {
        nextID += 1
        return nextID
    }

    // MARK: Loading

    func reload() {
        guard !isLoading else { return }
        isLoading = true
        Task {
            await load()
            isLoading = false
        }
    }

    private func load() async {
        do {
            apply(try await client.pull(ref))
            loadError = nil
        } catch {
            app.handleAuthFailure(error)
            if detail == nil {
                loadError = error.localizedDescription
            } else {
                app.showToast(error.localizedDescription)
            }
        }
    }

    private func apply(_ new: PullDetail) {
        let headChanged = detail?.headOid != new.headOid
        // A diff is only valid for the patch it was built from.
        for file in new.files where headChanged || patches[file.path] != .some(file.patch) {
            diffStates[file.path] = nil
            highlights[file.path] = nil
            highlightKeys[file.path] = nil
        }
        patches = Dictionary(new.files.map { ($0.path, $0.patch) }, uniquingKeysWith: { $1 })
        detail = new
        tree = buildTree(new.files)
        orderedFiles = filesInTreeOrder(tree)
        // A viewed toggle still on its way to GitHub is newer than what GitHub just reported.
        var viewed = Set(new.files.filter(\.viewed).map(\.path))
        for path in new.files.map(\.path) where busy.contains("viewed:\(path)") {
            if viewedPaths.contains(path) { viewed.insert(path) } else { viewed.remove(path) }
        }
        viewedPaths = viewed

        if case .file(let path) = selection {
            if let file = file(at: path) {
                loadDiff(file)
            } else {
                selection = .overview
            }
        }
    }

    func file(at path: String) -> ChangedFile? {
        detail?.files.first { $0.path == path }
    }

    var selectedFile: ChangedFile? {
        if case .file(let path) = selection { file(at: path) } else { nil }
    }

    func threads(for path: String) -> [ReviewThread] {
        detail?.threads.filter { $0.path == path } ?? []
    }

    // MARK: Selection

    func select(_ new: PullSelection, position: InitialPosition = .automatic) {
        if new == selection {
            // Already showing this file: just move within it.
            if position != .automatic { diffNavigator?.show(position) }
            return
        }
        selection = new
        composer = nil
        lineSelection = nil
        scrollRequest = nil
        initialPosition = position
        if case .file(let path) = new, let file = file(at: path) {
            loadDiff(file)
            // The neighbor is the likeliest next stop; have it ready.
            if let index = orderedFiles.firstIndex(where: { $0.path == path }), index + 1 < orderedFiles.count {
                loadDiff(orderedFiles[index + 1])
            }
        }
    }

    /// Moves to the next or previous file. Returns false at either end.
    @discardableResult
    func selectAdjacentFile(_ direction: Int, position: InitialPosition = .automatic) -> Bool {
        guard !orderedFiles.isEmpty else { return false }
        let index: Int
        switch selection {
        case .overview:
            guard direction > 0 else { return false }
            index = 0
        case .file(let path):
            guard let current = orderedFiles.firstIndex(where: { $0.path == path }) else { return false }
            index = current + direction
        }
        if index < 0 {
            select(.overview)
            return true
        }
        guard index < orderedFiles.count else { return false }
        select(.file(orderedFiles[index].path), position: position)
        return true
    }

    /// Moves to the next or previous change, continuing into the neighboring file.
    func goToChange(_ direction: Int) {
        if case .file = selection, diffNavigator?.goToChange(direction) == true { return }
        // Skip files with nothing to stop at, such as pure renames.
        var index: Int
        switch selection {
        case .overview: index = direction > 0 ? 0 : -1
        case .file(let path):
            index = (orderedFiles.firstIndex { $0.path == path } ?? -1) + direction
        }
        while orderedFiles.indices.contains(index), orderedFiles[index].additions + orderedFiles[index].deletions == 0 {
            index += direction
        }
        guard orderedFiles.indices.contains(index) else {
            NSSound.beep()
            return
        }
        select(.file(orderedFiles[index].path), position: direction > 0 ? .firstChange : .lastChange)
    }

    // MARK: Diffs

    func diffState(for path: String) -> FileDiffState {
        diffStates[path] ?? .loading
    }

    private func loadDiff(_ file: ChangedFile) {
        guard let detail, diffStates[file.path] == nil else { return }
        diffStates[file.path] = .loading
        let ref = ref
        let client = client
        let head = detail.headOid
        let base = detail.baseOid
        Task {
            let state = await Self.buildDiff(file, ref: ref, client: client, head: head, base: base, id: makeID())
            // A reload may have replaced the file while this was running.
            guard self.detail?.headOid == head, patches[file.path] == .some(file.patch) else { return }
            diffStates[file.path] = state
        }
    }

    func retryDiff(_ file: ChangedFile) {
        diffStates[file.path] = nil
        loadDiff(file)
    }

    /// Loads what is needed to show a changed file and builds its diff.
    ///
    /// The head file plus GitHub's patch is enough in the common case. The base
    /// file is fetched only when that fails: GitHub sent no patch, or the file
    /// was deleted without one.
    private nonisolated static func buildDiff(
        _ file: ChangedFile, ref: PullRef, client: GitHubClient, head: String, base: String, id: Int
    ) async -> FileDiffState {
        var headContent: FileContent?
        var failure: Error?
        if file.status != "removed" {
            do {
                headContent = try await client.fileContent(ref, path: file.path, sha: head)
            } catch {
                failure = error
            }
        }
        let headText = headContent?.text
        var diff = buildFileDiff(status: file.status, patch: file.patch, headText: headText, baseText: nil)

        var baseContent: FileContent?
        let headUnreadable = headContent?.reason == .binary || headContent?.reason == .tooLarge
        let incomplete = diff == nil || diff?.source == .hunks || diff?.source == .content
        // A rename or mode change with no line changes has no diff to recover.
        let hasLineChanges = file.additions + file.deletions > 0
        if incomplete, hasLineChanges, !headUnreadable, file.status != "added" {
            do {
                let mergeBase = try await client.mergeBase(ref, base: base, head: head)
                baseContent = try await client.fileContent(ref, path: file.previousPath ?? file.path, sha: mergeBase)
                if let baseText = baseContent?.text {
                    diff =
                        buildFileDiff(status: file.status, patch: file.patch, headText: headText, baseText: baseText)
                        ?? diff
                }
            } catch {
                failure = failure ?? error
            }
        }

        if let diff, !diff.rows.isEmpty { return .ready(diff, id: id) }
        switch headContent?.reason ?? baseContent?.reason {
        case .binary: return .unavailable("Binary file")
        case .tooLarge: return .unavailable("This file is too large to show")
        case .missing: return .unavailable("This file's content is not available")
        case nil: break
        }
        if let failure { return .failed(failure.localizedDescription) }
        return .ready(diff ?? .empty, id: id)
    }

    /// The rows to display for a file, rebuilt only when something they depend on changes.
    func layout(for path: String, diff: FileDiff, diffID: Int) -> (layout: DiffLayout, version: Int) {
        let key = LayoutKey(
            path: path, diffID: diffID, mode: app.viewMode, collapse: app.collapseUnchanged,
            folds: expandedFolds[path] ?? [], threads: threads(for: path), composer: composer)
        if let cached = layoutCache, cached.key == key { return (cached.layout, cached.version) }
        let layout = buildLayout(
            diff: diff, mode: key.mode, collapseUnchanged: key.collapse, expandedFolds: key.folds,
            threads: key.threads, composer: key.composer)
        let version = makeID()
        layoutCache = (key, layout, version)
        return (layout, version)
    }

    func expandFold(_ id: Int) {
        guard case .file(let path) = selection else { return }
        expandedFolds[path, default: []].insert(id)
    }

    func ensureHighlight(path: String, diff: FileDiff, diffID: Int, dark: Bool) {
        let key = "\(diffID):\(dark)"
        guard highlightKeys[path] != key else { return }
        highlightKeys[path] = key
        Task {
            let result = await SyntaxHighlighter.shared.highlight(diff, path: path, dark: dark)
            guard highlightKeys[path] == key else { return }
            highlights[path] = result
        }
    }

    func requestScroll(_ target: ScrollTarget) {
        scrollRequest = ScrollRequest(id: makeID(), target: target)
    }

    // MARK: Line selection and comments

    /// Whether a row takes part in a selection on the given side.
    private func onSide(_ row: DiffRow, _ side: DiffSide) -> Bool {
        side == .left ? row.kind != .add : row.kind != .del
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

    /// GitHub accepts a multi-line comment only when every line of the range is
    /// part of the diff. Returns the range if it qualifies, otherwise just its end.
    private func validRange(_ rows: [DiffRow], _ side: DiffSide, _ a: Int, _ b: Int) -> LineSelection {
        let start = min(a, b)
        let end = max(a, b)
        let single = LineSelection(side: side, start: b, end: b)
        for i in start...end where onSide(rows[i], side) && !rows[i].commentable { return single }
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
        guard case .file = selection, case .ready = selectedFile.map({ diffState(for: $0.path) }) else { return }
        if let current = lineSelection {
            composer = .line(ComposerAnchor(rowIndex: current.end, startRowIndex: current.start, side: current.side))
        } else {
            commentOnFile()
        }
    }

    func commentOnFile() {
        guard case .file = selection else { return }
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
        return false
    }

    var newCommentDraftKey: String {
        if case .file(let path) = selection { "new:\(path)" } else { "new" }
    }

    func isBusy(_ id: String) -> Bool {
        busy.contains(id)
    }

    /// Runs an action whose result is only knowable from GitHub, then reloads.
    private func perform(_ id: String, _ action: @escaping () async throws -> Void) async -> Bool {
        guard !busy.contains(id) else { return false }
        busy.insert(id)
        defer { busy.remove(id) }
        do {
            try await action()
        } catch {
            app.handleAuthFailure(error)
            app.showToast(error.localizedDescription)
            return false
        }
        await load()
        return true
    }

    func submitNewComment(publish: Bool) async {
        guard case .file(let path) = selection, let composer, case .ready(let diff, _) = diffState(for: path) else {
            return
        }
        let key = newCommentDraftKey
        let body = (drafts[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return }

        let target: CommentTarget
        switch composer {
        case .file:
            target = .file
        case .line(let anchor):
            let line = { (index: Int) in anchor.side == .left ? diff.rows[index].oldLine : diff.rows[index].newLine }
            guard let end = line(anchor.rowIndex) else { return }
            if let start = line(anchor.startRowIndex), start != end {
                target = .lines(start: start, startSide: anchor.side, line: end, side: anchor.side)
            } else {
                target = .line(end, side: anchor.side)
            }
        }
        let client = client
        let ref = ref
        let sent = await perform("composer") {
            try await client.addThread(ref, path: path, target: target, body: body, publish: publish)
        }
        if sent {
            drafts[key] = nil
            closeComposer()
        }
    }

    func reply(to thread: ReviewThread, publish: Bool) async {
        let key = "reply:\(thread.id)"
        let body = (drafts[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return }
        let client = client
        let ref = ref
        let sent = await perform(key) {
            try await client.reply(ref, threadID: thread.id, body: body, publish: publish)
        }
        if sent {
            drafts[key] = nil
            replyingTo.remove(thread.id)
        }
    }

    func delete(_ comment: ReviewComment) async {
        let client = client
        _ = await perform("delete:\(comment.id)") { try await client.deleteComment(id: comment.id) }
    }

    /// Applies a change locally first and reverses it if GitHub refuses. The
    /// reversal is its own change rather than a restored snapshot, so it cannot
    /// undo anything else that happened in the meantime.
    private func optimistic(_ id: String, change: @escaping (Bool) -> Void, action: @escaping () async throws -> Void) {
        guard !busy.contains(id) else { return }
        busy.insert(id)
        change(true)
        Task {
            defer { busy.remove(id) }
            do {
                try await action()
            } catch {
                change(false)
                app.handleAuthFailure(error)
                app.showToast(error.localizedDescription)
            }
        }
    }

    func setResolved(_ thread: ReviewThread, _ resolved: Bool) {
        let client = client
        // A conversation that was just resolved gets out of the way; reopening shows it.
        threadExpanded[thread.id] = !resolved
        optimistic("resolve:\(thread.id)") { [weak self] applying in
            let value = applying ? resolved : !resolved
            guard let self, let index = self.detail?.threads.firstIndex(where: { $0.id == thread.id }) else { return }
            self.detail?.threads[index].isResolved = value
            self.detail?.threads[index].viewerCanResolve = !value
            self.detail?.threads[index].viewerCanUnresolve = value
        } action: {
            try await client.setResolved(threadID: thread.id, resolved)
        }
    }

    func isViewed(_ path: String) -> Bool {
        viewedPaths.contains(path)
    }

    func setViewed(_ path: String, _ viewed: Bool) {
        let client = client
        let ref = ref
        optimistic("viewed:\(path)") { [weak self] applying in
            if applying == viewed {
                self?.viewedPaths.insert(path)
            } else {
                self?.viewedPaths.remove(path)
            }
        } action: {
            try await client.setViewed(ref, path: path, viewed)
        }
    }

    /// Marks the current file viewed and moves on to the next one still to review.
    func toggleViewed() {
        guard let file = selectedFile else { return }
        let wasViewed = isViewed(file.path)
        setViewed(file.path, !wasViewed)
        guard !wasViewed, let index = orderedFiles.firstIndex(where: { $0.path == file.path }) else { return }
        let later = orderedFiles[(index + 1)...].first { !isViewed($0.path) }
        if let next = later ?? orderedFiles[..<index].first(where: { !isViewed($0.path) }) {
            select(.file(next.path))
        }
    }

    func submitReview(_ event: ReviewEvent, body: String) async -> Bool {
        let client = client
        let ref = ref
        let sent = await perform("review") { try await client.submitReview(ref, event: event, body: body) }
        if sent { app.refreshInbox() }
        return sent
    }

    func discardReview() async -> Bool {
        let client = client
        let ref = ref
        return await perform("review") { try await client.discardReview(ref) }
    }

    var viewedCount: Int {
        viewedPaths.count
    }
}
