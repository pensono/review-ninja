import Darwin
import Foundation

/// Which of a session's changes are shown.
public enum SessionShown: Hashable, Sendable {
    /// Everything on the session's branch, staged or not.
    case all
    /// Everything not committed yet, staged or not. Staging a file marks it reviewed.
    case uncommitted
    /// A run of its commits, `from` and `to` included, which may end with what is staged and what is not.
    case commits(from: String, to: String)
    /// A run of a Cursor session's turns, `from` and `to` included (turn bubble IDs).
    case turns(from: String, to: String)
    /// Follow the newest turn with file changes as the session refreshes.
    case lastAgentTurn

    public func turnRange(in turns: [CursorTurn]) -> TurnRange? {
        switch self {
        case .lastAgentTurn:
            guard let last = turns.indices.last else { return nil }
            return TurnRange(from: last, to: last)
        case .turns(let from, let to):
            guard let start = turns.firstIndex(where: { $0.id == from }),
                let end = turns.firstIndex(where: { $0.id == to })
            else { return nil }
            return TurnRange(from: start, to: end)
        case .all, .uncommitted, .commits: return nil
        }
    }
}

extension PullCommit {
    /// Stand-ins, in a session's list of commits, for what is staged and what is not, which come after its commits.
    public static let staged = "index"
    public static let unstaged = "worktree"

    /// Whether this stands in for what is staged or not, rather than being a commit.
    public var isLocalChange: Bool { oid == Self.staged || oid == Self.unstaged }
}

/// What kind of local (unpushed) change a file has in the checkout.
public enum LocalChangeKind: String, Hashable, Sendable, Codable {
    /// Modified in the working tree or index (staged, unstaged, or untracked).
    case uncommitted
    /// Modified in local commits not yet pushed to upstream or the pull request.
    case unpushed
}

/// A file a session changed. Its `viewed` says whether nothing of it is left to stage.
public struct SessionFile: Hashable, Sendable {
    public var file: ChangedFile
    /// Whether the index has changes to it, which unstaging would take back.
    public var staged: Bool
    /// Differs whenever the file's changes do, for knowing when its diff must be built again.
    public var version: String
    /// Non-nil when the file has uncommitted edits or belongs to local commits not yet pushed.
    public var local: LocalChangeKind?

    public init(file: ChangedFile, staged: Bool, version: String, local: LocalChangeKind? = nil) {
        self.file = file
        self.staged = staged
        self.version = version
        self.local = local
    }
}

public struct SessionChanges: Equatable, Sendable {
    /// The root of the checkout.
    public var folder: String
    /// Nil when no branch is checked out.
    public var branch: String?
    /// The branch the session's work is compared with, such as "main".
    public var baseName: String?
    /// Where the branch left `baseName`, which its changes start from.
    public var baseOid: String
    /// The commits on the branch since it left `baseName`, oldest first, then stand-ins for staged and unstaged.
    public var commits: [PullCommit]
    /// The length `commits` would have with every commit of the branch, more when it holds only the latest.
    public var commitCount: Int
    /// Index into `commits` where commits made locally but not yet pushed to upstream begin, or nil when none.
    public var unpushedFrom: Int?
    /// Files with any uncommitted change (staged, unstaged, or untracked).
    public var uncommittedCount: Int
    /// Files with staged changes in the index.
    public var stagedCount: Int
    /// Files with unstaged or untracked changes in the working tree.
    public var unstagedCount: Int
    /// What the files' changes are between.
    public var base: FileSide
    public var head: FileSide
    public var files: [SessionFile]
    /// True when there were more files than are listed.
    public var truncated: Bool
    /// Recent Cursor turns that changed files in this checkout, oldest first.
    public var turns: [CursorTurn] = []
    /// Index into `turns` where turns for not-yet-pushed work begin (equals `turns.count` when all turns are pushed).
    public var unpushedTurnsFrom: Int = 0
}

/// Where a file's text is read from.
public enum FileSide: Hashable, Sendable {
    case worktree
    case index
    case commit(String)
    case checkpoint(sessionID: String, id: String)

    /// What git calls it in a `git diff`, or the stand-in for it among a session's commits.
    public var name: String {
        switch self {
        case .worktree: PullCommit.unstaged
        case .index: PullCommit.staged
        case .commit(let oid): oid
        case .checkpoint(let sessionID, let id): "checkpoint:\(sessionID):\(id)"
        }
    }
}

public struct GitError: LocalizedError, Sendable {
    public var message: String
    public var errorDescription: String? { message }
}

/// A checkout an agent works in, read and staged with git.
public enum Checkout {
    /// The tree git hashes an empty directory to, to compare with in a repository with no commits.
    static let emptyTree = "4b825dc642cb6eb9a060e54bf8d69288fbee4904"
    static let maxTextBytes = 2 * 1024 * 1024
    /// More than a review can take in; the rest is left out.
    static let maxFiles = 3000

    static let gitPath: String = {
        let candidates = ["/opt/homebrew/bin/git", "/usr/local/bin/git", "/usr/bin/git"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) } ?? "/usr/bin/git"
    }()

    /// Drains a child process's stdout and stderr pipes concurrently on the current thread via `poll(2)`,
    /// avoiding both pipe-buffer deadlocks and GCD/Swift cooperative thread-pool starvation.
    static func drainPipes(_ stdoutPipe: Pipe, _ stderrPipe: Pipe) -> (output: Data, error: Data) {
        withExtendedLifetime((stdoutPipe, stderrPipe)) {
            let outFD = stdoutPipe.fileHandleForReading.fileDescriptor
            let errFD = stderrPipe.fileHandleForReading.fileDescriptor
            var outData = Data()
            var errData = Data()
            var outOpen = true
            var errOpen = true
            var buffer = [UInt8](repeating: 0, count: 65536)

            while outOpen || errOpen {
                var fds: [pollfd] = []
                if outOpen { fds.append(pollfd(fd: outFD, events: Int16(POLLIN), revents: 0)) }
                if errOpen { fds.append(pollfd(fd: errFD, events: Int16(POLLIN), revents: 0)) }

                let ready = fds.withUnsafeMutableBufferPointer { ptr in
                    Darwin.poll(ptr.baseAddress, nfds_t(ptr.count), -1)
                }
                if ready < 0 {
                    if errno == EINTR { continue }
                    break
                }

                for entry in fds {
                    guard entry.revents != 0 else { continue }
                    if (entry.revents & Int16(POLLIN | POLLHUP)) != 0 {
                        let n = Darwin.read(entry.fd, &buffer, buffer.count)
                        if n > 0 {
                            if entry.fd == outFD {
                                outData.append(contentsOf: buffer[0..<n])
                            } else {
                                errData.append(contentsOf: buffer[0..<n])
                            }
                        } else if n == 0 || (n < 0 && errno != EINTR && errno != EAGAIN) {
                            if entry.fd == outFD { outOpen = false } else { errOpen = false }
                        }
                    } else if (entry.revents & Int16(POLLERR | POLLNVAL)) != 0 {
                        if entry.fd == outFD { outOpen = false } else { errOpen = false }
                    }
                }
            }
            return (outData, errData)
        }
    }

    static func run(_ directory: String, _ arguments: [String]) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: gitPath)
        process.arguments = ["-c", "core.quotepath=off"] + arguments
        process.currentDirectoryURL = URL(fileURLWithPath: directory)
        var environment = ProcessInfo.processInfo.environment
        // Reading the status would otherwise refresh the index, taking its lock from under an agent at work.
        environment["GIT_OPTIONAL_LOCKS"] = "0"
        environment["GIT_TERMINAL_PROMPT"] = "0"
        process.environment = environment
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let (data, errorData) = drainPipes(output, errors)
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let message = String(decoding: errorData, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw GitError(message: message.isEmpty ? "git \(arguments.first ?? "") failed" : message)
        }
        return data
    }

    private static func text(_ directory: String, _ arguments: [String]) throws -> String {
        String(decoding: try run(directory, arguments), as: UTF8.self)
    }

    private static func maybe(_ directory: String, _ arguments: [String]) -> String? {
        let output = (try? text(directory, arguments))?.trimmingCharacters(in: .whitespacesAndNewlines)
        return output?.isEmpty == false ? output : nil
    }

    private static let rootCacheLock = NSLock()
    private static nonisolated(unsafe) var rootCache: [String: String] = [:]

    /// The root of the checkout a folder is in, cached across reads so reading files avoids spawning git.
    static func root(of folder: String, refresh: Bool = false) throws -> String {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder, isDirectory: &isDirectory), isDirectory.boolValue else {
            rootCacheLock.withLock { _ = rootCache.removeValue(forKey: folder) }
            throw GitError(message: "This session's folder no longer exists.")
        }
        if !refresh, let cached = rootCacheLock.withLock({ rootCache[folder] }) {
            let gitEntry = (cached as NSString).appendingPathComponent(".git")
            if FileManager.default.fileExists(atPath: gitEntry) { return cached }
        }
        let resolved = try text(folder, ["rev-parse", "--show-toplevel"]).trimmingCharacters(in: .whitespacesAndNewlines)
        rootCacheLock.withLock {
            if rootCache.count > 128 { rootCache.removeAll() }
            rootCache[folder] = resolved
            rootCache[resolved] = resolved
        }
        return resolved
    }

    /// The branch the work is compared with, and where the work left it.
    private static func branchBase(_ root: String) -> (name: String?, oid: String) {
        guard let head = maybe(root, ["rev-parse", "--verify", "--quiet", "HEAD^{commit}"]) else {
            return (nil, emptyTree)
        }
        let remoteHead = maybe(root, ["symbolic-ref", "--quiet", "--short", "refs/remotes/origin/HEAD"])
        for candidate in [remoteHead, "origin/main", "origin/master", "main", "master"].compactMap({ $0 }) {
            guard maybe(root, ["rev-parse", "--verify", "--quiet", "\(candidate)^{commit}"]) != nil,
                let oid = maybe(root, ["merge-base", "HEAD", candidate])
            else { continue }
            let name = candidate.hasPrefix("origin/") ? String(candidate.dropFirst("origin/".count)) : candidate
            return (name, oid)
        }
        return (nil, head)
    }

    private static func version(_ parts: AnyHashable...) -> String {
        var hasher = Hasher()
        for part in parts { hasher.combine(part) }
        return String(hasher.finalize(), radix: 36)
    }

    private static func stamp(_ path: String) -> String {
        guard let info = try? FileManager.default.attributesOfItem(atPath: path) else { return "gone" }
        let size = (info[.size] as? Int) ?? 0
        let modified = (info[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return "\(size):\(modified)"
    }

    private static func untracked(_ root: String, _ entry: StatusEntry) -> SessionFile? {
        let full = (root as NSString).appendingPathComponent(entry.path)
        guard let info = try? FileManager.default.attributesOfItem(atPath: full),
            info[.type] as? FileAttributeType == .typeRegular
        else { return nil }
        let size = (info[.size] as? Int) ?? 0
        var additions = 0
        if size <= maxTextBytes, let data = FileManager.default.contents(atPath: full), !isBinary(data) {
            additions = countLines(data)
        }
        return SessionFile(
            file: ChangedFile(path: entry.path, status: "added", additions: additions, viewed: isFullyStaged(entry)),
            staged: false, version: stamp(full), local: .uncommitted)
    }

    /// As many of a branch's commits as are listed to choose from: the latest.
    static let maxCommits = 100

    /// The branch's commits since `base`, following each merge's first parent so they form one line.
    private static func branchCommits(_ root: String, base: String, head: String?) throws -> ([PullCommit], Int) {
        guard let head, head != base else { return ([], 0) }
        let run = base == emptyTree ? head : "\(base)..\(head)"
        let log = try text(root, ["log", "--first-parent", "-n\(maxCommits)", logFormat, run, "--"])
        let count = try text(root, ["rev-list", "--first-parent", "--count", run, "--"])
        return (parseLog(log), Int(count.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0)
    }

    private static func resolveUpstream(_ root: String, branch: String?, pushedHead: String?) -> String? {
        pushedHead.flatMap { maybe(root, ["rev-parse", "--verify", "--quiet", "\($0)^{commit}"]) }
            ?? maybe(root, ["rev-parse", "--verify", "--quiet", "@{upstream}^{commit}"])
            ?? branch.flatMap { maybe(root, ["rev-parse", "--verify", "--quiet", "refs/remotes/origin/\($0)^{commit}"]) }
    }

    /// Where local commits not yet pushed begin in `commits`, and the pushed commit they diverge from.
    private static func unpushedInfo(
        _ root: String, base: String, head: String?, commits: [PullCommit], upstream: String?
    ) -> (index: Int, pushedBase: String)? {
        guard !commits.isEmpty, let head else { return nil }
        guard let upstream else { return (0, base) }
        if upstream == head { return nil }
        guard let shared = maybe(root, ["merge-base", head, upstream]) else { return (0, base) }
        if shared == head { return nil }
        if let index = commits.firstIndex(where: { $0.oid == shared }) {
            let next = index + 1
            return next < commits.count ? (next, shared) : nil
        }
        if shared == base { return (0, base) }
        let oldestIsPushed = (try? run(root, ["merge-base", "--is-ancestor", commits[0].oid, upstream])) != nil
        return oldestIsPushed ? nil : (0, base)
    }

    /// Index into `turns` where turns for work not yet pushed begin.
    /// Returns `0` when the branch has never been pushed, or `turns.count` when everything matches `upstream`.
    static func unpushedTurnsStart(
        _ root: String,
        turns: [CursorTurn],
        upstream: String?,
        hasUnpushedCommits: Bool,
        uncommittedCount: Int
    ) -> Int {
        guard !turns.isEmpty else { return 0 }
        guard let upstream else { return 0 }
        if !hasUnpushedCommits && uncommittedCount == 0 { return turns.count }
        guard let rawEpoch = maybe(root, ["show", "-s", "--format=%ct", upstream]),
            let pushedEpoch = Int(rawEpoch)
        else { return 0 }
        return turns.firstIndex { Int($0.date.timeIntervalSince1970) > pushedEpoch } ?? turns.count
    }

    /// Paths touched by unpushed commits included in `compared.head`.
    private static func unpushedPaths(
        _ root: String,
        head: String?,
        commits: [PullCommit],
        unpushed: (index: Int, pushedBase: String)?,
        comparedHead: FileSide
    ) -> Set<String> {
        guard let unpushed, let head else { return [] }
        let end: String
        switch comparedHead {
        case .worktree, .index, .checkpoint:
            end = head
        case .commit(let oid):
            guard commits[unpushed.index...].contains(where: { $0.oid == oid }) else { return [] }
            end = oid
        }
        guard unpushed.pushedBase != end,
            let output = try? text(root, ["diff", "--name-only", "-z", "--find-renames", unpushed.pushedBase, end])
        else { return [] }
        return Set(output.split(separator: "\0").map(String.init).filter { !$0.isEmpty })
    }

    private static func localCommits(_ commits: [PullCommit], head: String?) -> [PullCommit] {
        func local(_ oid: String, _ headline: String, parent: String) -> PullCommit {
            PullCommit(oid: oid, shortOid: oid, headline: headline, date: .distantPast, parentOid: parent)
        }
        return commits + [
            local(PullCommit.staged, "Staged changes", parent: head ?? emptyTree),
            local(PullCommit.unstaged, "Unstaged changes", parent: PullCommit.staged),
        ]
    }

    /// Where a run starts or ends: 0 for a commit, 1 for what is staged, 2 for what is not.
    private static func rank(_ point: String) -> Int {
        point == PullCommit.unstaged ? 2 : point == PullCommit.staged ? 1 : 0
    }

    /// What the changes are between, and the `git diff` arguments that compare them.
    private static func sides(_ root: String, _ shown: SessionShown, branchStart: String, head: String?) throws
        -> (base: FileSide, head: FileSide, arguments: [String])
    {
        let from: FileSide
        let to: FileSide
        switch shown {
        case .all: (from, to) = (.commit(branchStart), .worktree)
        case .uncommitted: (from, to) = (.commit(head ?? emptyTree), .worktree)
        case .commits(let start, let end):
            for point in [start, end] where rank(point) == 0 && point.wholeMatch(of: /[0-9a-f]{7,64}/) == nil {
                throw GitError(message: "\"\(point)\" names no commit.")
            }
            guard rank(start) <= rank(end) else { throw GitError(message: "The run of commits ends before it starts.") }
            switch start {
            case PullCommit.unstaged: from = .index
            case PullCommit.staged: from = .commit(head ?? emptyTree)
            default: from = .commit(maybe(root, ["rev-parse", "--verify", "--quiet", "\(start)^"]) ?? emptyTree)
            }
            switch end {
            case PullCommit.unstaged: to = .worktree
            case PullCommit.staged: to = .index
            default: to = .commit(end)
            }
        case .turns, .lastAgentTurn:
            throw GitError(message: "Turn diffs use Grok Build checkpoints rather than git.")
        }
        let arguments: [String]
        switch (from, to) {
        case (.index, _): arguments = []
        case (_, .index): arguments = ["--cached", from.name]
        case (_, .worktree): arguments = [from.name]
        default: arguments = [from.name, to.name]
        }
        return (from, to, arguments)
    }

    /// A session's changes: everything since its branch left the base branch, staged or not; everything not
    /// committed yet; a run of its commits; or a run of its Cursor turns. New files git does
    /// not track yet count wherever the working tree does.
    public static func changes(
        in folder: String,
        shown: SessionShown,
        pushedHead: String? = nil,
        sessionID: String? = nil,
        cursorDirectory: URL = CursorStore.userDirectory
    ) async throws -> SessionChanges {
        try await Task.detached(priority: .userInitiated) {
            try changesNow(
                in: folder,
                shown: shown,
                pushedHead: pushedHead,
                sessionID: sessionID,
                cursorDirectory: cursorDirectory
            )
        }.value
    }

    static func changesNow(
        in folder: String,
        shown: SessionShown,
        pushedHead: String? = nil,
        sessionID: String? = nil,
        cursorDirectory: URL = CursorStore.userDirectory
    ) throws -> SessionChanges {
        let root = try root(of: folder, refresh: true)
        let branch = maybe(root, ["symbolic-ref", "--quiet", "--short", "HEAD"])
        let base = branchBase(root)
        let head = maybe(root, ["rev-parse", "--verify", "--quiet", "HEAD^{commit}"])
        let status = parseStatus(try text(root, ["status", "--porcelain=v1", "-z", "--untracked-files=all"]))
        let byPath = Dictionary(status.map { ($0.path, $0) }, uniquingKeysWith: { $1 })
        let (commits, commitCount) = try branchCommits(root, base: base.oid, head: head)
        let upstream = resolveUpstream(root, branch: branch, pushedHead: pushedHead)
        let unpushed = unpushedInfo(
            root, base: base.oid, head: head, commits: commits, upstream: upstream)
        let stagedCount = status.filter(\.isStaged).count
        let unstagedCount = status.filter(\.isUnstaged).count
        let uncommittedCount = status.filter { $0.isStaged || $0.isUnstaged }.count
        let turns =
            sessionID.map { CursorCheckpoints.loadTurns(sessionID: $0, root: root, in: cursorDirectory) } ?? []
        let unpushedTurnsFrom = unpushedTurnsStart(
            root, turns: turns, upstream: upstream,
            hasUnpushedCommits: unpushed != nil, uncommittedCount: uncommittedCount)

        switch shown {
        case .turns, .lastAgentTurn:
            guard let sessionID else {
                throw GitError(message: "Turn diffs are only available for a local Grok Build session.")
            }
            let range = shown.turnRange(in: turns)
            if range == nil, shown != .lastAgentTurn {
                throw GitError(message: "Those turns are no longer available in this Grok Build session.")
            }
            let startCP = range.map { turns[$0.from].startCheckpointID }
            let endCP = range.flatMap { turns[$0.to].endCheckpointID }
            let diffResult = startCP.map {
                CursorCheckpoints.diffFiles(
                    sessionID: sessionID, root: root, startCheckpointID: $0, endCheckpointID: endCP,
                    statusByPath: byPath, in: cursorDirectory)
            } ?? (files: [], truncated: false)
            let baseSide: FileSide = startCP.map { .checkpoint(sessionID: sessionID, id: $0) } ?? .worktree
            let headSide: FileSide = endCP.map { .checkpoint(sessionID: sessionID, id: $0) } ?? .worktree
            return SessionChanges(
                folder: root, branch: branch, baseName: base.name, baseOid: base.oid,
                commits: localCommits(commits, head: head), commitCount: commitCount + 2,
                unpushedFrom: unpushed?.index, uncommittedCount: uncommittedCount,
                stagedCount: stagedCount, unstagedCount: unstagedCount,
                base: baseSide, head: headSide, files: diffResult.files,
                truncated: diffResult.truncated, turns: turns, unpushedTurnsFrom: unpushedTurnsFrom)
        case .all, .uncommitted, .commits: break
        }

        let compared = try sides(root, shown, branchStart: base.oid, head: head)
        let unpushedSet = unpushedPaths(
            root, head: head, commits: commits, unpushed: unpushed, comparedHead: compared.head)

        let diff = ["diff", "--no-color", "--no-ext-diff", "--find-renames"] + compared.arguments
        let counts = parseNumstat(try text(root, diff + ["--numstat", "-z"]))
        let sections = splitPatch(try text(root, diff + ["--src-prefix=a/", "--dst-prefix=b/"]))
        // Both list the files in the same order; should they ever not, each diff is worked out from the files instead.
        let matched = sections.count == counts.count

        let tracked = counts.prefix(maxFiles).enumerated().map { index, count in
            let section = matched ? sections[index] : nil
            let entry = byPath[count.path]
            let patch = section?.patch
            let full = (root as NSString).appendingPathComponent(count.path)
            let hasUncommitted: Bool =
                switch compared.head {
                case .worktree: (entry?.isStaged ?? false) || (entry?.isUnstaged ?? false)
                case .index: entry?.isStaged ?? false
                case .commit, .checkpoint: false
                }
            let local: LocalChangeKind? =
                hasUncommitted ? .uncommitted : unpushedSet.contains(count.path) ? .unpushed : nil
            return SessionFile(
                file: ChangedFile(
                    path: count.path, previousPath: count.previousPath,
                    status: section?.status ?? (count.previousPath != nil ? "renamed" : "modified"),
                    additions: count.additions, deletions: count.deletions, patch: patch, viewed: isFullyStaged(entry)),
                staged: entry?.isStaged ?? false,
                version: version(patch, count.additions, count.deletions, stamp(full)),
                local: local)
        }
        let listed = Set(tracked.map(\.file.path))
        let untracked =
            compared.head == .worktree ? status.filter { $0.worktree == "?" && !listed.contains($0.path) } : []
        let added = untracked.prefix(max(0, maxFiles - tracked.count)).compactMap { Self.untracked(root, $0) }
        return SessionChanges(
            folder: root, branch: branch, baseName: base.name, baseOid: base.oid,
            commits: localCommits(commits, head: head), commitCount: commitCount + 2,
            unpushedFrom: unpushed?.index, uncommittedCount: uncommittedCount,
            stagedCount: stagedCount, unstagedCount: unstagedCount,
            base: compared.base, head: compared.head, files: tracked + added,
            truncated: counts.count + untracked.count > maxFiles, turns: turns, unpushedTurnsFrom: unpushedTurnsFrom)
    }

    static func content(_ data: Data) -> FileContent {
        if data.count > maxTextBytes { return FileContent(text: nil, reason: .tooLarge) }
        if isBinary(data) { return FileContent(text: nil, reason: .binary) }
        return FileContent(text: String(decoding: data, as: UTF8.self), reason: nil)
    }

    static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// A file's text in the working tree, in the index, at a commit, or at a Cursor checkpoint.
    public static func fileContent(
        in folder: String,
        path: String,
        side: FileSide,
        cursorDirectory: URL = CursorStore.userDirectory
    ) async throws -> FileContent {
        try await Task.detached(priority: .userInitiated) {
            try fileContentNow(in: folder, path: path, side: side, cursorDirectory: cursorDirectory)
        }.value
    }

    static func fileContentNow(
        in folder: String,
        path: String,
        side: FileSide,
        cursorDirectory: URL = CursorStore.userDirectory
    ) throws -> FileContent {
        let missing = FileContent(text: nil, reason: .missing)
        guard isSafePath(path) else { return missing }
        let root = try root(of: folder)
        let object: String
        switch side {
        case .worktree:
            // A link may lead out of the checkout, which is not the session's to show.
            guard let real = realPath((root as NSString).appendingPathComponent(path)),
                let realRoot = realPath(root), real.hasPrefix(realRoot + "/"),
                let info = try? FileManager.default.attributesOfItem(atPath: real),
                info[.type] as? FileAttributeType == .typeRegular
            else { return missing }
            if (info[.size] as? Int ?? 0) > maxTextBytes { return FileContent(text: nil, reason: .tooLarge) }
            guard let data = FileManager.default.contents(atPath: real) else { return missing }
            return content(data)
        case .checkpoint(let sessionID, let checkpointID):
            return CursorCheckpoints.fileContent(
                sessionID: sessionID, checkpointID: checkpointID, root: root, path: path, in: cursorDirectory)
        case .index: object = ":\(path)"
        case .commit(let oid): object = "\(oid):\(path)"
        }
        guard let data = try? run(root, ["cat-file", "blob", object]) else { return missing }
        return content(data)
    }

    /// Direct files and subdirectories inside `path` in the working tree or at a commit.
    public static func directoryEntries(
        in folder: String, path: String, side: FileSide
    ) async throws -> [DirectoryEntry] {
        try await Task.detached(priority: .userInitiated) {
            try directoryEntriesNow(in: folder, path: path, side: side)
        }.value
    }

    static func directoryEntriesNow(in folder: String, path: String, side: FileSide) throws -> [DirectoryEntry] {
        let normalized = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if !normalized.isEmpty, !isSafePath(normalized) { return [] }
        let root = try root(of: folder)

        switch side {
        case .worktree:
            guard let realRoot = realPath(root) else { return [] }
            let target = normalized.isEmpty ? root : (root as NSString).appendingPathComponent(normalized)
            guard let realTarget = realPath(target),
                  realTarget == realRoot || realTarget.hasPrefix(realRoot + "/")
            else { return [] }

            let names = (try? FileManager.default.contentsOfDirectory(atPath: realTarget)) ?? []
            let prefix = normalized.isEmpty ? "" : "\(normalized)/"
            var candidates: [(entry: DirectoryEntry, checkPath: String)] = []
            for name in names where name != ".git" {
                let full = (realTarget as NSString).appendingPathComponent(name)
                guard let realChild = realPath(full),
                      realChild.hasPrefix(realRoot + "/"),
                      let info = try? FileManager.default.attributesOfItem(atPath: realChild),
                      let type = info[.type] as? FileAttributeType
                else { continue }
                let relPath = prefix + name
                if type == .typeDirectory {
                    candidates.append((DirectoryEntry(name: name, path: relPath, kind: .dir), relPath + "/"))
                } else if type == .typeRegular {
                    candidates.append((DirectoryEntry(name: name, path: relPath, kind: .file), relPath))
                }
            }
            let ignored = ignoredPaths(in: root, paths: candidates.map(\.checkPath))
            return candidates
                .filter { !ignored.contains($0.checkPath) && !ignored.contains($0.entry.path) }
                .map(\.entry)
        case .commit(let oid):
            let spec = normalized.isEmpty ? oid : "\(oid):\(normalized)"
            guard let data = try? run(root, ["ls-tree", "-z", spec]) else { return [] }
            return parseLsTree(data, prefix: normalized.isEmpty ? "" : "\(normalized)/")
        case .index, .checkpoint:
            // Fall back to HEAD tree for index/checkpoint snapshots when browsing unchanged directories.
            guard let oid = maybe(root, ["rev-parse", "--verify", "--quiet", "HEAD^{commit}"]) else { return [] }
            let spec = normalized.isEmpty ? oid : "\(oid):\(normalized)"
            guard let data = try? run(root, ["ls-tree", "-z", spec]) else { return [] }
            return parseLsTree(data, prefix: normalized.isEmpty ? "" : "\(normalized)/")
        }
    }

    static func parseLsTree(_ data: Data, prefix: String) -> [DirectoryEntry] {
        var entries: [DirectoryEntry] = []
        for record in data.split(separator: 0) {
            guard let line = String(data: Data(record), encoding: .utf8),
                  let tab = line.firstIndex(of: "\t")
            else { continue }
            let meta = line[..<tab].split(separator: " ")
            guard meta.count >= 2 else { continue }
            let kind: DirectoryEntry.Kind
            switch meta[1] {
            case "tree": kind = .dir
            case "blob": kind = .file
            default: continue
            }
            let name = String(line[line.index(after: tab)...])
            entries.append(DirectoryEntry(name: name, path: prefix + name, kind: kind))
        }
        return entries
    }

    private static func ignoredPaths(in root: String, paths: [String]) -> Set<String> {
        guard !paths.isEmpty else { return [] }
        var ignored = Set<String>()
        for start in stride(from: 0, to: paths.count, by: 200) {
            let chunk = Array(paths[start..<min(start + 200, paths.count)])
            let process = Process()
            process.executableURL = URL(fileURLWithPath: gitPath)
            process.arguments = ["-c", "core.quotepath=off", "check-ignore", "-z", "--"] + chunk
            process.currentDirectoryURL = URL(fileURLWithPath: root)
            var environment = ProcessInfo.processInfo.environment
            environment["GIT_OPTIONAL_LOCKS"] = "0"
            process.environment = environment
            let output = Pipe()
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
            guard (try? process.run()) != nil else { continue }
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            // git check-ignore exits 0 when matches exist, 1 when none are ignored.
            guard process.terminationStatus == 0 else { continue }
            for record in data.split(separator: 0) {
                if let path = String(data: Data(record), encoding: .utf8), !path.isEmpty {
                    ignored.insert(path)
                }
            }
        }
        return ignored
    }

    /// Whether a folder has `branch` checked out, in a checkout with a remote on GitHub for one of `repos`, given
    /// as "owner/repo" in lower case.
    public static func isCheckout(_ folder: String, of repos: [String], on branch: String) async -> Bool {
        await Task.detached(priority: .utility) { isCheckoutNow(folder, of: repos, on: branch) }.value
    }

    static func isCheckoutNow(_ folder: String, of repos: [String], on branch: String) -> Bool {
        guard maybe(folder, ["symbolic-ref", "--quiet", "--short", "HEAD"]) == branch else { return false }
        let urls = maybe(folder, ["config", "--get-regexp", #"^remote\..*\.url$"#]) ?? ""
        return urls.split(separator: "\n").contains { line in
            guard let space = line.firstIndex(of: " ") else { return false }
            return githubRepo(ofRemote: String(line[line.index(after: space)...])).map(repos.contains) ?? false
        }
    }

    /// Stages files, or takes them out of the index again, as `git add` and `git restore --staged` do.
    public static func stage(in folder: String, paths: [String], staged: Bool) async throws {
        try await Task.detached(priority: .userInitiated) { try stageNow(in: folder, paths: paths, staged: staged) }
            .value
    }

    static func stageNow(in folder: String, paths: [String], staged: Bool) throws {
        guard !paths.isEmpty, paths.allSatisfy(isSafePath) else { return }
        let root = try root(of: folder)
        if staged {
            _ = try run(root, ["--literal-pathspecs", "add", "--all", "--"] + paths)
        } else if maybe(root, ["rev-parse", "--verify", "--quiet", "HEAD^{commit}"]) != nil {
            _ = try run(root, ["--literal-pathspecs", "restore", "--staged", "--"] + paths)
        } else {
            _ = try run(root, ["--literal-pathspecs", "rm", "--cached", "-r", "--quiet", "--"] + paths)
        }
    }
}

extension PullDetail {
    /// The pull request's branch, without the owner of the fork it may come from.
    public var headBranch: String {
        headLabel.split(separator: ":", maxSplits: 1).last.map(String.init) ?? headLabel
    }

    /// The repositories a checkout of the branch may have as a remote, as "owner/repo" in lower case: the base
    /// repository, and a fork the pull request comes from, which is taken to keep the name.
    public var headRepos: [String] {
        let fork = headLabel.firstIndex(of: ":").map { String(headLabel[..<$0]) }
        return [ref.owner, fork].compactMap { $0 }.map { "\($0)/\(ref.repo)".lowercased() }
    }
}

extension PullRef {
    /// Stands in for a Cursor session where a pull request is expected. No GitHub owner can be named "-".
    public static func session(_ id: String) -> PullRef {
        PullRef(owner: "-", repo: id, number: 0)
    }

    /// The Cursor session this stands in for, if it is one.
    public var sessionID: String? {
        owner == "-" ? repo : nil
    }
}
