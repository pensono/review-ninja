import Foundation

/// One user turn in a local Cursor session that changed at least one file in the checkout.
public struct CursorTurn: Identifiable, Hashable, Codable, Sendable {
    /// Cursor's user bubble ID.
    public var id: String
    /// 1-based ordinal among the session's listed turns, oldest first.
    public var number: Int
    /// First line of the user's prompt.
    public var headline: String
    public var date: Date
    /// Checkpoint taken right before this turn began.
    public var startCheckpointID: String
    /// Checkpoint taken right before the next turn began, or nil when this turn ends at the live working tree.
    public var endCheckpointID: String?
    /// Files inside the checkout modified during this turn.
    public var changedFiles: Int

    public init(
        id: String,
        number: Int,
        headline: String,
        date: Date,
        startCheckpointID: String,
        endCheckpointID: String?,
        changedFiles: Int
    ) {
        self.id = id
        self.number = number
        self.headline = headline
        self.date = date
        self.startCheckpointID = startCheckpointID
        self.endCheckpointID = endCheckpointID
        self.changedFiles = changedFiles
    }
}

/// A run of a Cursor session's turns, as inclusive indices into its turn list.
public struct TurnRange: Hashable, Sendable {
    public var from: Int
    public var to: Int

    public init(from: Int, to: Int) {
        self.from = min(from, to)
        self.to = max(from, to)
    }

    public var count: Int { to - from + 1 }
}

/// Headline for a single turn, "Last N turns" when a multi-turn range reaches the newest turn, or "N turns".
public func turnRangeLabel(_ turns: [CursorTurn], _ range: TurnRange) -> String {
    guard turns.indices.contains(range.from), turns.indices.contains(range.to) else {
        return range.count == 1 ? "1 turn" : "\(range.count) turns"
    }
    if range.from == range.to { return turns[range.from].headline }
    if range.to == turns.count - 1 { return "Last \(range.count) turns" }
    return "\(range.count) turns"
}

/// One line-range replacement in Cursor's `originalModelDiffWrtV0` checkpoint format.
public struct CursorDiffHunk: Hashable, Codable, Sendable {
    public struct OriginalRange: Hashable, Codable, Sendable {
        /// 1-based inclusive start line in the V0 baseline.
        public var startLineNumber: Int
        /// 1-based exclusive end line in the V0 baseline.
        public var endLineNumberExclusive: Int

        public init(startLineNumber: Int, endLineNumberExclusive: Int) {
            self.startLineNumber = startLineNumber
            self.endLineNumberExclusive = endLineNumberExclusive
        }
    }

    public var original: OriginalRange
    public var modified: [String]

    public init(original: OriginalRange, modified: [String]) {
        self.original = original
        self.modified = modified
    }
}

/// Reads per-turn filesystem checkpoints from Cursor's local `state.vscdb` (`cursorDiskKV`).
public enum CursorCheckpoints {
    /// Maximum number of turns with edits returned per session.
    public static let maxTurns = 40
    /// How many recent real user bubbles to inspect before capping at `maxTurns` (covers Q&A turns with no edits).
    private static let maxBubblesToScan = 80
    /// Maximum checkpoints/bubbles fetched per SQLite `IN` clause.
    private static let sqlBatchSize = 150

    // MARK: Pure helpers (tested directly)

    /// Reconstructs a file's text at a checkpoint by applying Cursor's `originalModelDiffWrtV0` hunks onto `v0`.
    public static func applyDiff(_ v0: String, hunks: [CursorDiffHunk]) -> String {
        guard !hunks.isEmpty else { return v0 }
        let lines = v0.components(separatedBy: "\n")
        let sorted = hunks.sorted { $0.original.startLineNumber < $1.original.startLineNumber }
        var out: [String] = []
        out.reserveCapacity(lines.count)
        // 1-based line cursor into `lines`.
        var pos = 1
        for hunk in sorted {
            let start = max(pos, min(hunk.original.startLineNumber, lines.count + 1))
            let endExclusive = max(start, min(hunk.original.endLineNumberExclusive, lines.count + 1))
            if pos < start {
                out.append(contentsOf: lines[(pos - 1)..<(start - 1)])
            }
            out.append(contentsOf: hunk.modified)
            pos = endExclusive
        }
        if pos <= lines.count {
            out.append(contentsOf: lines[(pos - 1)...])
        }
        return out.joined(separator: "\n")
    }

    /// Cleans a user bubble's text into a single-line prompt headline.
    public static func cleanTurnHeadline(_ text: String?) -> String {
        guard var raw = text, !raw.isEmpty else { return "Turn" }
        // Strip internal XML wrappers Cursor occasionally prepends to prompts.
        raw = raw.replacing(#/<timestamp>[\s\S]*?</timestamp>/#, with: "")
        raw = raw.replacing(#/<system_reminder>[\s\S]*?</system_reminder>/#, with: "")
        raw = raw.replacing(#/<attached_files>[\s\S]*?</attached_files>/#, with: "")
        raw = raw.replacing(#/</?user_query>/#, with: "")
        let line = raw
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty }) ?? "Turn"
        return line.count > 80 ? "\(line.prefix(79))…" : line
    }

    /// Normalizes a `file://` URI or POSIX path into a path relative to `root`, or nil if outside `root`.
    static func relativePath(of uriOrPath: String, under root: String, realRoot: String?) -> String? {
        let posix: String
        if uriOrPath.hasPrefix("file://"), let url = URL(string: uriOrPath), url.isFileURL {
            posix = url.path
        } else if uriOrPath.hasPrefix("file://") {
            let stripped = String(uriOrPath.dropFirst("file://".count))
            posix = stripped.removingPercentEncoding ?? stripped
        } else {
            posix = uriOrPath
        }
        let normalized = URL(fileURLWithPath: posix).standardizedFileURL.path
        let bases = [root, realRoot].compactMap { $0 }
        if let matched = matchRelative(normalized, under: bases) { return matched }
        // Cursor may record URIs through a symlink (e.g. /var -> /private/var) while git reports realpath.
        let resolved = resolveThroughSymlinks(normalized)
        if resolved != normalized, let matched = matchRelative(resolved, under: bases) { return matched }
        return nil
    }

    private static func matchRelative(_ path: String, under bases: [String]) -> String? {
        for base in bases {
            let prefix = base.hasSuffix("/") ? base : base + "/"
            if path.hasPrefix(prefix) {
                let rel = String(path.dropFirst(prefix.count))
                return isSafePath(rel) ? rel : nil
            }
        }
        return nil
    }

    /// Resolves symlinks on `path`, falling back to its nearest existing ancestor when `path` was deleted.
    private static func resolveThroughSymlinks(_ path: String) -> String {
        if let real = Checkout.realPath(path) { return real }
        var current = (path as NSString).deletingLastPathComponent
        var tail = [(path as NSString).lastPathComponent]
        while !current.isEmpty && current != "/" {
            if let real = Checkout.realPath(current) {
                return ([real] + tail.reversed()).joined(separator: "/")
            }
            tail.append((current as NSString).lastPathComponent)
            current = (current as NSString).deletingLastPathComponent
        }
        return path
    }

    // MARK: SQLite JSON shapes

    private struct ComposerData: Decodable {
        struct HeaderLog: Decodable {
            var chunkCount: Int?
        }
        struct ConversationHeader: Decodable {
            struct Grouping: Decodable {
                var isSimulatedMsg: Bool?
            }
            var bubbleId: String
            var type: Int?
            var grouping: Grouping?
        }
        struct OriginalFileState: Decodable {
            var isNewlyCreated: Bool?
            var content: String?
            var contentKey: String?
        }
        var headerLog: HeaderLog?
        var fullConversationHeadersOnly: [ConversationHeader]?
        var originalFileStates: [String: OriginalFileState]?
    }

    private struct UserBubble: Decodable {
        var type: Int?
        var text: String?
        var createdAt: String?
        var checkpointId: String?
    }

    private struct CheckpointRecord: Decodable {
        struct FileRef: Decodable {
            struct URI: Decodable {
                var path: String?
                var external: String?
            }
            var uri: URI?
            var originalModelDiffWrtV0: [CursorDiffHunk]?
        }
        var files: [FileRef]?
        var nonExistentFiles: [FileRef]?
    }

    /// Normalized, repo-relative view of a checkpoint.
    private struct ParsedCheckpoint {
        var files: [String: [CursorDiffHunk]]
        var nonExistent: Set<String>
    }

    private struct TrackedFile {
        var isNewlyCreated: Bool
        var inlineContent: String?
        var contentKey: String?
    }

    // MARK: Public API

    /// Lists recent turns of `sessionID` that modified at least one file in `root`, oldest first.
    public static func loadTurns(
        sessionID: String,
        root: String,
        in directory: URL = CursorStore.userDirectory
    ) -> [CursorTurn] {
        guard !sessionID.isEmpty, !sessionID.hasPrefix("bc-"),
            let db = ReadOnlyDatabase(path: directory.appendingPathComponent("globalStorage/state.vscdb").path),
            let composer = loadComposer(db: db, sessionID: sessionID)
        else { return [] }

        let realRoot = Checkout.realPath(root)
        let tracked = trackedFiles(from: composer, root: root, realRoot: realRoot)
        guard !tracked.isEmpty else { return [] }

        let userBubbleIDs = recentUserBubbleIDs(db: db, sessionID: sessionID, composer: composer)
        guard !userBubbleIDs.isEmpty else { return [] }

        let bubbles = batchItems(db: db, keys: userBubbleIDs.map { "bubbleId:\(sessionID):\($0)" })
        let decoder = JSONDecoder()

        struct RawTurn {
            var id: String
            var headline: String
            var date: Date
            var checkpointID: String
        }

        var rawTurns: [RawTurn] = []
        rawTurns.reserveCapacity(userBubbleIDs.count)
        for bid in userBubbleIDs {
            guard let raw = bubbles["bubbleId:\(sessionID):\(bid)"],
                let data = raw.data(using: .utf8),
                let bubble = try? decoder.decode(UserBubble.self, from: data),
                bubble.type == 1,
                let cpID = bubble.checkpointId, !cpID.isEmpty
            else { continue }
            rawTurns.append(
                RawTurn(
                    id: bid,
                    headline: cleanTurnHeadline(bubble.text),
                    date: parseISO8601(bubble.createdAt) ?? .distantPast,
                    checkpointID: cpID
                ))
        }
        guard !rawTurns.isEmpty else { return [] }

        let uniqueCPIDs = Array(Set(rawTurns.map(\.checkpointID)))
        let cpRawMap = batchItems(db: db, keys: uniqueCPIDs.map { "checkpointId:\(sessionID):\($0)" })
        var parsedCPs: [String: ParsedCheckpoint] = [:]
        parsedCPs.reserveCapacity(uniqueCPIDs.count)
        for cpID in uniqueCPIDs {
            guard let raw = cpRawMap["checkpointId:\(sessionID):\(cpID)"],
                let parsed = parseCheckpoint(raw, root: root, realRoot: realRoot)
            else { continue }
            parsedCPs[cpID] = parsed
        }

        var turns: [CursorTurn] = []
        for index in rawTurns.indices {
            let current = rawTurns[index]
            guard let startCP = parsedCPs[current.checkpointID] else { continue }
            let endCPID: String? = index + 1 < rawTurns.count ? rawTurns[index + 1].checkpointID : nil

            let changed: Int
            if let endCPID {
                guard let endCP = parsedCPs[endCPID] else { continue }
                changed = countChangesBetweenCheckpoints(start: startCP, end: endCP, tracked: tracked)
            } else {
                changed = countChangesToWorktree(
                    db: db, root: root, realRoot: realRoot, start: startCP, tracked: tracked)
            }
            guard changed > 0 else { continue }
            turns.append(
                CursorTurn(
                    id: current.id,
                    number: 0,
                    headline: current.headline,
                    date: current.date,
                    startCheckpointID: current.checkpointID,
                    endCheckpointID: endCPID,
                    changedFiles: changed
                ))
        }

        let trimmed = turns.count > maxTurns ? Array(turns.suffix(maxTurns)) : turns
        return trimmed.enumerated().map { idx, turn in
            var copy = turn
            copy.number = idx + 1
            return copy
        }
    }

    /// Reconstructs a single file's content at `checkpointID`.
    public static func fileContent(
        sessionID: String,
        checkpointID: String,
        root: String,
        path: String,
        in directory: URL = CursorStore.userDirectory
    ) -> FileContent {
        let missing = FileContent(text: nil, reason: .missing)
        guard isSafePath(path),
            let db = ReadOnlyDatabase(path: directory.appendingPathComponent("globalStorage/state.vscdb").path),
            let composer = loadComposer(db: db, sessionID: sessionID),
            let rawCP = db.item("cursorDiskKV", "checkpointId:\(sessionID):\(checkpointID)")
        else { return missing }

        let realRoot = Checkout.realPath(root)
        let tracked = trackedFiles(from: composer, root: root, realRoot: realRoot)
        guard let cp = parseCheckpoint(rawCP, root: root, realRoot: realRoot) else { return missing }

        guard let text = reconstructFile(db: db, path: path, checkpoint: cp, tracked: tracked, ofsCache: nil) else {
            return missing
        }
        return Checkout.content(Data(text.utf8))
    }

    /// Computes changed files between `startCheckpointID` and either `endCheckpointID` or the live working tree.
    static func diffFiles(
        sessionID: String,
        root: String,
        startCheckpointID: String,
        endCheckpointID: String?,
        statusByPath: [String: StatusEntry],
        in directory: URL = CursorStore.userDirectory
    ) -> (files: [SessionFile], truncated: Bool) {
        guard let db = ReadOnlyDatabase(path: directory.appendingPathComponent("globalStorage/state.vscdb").path),
            let composer = loadComposer(db: db, sessionID: sessionID),
            let rawStart = db.item("cursorDiskKV", "checkpointId:\(sessionID):\(startCheckpointID)")
        else { return ([], false) }

        let realRoot = Checkout.realPath(root)
        let tracked = trackedFiles(from: composer, root: root, realRoot: realRoot)
        guard let startCP = parseCheckpoint(rawStart, root: root, realRoot: realRoot) else { return ([], false) }

        let endCP: ParsedCheckpoint?
        if let endCheckpointID {
            guard let rawEnd = db.item("cursorDiskKV", "checkpointId:\(sessionID):\(endCheckpointID)"),
                let parsed = parseCheckpoint(rawEnd, root: root, realRoot: realRoot)
            else { return ([], false) }
            endCP = parsed
        } else {
            endCP = nil
        }

        // Candidate paths inside the checkout.
        let candidates: [String]
        if let endCP {
            var set = Set(startCP.files.keys)
            set.formUnion(endCP.files.keys)
            set.formUnion(startCP.nonExistent)
            set.formUnion(endCP.nonExistent)
            candidates = set.filter { path in
                fileDiffersBetweenCheckpoints(path: path, start: startCP, end: endCP, tracked: tracked)
            }.sorted()
        } else {
            var set = Set(tracked.keys)
            set.formUnion(startCP.files.keys)
            set.formUnion(startCP.nonExistent)
            candidates = set.sorted()
        }

        // Batch-load ofsContent for every candidate that needs V0 from SQLite.
        let neededKeys = candidates.compactMap { path -> String? in
            guard let info = tracked[path], !info.isNewlyCreated, info.inlineContent == nil else { return nil }
            return info.contentKey
        }
        let ofsCache = batchItems(db: db, keys: neededKeys)

        var results: [SessionFile] = []
        var totalChanged = 0
        for path in candidates {
            let baseText = reconstructFile(db: db, path: path, checkpoint: startCP, tracked: tracked, ofsCache: ofsCache)
            let headText: String?
            if let endCP {
                headText = reconstructFile(db: db, path: path, checkpoint: endCP, tracked: tracked, ofsCache: ofsCache)
            } else {
                headText = readWorktreeText(root: root, realRoot: realRoot, path: path)
            }
            if baseText == headText { continue }
            totalChanged += 1
            guard results.count < Checkout.maxFiles else { continue }

            let status: String
            let additions: Int
            let deletions: Int
            switch (baseText, headText) {
            case (nil, let head?):
                status = "added"
                additions = countTextLines(head)
                deletions = 0
            case (let base?, nil):
                status = "removed"
                additions = 0
                deletions = countTextLines(base)
            case (let base?, let head?):
                status = "modified"
                (additions, deletions) = countLineDiff(old: base, new: head)
            case (nil, nil):
                continue
            }

            let gitEntry = endCP == nil ? statusByPath[path] : nil
            let isLive = endCP == nil
            let local: LocalChangeKind? =
                isLive && ((gitEntry?.isStaged ?? false) || (gitEntry?.isUnstaged ?? false)) ? .uncommitted : nil

            var hasher = Hasher()
            hasher.combine(startCheckpointID)
            hasher.combine(endCheckpointID ?? "worktree")
            hasher.combine(path)
            hasher.combine(baseText)
            hasher.combine(headText)
            let version = String(hasher.finalize(), radix: 36)

            results.append(
                SessionFile(
                    file: ChangedFile(
                        path: path,
                        status: status,
                        additions: additions,
                        deletions: deletions,
                        patch: nil,
                        viewed: isLive ? isFullyStaged(gitEntry) : false
                    ),
                    staged: isLive ? (gitEntry?.isStaged ?? false) : false,
                    version: version,
                    local: local
                ))
        }
        return (results, totalChanged > Checkout.maxFiles)
    }

    // MARK: Private helpers

    private static func loadComposer(db: ReadOnlyDatabase, sessionID: String) -> ComposerData? {
        guard let raw = db.item("cursorDiskKV", "composerData:\(sessionID)"),
            let data = raw.data(using: .utf8)
        else { return nil }
        return try? JSONDecoder().decode(ComposerData.self, from: data)
    }

    private static func trackedFiles(
        from composer: ComposerData, root: String, realRoot: String?
    ) -> [String: TrackedFile] {
        var out: [String: TrackedFile] = [:]
        for (uri, state) in composer.originalFileStates ?? [:] {
            guard let rel = relativePath(of: uri, under: root, realRoot: realRoot) else { continue }
            out[rel] = TrackedFile(
                isNewlyCreated: state.isNewlyCreated == true,
                inlineContent: state.content,
                contentKey: state.contentKey
            )
        }
        return out
    }

    /// Walks Cursor's chunked `composerConvHeaders` backwards (or `fullConversationHeadersOnly` for older layouts)
    /// to return up to `maxBubblesToScan` real user bubble IDs, oldest first.
    private static func recentUserBubbleIDs(
        db: ReadOnlyDatabase, sessionID: String, composer: ComposerData
    ) -> [String] {
        let decoder = JSONDecoder()
        if let chunkCount = composer.headerLog?.chunkCount, chunkCount > 0 {
            var collected: [String] = []
            for idx in stride(from: chunkCount - 1, through: 0, by: -1) {
                let key = String(format: "composerConvHeaders:%@:%06d", sessionID, idx)
                guard let raw = db.item("cursorDiskKV", key),
                    let data = raw.data(using: .utf8),
                    let entries = try? decoder.decode([ComposerData.ConversationHeader].self, from: data)
                else { continue }
                let userIDs = entries.compactMap { entry -> String? in
                    guard entry.type == 1, entry.grouping?.isSimulatedMsg != true else { return nil }
                    return entry.bubbleId
                }
                for id in userIDs.reversed() {
                    collected.append(id)
                    if collected.count >= maxBubblesToScan { break }
                }
                if collected.count >= maxBubblesToScan { break }
            }
            return collected.reversed()
        }

        let headers = (composer.fullConversationHeadersOnly ?? []).compactMap { entry -> String? in
            guard entry.type == 1, entry.grouping?.isSimulatedMsg != true else { return nil }
            return entry.bubbleId
        }
        return headers.count > maxBubblesToScan ? Array(headers.suffix(maxBubblesToScan)) : headers
    }

    private static func parseCheckpoint(_ raw: String, root: String, realRoot: String?) -> ParsedCheckpoint? {
        guard let data = raw.data(using: .utf8),
            let record = try? JSONDecoder().decode(CheckpointRecord.self, from: data)
        else { return nil }
        var files: [String: [CursorDiffHunk]] = [:]
        for ref in record.files ?? [] {
            guard let candidate = ref.uri?.path ?? ref.uri?.external,
                let rel = relativePath(of: candidate, under: root, realRoot: realRoot)
            else { continue }
            files[rel] = ref.originalModelDiffWrtV0 ?? []
        }
        var nonExistent: Set<String> = []
        for ref in record.nonExistentFiles ?? [] {
            guard let candidate = ref.uri?.path ?? ref.uri?.external,
                let rel = relativePath(of: candidate, under: root, realRoot: realRoot)
            else { continue }
            nonExistent.insert(rel)
        }
        return ParsedCheckpoint(files: files, nonExistent: nonExistent)
    }

    private static func fileDiffersBetweenCheckpoints(
        path: String, start: ParsedCheckpoint, end: ParsedCheckpoint, tracked: [String: TrackedFile]
    ) -> Bool {
        let startGone = start.nonExistent.contains(path)
        let endGone = end.nonExistent.contains(path)
        let isNew = tracked[path]?.isNewlyCreated == true
        let startExists = !startGone && (start.files[path] != nil || (!isNew && tracked[path] != nil))
        let endExists = !endGone && (end.files[path] != nil || (!isNew && tracked[path] != nil))
        if startExists != endExists { return true }
        if !startExists { return false }
        return (start.files[path] ?? []) != (end.files[path] ?? [])
    }

    private static func countChangesBetweenCheckpoints(
        start: ParsedCheckpoint, end: ParsedCheckpoint, tracked: [String: TrackedFile]
    ) -> Int {
        var paths = Set(start.files.keys)
        paths.formUnion(end.files.keys)
        paths.formUnion(start.nonExistent)
        paths.formUnion(end.nonExistent)
        var count = 0
        for path in paths where fileDiffersBetweenCheckpoints(path: path, start: start, end: end, tracked: tracked) {
            count += 1
        }
        return count
    }

    private static func countChangesToWorktree(
        db: ReadOnlyDatabase,
        root: String,
        realRoot: String?,
        start: ParsedCheckpoint,
        tracked: [String: TrackedFile]
    ) -> Int {
        var paths = Set(tracked.keys)
        paths.formUnion(start.files.keys)
        paths.formUnion(start.nonExistent)
        let neededKeys = paths.compactMap { path -> String? in
            guard let info = tracked[path], !info.isNewlyCreated, info.inlineContent == nil else { return nil }
            return info.contentKey
        }
        let ofsCache = batchItems(db: db, keys: neededKeys)
        var count = 0
        for path in paths {
            let baseText = reconstructFile(db: db, path: path, checkpoint: start, tracked: tracked, ofsCache: ofsCache)
            let headText = readWorktreeText(root: root, realRoot: realRoot, path: path)
            if baseText != headText { count += 1 }
        }
        return count
    }

    private static func reconstructFile(
        db: ReadOnlyDatabase,
        path: String,
        checkpoint: ParsedCheckpoint,
        tracked: [String: TrackedFile],
        ofsCache: [String: String]?
    ) -> String? {
        if checkpoint.nonExistent.contains(path) { return nil }
        let info = tracked[path]
        if let hunks = checkpoint.files[path] {
            let v0: String
            if let info, !info.isNewlyCreated {
                v0 = loadV0(db: db, info: info, ofsCache: ofsCache) ?? ""
            } else {
                v0 = ""
            }
            return applyDiff(v0, hunks: hunks)
        }
        guard let info, !info.isNewlyCreated else { return nil }
        return loadV0(db: db, info: info, ofsCache: ofsCache) ?? ""
    }

    private static func loadV0(
        db: ReadOnlyDatabase, info: TrackedFile, ofsCache: [String: String]?
    ) -> String? {
        if let inline = info.inlineContent { return inline }
        guard let key = info.contentKey else { return nil }
        if let ofsCache { return ofsCache[key] }
        return db.item("cursorDiskKV", key)
    }

    private static func readWorktreeText(root: String, realRoot: String?, path: String) -> String? {
        guard let realRoot else { return nil }
        let full = (root as NSString).appendingPathComponent(path)
        guard let real = Checkout.realPath(full),
            real.hasPrefix(realRoot + "/"),
            let info = try? FileManager.default.attributesOfItem(atPath: real),
            info[.type] as? FileAttributeType == .typeRegular,
            (info[.size] as? Int ?? 0) <= Checkout.maxTextBytes,
            let data = FileManager.default.contents(atPath: real),
            !isBinary(data)
        else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    private static func batchItems(db: ReadOnlyDatabase, keys: [String]) -> [String: String] {
        let unique = Array(Set(keys))
        guard !unique.isEmpty else { return [:] }
        var out: [String: String] = [:]
        out.reserveCapacity(unique.count)
        for start in stride(from: 0, to: unique.count, by: sqlBatchSize) {
            let chunk = Array(unique[start..<min(start + sqlBatchSize, unique.count)])
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ", ")
            let rows = db.rows("SELECT key, value FROM cursorDiskKV WHERE key IN (\(placeholders))", chunk)
            for row in rows where row.count >= 2 {
                if let key = row[0], let value = row[1] { out[key] = value }
            }
        }
        return out
    }

    private static func countTextLines(_ text: String) -> Int {
        guard !text.isEmpty else { return 0 }
        return splitLines(text).count
    }

    private static func countLineDiff(old: String, new: String) -> (additions: Int, deletions: Int) {
        let oldLines = splitLines(old)
        let newLines = splitLines(new)
        if let edits = diff(oldLines, newLines) {
            var adds = 0
            var dels = 0
            for edit in edits {
                if case .change(let deleted, let inserted) = edit {
                    dels += deleted
                    adds += inserted
                }
            }
            return (adds, dels)
        }
        return (newLines.count, oldLines.count)
    }

    private static func parseISO8601(_ value: String?) -> Date? {
        guard let value, !value.isEmpty else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: value) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: value)
    }
}
