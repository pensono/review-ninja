import Foundation

/// One user turn in a local Grok Build session that changed at least one file in the checkout.
public struct CursorTurn: Identifiable, Hashable, Codable, Sendable {
    /// Turn message ID (or `"turn:<index>"` when unavailable).
    public var id: String
    /// 1-based ordinal among the session's listed turns, oldest first.
    public var number: Int
    /// First line of the user's prompt.
    public var headline: String
    public var date: Date
    /// Base turn index (`baseTurnCount`) of the checkpoint taken right before this turn began.
    public var startCheckpointID: String
    /// Base turn index of the next checkpointed turn, or nil when this turn ends at the live working tree.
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

/// A run of a session's turns, as inclusive indices into its turn list.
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

/// Reads per-turn filesystem checkpoints from Grok Build's local `sessions/<sessionID>/session.sqlite`.
///
/// Each file modified during turn `baseTurnCount` gets a row in `ItemTable` under
/// `agentHost:checkpoints:<12-digit baseTurnCount>:<sha256(path)>` containing its pre-turn content (`before`,
/// omitted when the file did not exist before that turn). A file's content at the start of turn `T` is therefore
/// the `before` of its earliest checkpoint with `baseTurnCount >= T`, or its live worktree content if no turn
/// `>= T` touched it.
public enum CursorCheckpoints {
    /// Maximum number of turns with edits returned per session.
    public static let maxTurns = 40
    private static let checkpointPrefix = "agentHost:checkpoints:"
    private static let checkpointRangeEnd = "agentHost:checkpoints;"
    private static let baseTurnDigits = 12

    // MARK: Pure helpers (tested directly)

    /// Cleans a user message's text into a single-line prompt headline.
    public static func cleanTurnHeadline(_ text: String?) -> String {
        guard var raw = text, !raw.isEmpty else { return "Turn" }
        // Strip internal XML wrappers occasionally prepended to prompts.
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

    /// Parses the 12-digit `baseTurnCount` from an `agentHost:checkpoints:<12-digit>:<hash>` key.
    static func parseCheckpointTurnIndex(_ key: String) -> Int? {
        guard key.hasPrefix(checkpointPrefix) else { return nil }
        let start = key.index(key.startIndex, offsetBy: checkpointPrefix.count)
        guard let end = key.index(start, offsetBy: baseTurnDigits, limitedBy: key.endIndex) else { return nil }
        let digits = key[start..<end]
        guard digits.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        if end < key.endIndex, key[end] != ":" { return nil }
        return Int(digits)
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

    // MARK: Storage shapes

    private struct CheckpointRow: Decodable {
        var path: String
        var before: String?
    }

    private struct SessionManifest: Decodable {
        var latestRootBlobIdHex: String?
    }

    private struct RootHeader: Decodable {
        var turns: [Int]?
        var lastTurn: String?
    }

    private struct FileCheckpoint {
        var baseTurnCount: Int
        var before: String?
    }

    private struct TurnInfo {
        var id: String
        var headline: String
        var date: Date
    }

    // MARK: Public API

    /// Lists recent turns of `sessionID` that modified at least one file in `root`, oldest first.
    public static func loadTurns(
        sessionID: String,
        root: String,
        in directory: URL = CursorStore.userDirectory
    ) -> [CursorTurn] {
        guard let db = openSessionDatabase(sessionID: sessionID, in: directory) else { return [] }
        let realRoot = Checkout.realPath(root)
        let (byPath, turnIndices) = loadCheckpoints(db: db, root: root, realRoot: realRoot, fromTurn: nil)
        guard !turnIndices.isEmpty else { return [] }

        // Index files touched at each baseTurnCount so we only diff files touched in that turn.
        var filesByTurn: [Int: [String]] = [:]
        for (relPath, entries) in byPath {
            for entry in entries {
                filesByTurn[entry.baseTurnCount, default: []].append(relPath)
            }
        }

        var worktreeCache: [String: String?] = [:]
        var changedTurns: [(startT: Int, endT: Int?, changed: Int)] = []
        changedTurns.reserveCapacity(turnIndices.count)

        for index in turnIndices.indices {
            let startT = turnIndices[index]
            let endT: Int? = index + 1 < turnIndices.count ? turnIndices[index + 1] : nil
            let candidates = filesByTurn[startT] ?? []
            var changed = 0
            for relPath in candidates {
                let baseText = reconstructFile(
                    relPath: relPath, atTurn: startT, byPath: byPath,
                    root: root, realRoot: realRoot, worktreeCache: &worktreeCache)
                let headText: String?
                if let endT {
                    headText = reconstructFile(
                        relPath: relPath, atTurn: endT, byPath: byPath,
                        root: root, realRoot: realRoot, worktreeCache: &worktreeCache)
                } else {
                    headText = cachedWorktreeText(
                        relPath: relPath, root: root, realRoot: realRoot, cache: &worktreeCache)
                }
                if baseText != headText { changed += 1 }
            }
            if changed > 0 {
                changedTurns.append((startT, endT, changed))
            }
        }

        guard !changedTurns.isEmpty else { return [] }
        let trimmed = changedTurns.count > maxTurns ? Array(changedTurns.suffix(maxTurns)) : changedTurns
        let rootHeader = loadRootHeader(db: db, sessionID: sessionID, in: directory)

        return trimmed.enumerated().map { idx, item in
            let info = loadTurnInfo(db: db, baseTurnCount: item.startT, rootHeader: rootHeader)
            return CursorTurn(
                id: info.id,
                number: idx + 1,
                headline: info.headline,
                date: info.date,
                startCheckpointID: String(item.startT),
                endCheckpointID: item.endT.map(String.init),
                changedFiles: item.changed
            )
        }
    }

    /// Reconstructs a single file's content at `checkpointID` (a `baseTurnCount` string).
    public static func fileContent(
        sessionID: String,
        checkpointID: String,
        root: String,
        path: String,
        in directory: URL = CursorStore.userDirectory
    ) -> FileContent {
        let missing = FileContent(text: nil, reason: .missing)
        guard isSafePath(path),
            let turnIndex = Int(checkpointID), turnIndex >= 0,
            let db = openSessionDatabase(sessionID: sessionID, in: directory)
        else { return missing }

        let realRoot = Checkout.realPath(root)
        let (byPath, _) = loadCheckpoints(db: db, root: root, realRoot: realRoot, fromTurn: turnIndex)
        var worktreeCache: [String: String?] = [:]
        guard let text = reconstructFile(
            relPath: path, atTurn: turnIndex, byPath: byPath,
            root: root, realRoot: realRoot, worktreeCache: &worktreeCache)
        else {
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
        guard let startT = Int(startCheckpointID), startT >= 0,
            let db = openSessionDatabase(sessionID: sessionID, in: directory)
        else { return ([], false) }

        let endT: Int?
        if let endCheckpointID {
            guard let parsed = Int(endCheckpointID), parsed >= 0 else { return ([], false) }
            endT = parsed
        } else {
            endT = nil
        }

        let realRoot = Checkout.realPath(root)
        let (byPath, _) = loadCheckpoints(db: db, root: root, realRoot: realRoot, fromTurn: startT)

        // Only files with at least one checkpoint in [startT, endT) (or >= startT when endT is nil) can differ.
        let candidates = byPath.compactMap { relPath, entries -> String? in
            let touched = entries.contains { entry in
                entry.baseTurnCount >= startT && (endT.map { entry.baseTurnCount < $0 } ?? true)
            }
            return touched ? relPath : nil
        }.sorted()

        var worktreeCache: [String: String?] = [:]
        var results: [SessionFile] = []
        var totalChanged = 0

        for path in candidates {
            let baseText = reconstructFile(
                relPath: path, atTurn: startT, byPath: byPath,
                root: root, realRoot: realRoot, worktreeCache: &worktreeCache)
            let headText: String?
            if let endT {
                headText = reconstructFile(
                    relPath: path, atTurn: endT, byPath: byPath,
                    root: root, realRoot: realRoot, worktreeCache: &worktreeCache)
            } else {
                headText = cachedWorktreeText(
                    relPath: path, root: root, realRoot: realRoot, cache: &worktreeCache)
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

            let isLive = endT == nil
            let gitEntry = isLive ? statusByPath[path] : nil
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

    private static func isSafeSessionID(_ id: String) -> Bool {
        !id.isEmpty && !id.hasPrefix("bc-") && !id.contains("/") && !id.contains("\\") && id != "." && id != ".."
    }

    private static func openSessionDatabase(sessionID: String, in directory: URL) -> ReadOnlyDatabase? {
        guard isSafeSessionID(sessionID) else { return nil }
        let dbPath = directory
            .appendingPathComponent("sessions", isDirectory: true)
            .appendingPathComponent(sessionID, isDirectory: true)
            .appendingPathComponent("session.sqlite")
            .path
        return ReadOnlyDatabase(path: dbPath)
    }

    private static func formatTurnIndex(_ index: Int) -> String {
        String(format: "%012d", index)
    }

    private static func loadCheckpoints(
        db: ReadOnlyDatabase, root: String, realRoot: String?, fromTurn: Int?
    ) -> (byPath: [String: [FileCheckpoint]], turnIndices: [Int]) {
        let lowerBound: String
        if let fromTurn, fromTurn > 0 {
            lowerBound = "\(checkpointPrefix)\(formatTurnIndex(fromTurn)):"
        } else {
            lowerBound = checkpointPrefix
        }
        let rows = db.rows(
            "SELECT key, value FROM ItemTable WHERE key >= ? AND key < ?",
            [lowerBound, checkpointRangeEnd]
        )
        let decoder = JSONDecoder()
        var byPath: [String: [FileCheckpoint]] = [:]
        var turnSet: Set<Int> = []

        for row in rows where row.count >= 2 {
            guard let key = row[0], let raw = row[1],
                let baseTurn = parseCheckpointTurnIndex(key),
                let data = raw.data(using: .utf8),
                let parsed = try? decoder.decode(CheckpointRow.self, from: data),
                let rel = relativePath(of: parsed.path, under: root, realRoot: realRoot)
            else { continue }
            byPath[rel, default: []].append(FileCheckpoint(baseTurnCount: baseTurn, before: parsed.before))
            turnSet.insert(baseTurn)
        }

        for key in byPath.keys {
            byPath[key]?.sort { $0.baseTurnCount < $1.baseTurnCount }
        }
        return (byPath, turnSet.sorted())
    }

    private static func reconstructFile(
        relPath: String,
        atTurn turnIndex: Int,
        byPath: [String: [FileCheckpoint]],
        root: String,
        realRoot: String?,
        worktreeCache: inout [String: String?]
    ) -> String? {
        if let entries = byPath[relPath],
            let match = entries.first(where: { $0.baseTurnCount >= turnIndex })
        {
            return match.before
        }
        return cachedWorktreeText(relPath: relPath, root: root, realRoot: realRoot, cache: &worktreeCache)
    }

    private static func cachedWorktreeText(
        relPath: String, root: String, realRoot: String?, cache: inout [String: String?]
    ) -> String? {
        if let cached = cache[relPath] { return cached }
        let value = readWorktreeText(root: root, realRoot: realRoot, path: relPath)
        cache[relPath] = value
        return value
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

    private static func loadRootHeader(db: ReadOnlyDatabase, sessionID: String, in directory: URL) -> RootHeader? {
        let decoder = JSONDecoder()
        var rootHex: String?
        if let rawManifest = db.item("ItemTable", "agentHost:sessionManifest"),
            let data = rawManifest.data(using: .utf8),
            let manifest = try? decoder.decode(SessionManifest.self, from: data)
        {
            rootHex = manifest.latestRootBlobIdHex
        }
        if rootHex == nil {
            let metaURL = directory
                .appendingPathComponent("sessions", isDirectory: true)
                .appendingPathComponent(sessionID, isDirectory: true)
                .appendingPathComponent("meta.json")
            if let data = try? Data(contentsOf: metaURL),
                let meta = try? decoder.decode(SessionMeta.self, from: data)
            {
                rootHex = meta.latestRootBlobIdHex
            }
        }
        guard let rootHex, !rootHex.isEmpty,
            let rootBytes = db.blob("cursorDiskKV", "agentKv:blob:\(rootHex)"),
            rootBytes.count >= 4
        else { return nil }

        let headerLength = Int(
            UInt32(rootBytes[0])
                | (UInt32(rootBytes[1]) << 8)
                | (UInt32(rootBytes[2]) << 16)
                | (UInt32(rootBytes[3]) << 24)
        )
        guard headerLength > 0, 4 + headerLength <= rootBytes.count else { return nil }
        let headerData = rootBytes.subdata(in: 4..<(4 + headerLength))
        return try? decoder.decode(RootHeader.self, from: headerData)
    }

    private static func loadTurnInfo(
        db: ReadOnlyDatabase, baseTurnCount: Int, rootHeader: RootHeader?
    ) -> TurnInfo {
        let fallback = TurnInfo(id: "turn:\(baseTurnCount)", headline: "Turn", date: .distantPast)
        guard let turnHex = resolveTurnBlobHex(db: db, baseTurnCount: baseTurnCount, rootHeader: rootHeader),
            let turnBlob = db.blob("cursorDiskKV", "agentKv:blob:\(turnHex)")
        else { return fallback }

        // ConversationTurnStructure: field 1 = AgentConversationTurnStructure
        guard let agentTurnBytes = firstBytesField(in: turnBlob, fieldNumber: 1) else { return fallback }
        // AgentConversationTurnStructure: field 1 = user_message (32-byte blob ref), field 10 = user_message_id
        guard let userRef = firstBytesField(in: agentTurnBytes, fieldNumber: 1), userRef.count == 32 else {
            return fallback
        }
        let fallbackMessageID = firstBytesField(in: agentTurnBytes, fieldNumber: 10).flatMap {
            String(data: $0, encoding: .utf8)
        }

        let userHex = hexString(userRef)
        guard let userBlob = db.blob("cursorDiskKV", "agentKv:blob:\(userHex)") else { return fallback }

        let fields = decodeProtoFields(userBlob)
        var text = fields.first(where: { $0.field == 1 })?.bytes.flatMap { String(data: $0, encoding: .utf8) }
        if (text == nil || text!.isEmpty),
            let textBlobRef = fields.first(where: { $0.field == 18 })?.bytes,
            textBlobRef.count == 32,
            let textData = db.blob("cursorDiskKV", "agentKv:blob:\(hexString(textBlobRef))")
        {
            text = String(data: textData, encoding: .utf8)
        }
        let messageID = fields.first(where: { $0.field == 2 })?.bytes.flatMap { String(data: $0, encoding: .utf8) }
        let startedMs = fields.first(where: { $0.field == 25 })?.varint
        let completedMs = fields.first(where: { $0.field == 26 })?.varint
        let dateMs = startedMs ?? completedMs
        let date = dateMs.map { Date(timeIntervalSince1970: Double($0) / 1000) } ?? .distantPast
        let chosenID = [messageID, fallbackMessageID].compactMap { $0 }.first { !$0.isEmpty } ?? fallback.id
        return TurnInfo(id: chosenID, headline: cleanTurnHeadline(text), date: date)
    }

    private static func resolveTurnBlobHex(
        db: ReadOnlyDatabase, baseTurnCount: Int, rootHeader: RootHeader?
    ) -> String? {
        if let range = rootHeader?.turns, range.count >= 2 {
            let start = range[0]
            let end = range[1]
            let listedCount = max(0, end - start)
            if baseTurnCount < listedCount {
                let key = "agentHost:turns:\(formatTurnIndex(start + baseTurnCount))"
                if let ref = db.blob("cursorDiskKV", key), ref.count == 32 {
                    return hexString(ref)
                }
            } else if baseTurnCount == listedCount, let last = rootHeader?.lastTurn, !last.isEmpty {
                return last
            }
            return nil
        }
        // Fallback when root header is unavailable: read direct 0-based turn index.
        let key = "agentHost:turns:\(formatTurnIndex(baseTurnCount))"
        if let ref = db.blob("cursorDiskKV", key), ref.count == 32 {
            return hexString(ref)
        }
        return nil
    }

    // MARK: Minimal protobuf wire decoder

    private struct ProtoField {
        var field: Int
        var varint: UInt64?
        var bytes: Data?
    }

    private static func decodeProtoFields(_ data: Data) -> [ProtoField] {
        var out: [ProtoField] = []
        let bytes = [UInt8](data)
        var i = 0
        let n = bytes.count
        while i < n {
            guard let tag = readVarint(bytes, &i) else { break }
            let field = Int(tag >> 3)
            let wire = Int(tag & 0x7)
            switch wire {
            case 0:
                guard let v = readVarint(bytes, &i) else { return out }
                out.append(ProtoField(field: field, varint: v, bytes: nil))
            case 1:
                guard i + 8 <= n else { return out }
                i += 8
            case 2:
                guard let len64 = readVarint(bytes, &i) else { return out }
                let len = Int(clamping: len64)
                guard len >= 0, i + len <= n else { return out }
                out.append(ProtoField(field: field, varint: nil, bytes: Data(bytes[i..<(i + len)])))
                i += len
            case 5:
                guard i + 4 <= n else { return out }
                i += 4
            default:
                return out
            }
        }
        return out
    }

    private static func firstBytesField(in data: Data, fieldNumber: Int) -> Data? {
        decodeProtoFields(data).first(where: { $0.field == fieldNumber })?.bytes
    }

    private static func readVarint(_ bytes: [UInt8], _ index: inout Int) -> UInt64? {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while index < bytes.count {
            let b = bytes[index]
            index += 1
            result |= UInt64(b & 0x7f) << shift
            if (b & 0x80) == 0 { return result }
            shift += 7
            if shift >= 64 { return nil }
        }
        return nil
    }

    private static func hexString(_ data: Data) -> String {
        let digits = Array("0123456789abcdef".utf8)
        var out = [UInt8]()
        out.reserveCapacity(data.count * 2)
        for byte in data {
            out.append(digits[Int(byte >> 4)])
            out.append(digits[Int(byte & 0x0f)])
        }
        return String(decoding: out, as: UTF8.self)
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
}
