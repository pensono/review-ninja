import CryptoKit
import Foundation
import SQLite3
import Testing

@testable import ReviewCore

@Suite struct CursorCheckpointsTests {
    @Test func parsesCheckpointTurnIndices() {
        #expect(CursorCheckpoints.parseCheckpointTurnIndex("agentHost:checkpoints:000000000022:abcdef") == 22)
        #expect(CursorCheckpoints.parseCheckpointTurnIndex("agentHost:checkpoints:000000000000:0123") == 0)
        #expect(CursorCheckpoints.parseCheckpointTurnIndex("agentHost:checkpoints:bad:0123") == nil)
        #expect(CursorCheckpoints.parseCheckpointTurnIndex("agentHost:other:000000000001:0123") == nil)
    }

    @Test func cleansTurnHeadlines() {
        #expect(CursorCheckpoints.cleanTurnHeadline("  \n  Fix the bug \nsecond line") == "Fix the bug")
        #expect(
            CursorCheckpoints.cleanTurnHeadline(
                "<timestamp>now</timestamp><system_reminder>ignore</system_reminder><user_query>\nReal prompt\n</user_query>"
            ) == "Real prompt")
        #expect(CursorCheckpoints.cleanTurnHeadline("") == "Turn")
        #expect(CursorCheckpoints.cleanTurnHeadline("   \n\t ") == "Turn")
        let long = String(repeating: "a", count: 100)
        let cleaned = CursorCheckpoints.cleanTurnHeadline(long)
        #expect(cleaned.count == 80)
        #expect(cleaned.hasSuffix("…"))
    }

    @Test func resolvesAndLabelsTurnSelections() {
        let now = Date()
        let turns = [
            CursorTurn(
                id: "t1", number: 1, headline: "Add parser", date: now,
                startCheckpointID: "0", endCheckpointID: "1", changedFiles: 2),
            CursorTurn(
                id: "t2", number: 2, headline: "Refine parser", date: now,
                startCheckpointID: "1", endCheckpointID: "2", changedFiles: 1),
            CursorTurn(
                id: "t3", number: 3, headline: "Add tests", date: now,
                startCheckpointID: "2", endCheckpointID: nil, changedFiles: 1),
        ]
        #expect(turnRangeLabel(turns, TurnRange(from: 0, to: 0)) == "Add parser")
        #expect(turnRangeLabel(turns, TurnRange(from: 0, to: 1)) == "2 turns")
        #expect(turnRangeLabel(turns, TurnRange(from: 1, to: 2)) == "Last 2 turns")
        #expect(SessionShown.lastAgentTurn.turnRange(in: []) == nil)
        #expect(SessionShown.lastAgentTurn.turnRange(in: Array(turns.prefix(2))) == TurnRange(from: 1, to: 1))
        #expect(SessionShown.lastAgentTurn.turnRange(in: turns) == TurnRange(from: 2, to: 2))
        #expect(SessionShown.turns(from: "t2", to: "t2").turnRange(in: turns) == TurnRange(from: 1, to: 1))
    }

    @Test func loadsTurnsReconstructsCheckpointsAndDiffsRanges() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("grok-cp-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let repoURL = tempRoot.appendingPathComponent("repo")
        let grokDir = tempRoot.appendingPathComponent("grok-build")
        let sessionID = "sess-1"
        let sessionDir = grokDir.appendingPathComponent("sessions/\(sessionID)", isDirectory: true)
        try FileManager.default.createDirectory(at: repoURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sessionDir, withIntermediateDirectories: true)

        // Initialize a real git repo so Checkout.changes can run against it too.
        try runGit(in: repoURL, ["init", "-b", "main"])
        try runGit(in: repoURL, ["config", "user.email", "test@example.com"])
        try runGit(in: repoURL, ["config", "user.name", "Test"])

        let aURL = repoURL.appendingPathComponent("a.txt")
        let bURL = repoURL.appendingPathComponent("b.txt")
        let newURL = repoURL.appendingPathComponent("new.txt")

        // Initial commit (before Turn 0)
        try "alpha\nbeta\ngamma\n".write(to: aURL, atomically: true, encoding: .utf8)
        try "keep me\n".write(to: bURL, atomically: true, encoding: .utf8)
        try runGit(in: repoURL, ["add", "."])
        try runGit(in: repoURL, ["commit", "-m", "initial"])

        // Live worktree after Turn 2:
        // - Turn 0: edits a.txt ("beta" -> "BETA") and creates new.txt ("created in turn 0\n")
        // - Turn 1: edits a.txt to the same content (no-op checkpoint, should be omitted!)
        // - Turn 2 (lastTurn): edits new.txt ("created in turn 0\nupdated in turn 2\n") and deletes b.txt
        try "alpha\nBETA\ngamma\n".write(to: aURL, atomically: true, encoding: .utf8)
        try "created in turn 0\nupdated in turn 2\n".write(to: newURL, atomically: true, encoding: .utf8)
        try FileManager.default.removeItem(at: bURL)

        // Without checkpoints, the preset must not show unrelated worktree changes.
        let empty = try await Checkout.changes(
            in: repoURL.path, shown: .lastAgentTurn, sessionID: sessionID, cursorDirectory: grokDir)
        #expect(empty.files.isEmpty)

        let dbPath = sessionDir.appendingPathComponent("session.sqlite").path
        var db: OpaquePointer?
        #expect(sqlite3_open(dbPath, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        #expect(
            sqlite3_exec(
                db,
                """
                CREATE TABLE ItemTable (key TEXT UNIQUE ON CONFLICT REPLACE, value BLOB);
                CREATE TABLE cursorDiskKV (key TEXT UNIQUE ON CONFLICT REPLACE, value BLOB);
                """,
                nil, nil, nil
            ) == SQLITE_OK)

        // Encode 3 turns: turn 0 and turn 1 in agentHost:turns:*, turn 2 in root.lastTurn (using text_blob_id spill!).
        let turn0Blob = encodeTurn(
            db: db,
            messageID: "m0",
            text: "Update beta and add new.txt",
            startedAtMs: 1_796_292_000_000,
            spillTextToBlob: false
        )
        let turn1Blob = encodeTurn(
            db: db,
            messageID: "m1",
            text: "No-op turn",
            startedAtMs: 1_796_292_300_000,
            spillTextToBlob: false
        )
        let turn2Blob = encodeTurn(
            db: db,
            messageID: "m2",
            text: "Extend new.txt and delete b.txt",
            startedAtMs: 1_796_292_600_000,
            spillTextToBlob: true
        )

        try insertBlob(db, "cursorDiskKV", "agentHost:turns:000000000000", turn0Blob.id)
        try insertBlob(db, "cursorDiskKV", "agentHost:turns:000000000001", turn1Blob.id)

        let rootHeaderJSON = """
            {"version":1,"turns":[0,2],"lastTurn":"\(turn2Blob.hex)"}
            """
        let rootHeaderData = Data(rootHeaderJSON.utf8)
        var rootLen = UInt32(rootHeaderData.count).littleEndian
        var rootPayload = Data(bytes: &rootLen, count: 4)
        rootPayload.append(rootHeaderData)
        let rootBlob = storeBlob(db: db, data: rootPayload)

        try insertItemJSON(
            db, "agentHost:sessionManifest",
            ["manifestVersion": 2, "sessionId": sessionID, "latestRootBlobIdHex": rootBlob.hex]
        )

        // Record Grok Build checkpoints in ItemTable:
        // Turn 0: a.txt before="alpha\nbeta\ngamma\n", new.txt before=nil (newly created)
        try insertCheckpoint(db, turn: 0, path: aURL.path, before: "alpha\nbeta\ngamma\n")
        try insertCheckpoint(db, turn: 0, path: newURL.path, before: nil)
        // Turn 1: a.txt before="alpha\nBETA\ngamma\n" (same as live worktree -> no-op!)
        try insertCheckpoint(db, turn: 1, path: aURL.path, before: "alpha\nBETA\ngamma\n")
        // Turn 2: new.txt before="created in turn 0\n", b.txt before="keep me\n"
        try insertCheckpoint(db, turn: 2, path: newURL.path, before: "created in turn 0\n")
        try insertCheckpoint(db, turn: 2, path: bURL.path, before: "keep me\n")

        let rootPath = repoURL.path

        // 1. Load turns: turn 1 (0 net changes) should be omitted.
        let turns = CursorCheckpoints.loadTurns(sessionID: sessionID, root: rootPath, in: grokDir)
        #expect(turns.count == 2)
        #expect(turns[0].id == "m0")
        #expect(turns[0].number == 1)
        #expect(turns[0].headline == "Update beta and add new.txt")
        #expect(turns[0].date == Date(timeIntervalSince1970: 1_796_292_000))
        #expect(turns[0].changedFiles == 2)
        #expect(turns[0].startCheckpointID == "0")
        #expect(turns[0].endCheckpointID == "1")

        #expect(turns[1].id == "m2")
        #expect(turns[1].number == 2)
        #expect(turns[1].headline == "Extend new.txt and delete b.txt")
        #expect(turns[1].date == Date(timeIntervalSince1970: 1_796_292_600))
        #expect(turns[1].changedFiles == 2)
        #expect(turns[1].startCheckpointID == "2")
        #expect(turns[1].endCheckpointID == nil)

        // 2. Diff Turn 0 only via Checkout.changes
        let turn0Changes = try await Checkout.changes(
            in: rootPath,
            shown: .turns(from: "m0", to: "m0"),
            sessionID: sessionID,
            cursorDirectory: grokDir
        )
        #expect(turn0Changes.base == .checkpoint(sessionID: sessionID, id: "0"))
        #expect(turn0Changes.head == .checkpoint(sessionID: sessionID, id: "1"))
        #expect(turn0Changes.files.map(\.file.path) == ["a.txt", "new.txt"])
        #expect(turn0Changes.files[0].file.status == "modified")
        #expect(turn0Changes.files[1].file.status == "added")

        let aBefore = try await Checkout.fileContent(
            in: rootPath, path: "a.txt", side: turn0Changes.base, cursorDirectory: grokDir)
        let aAfter = try await Checkout.fileContent(
            in: rootPath, path: "a.txt", side: turn0Changes.head, cursorDirectory: grokDir)
        let newBefore = try await Checkout.fileContent(
            in: rootPath, path: "new.txt", side: turn0Changes.base, cursorDirectory: grokDir)
        let newAfter = try await Checkout.fileContent(
            in: rootPath, path: "new.txt", side: turn0Changes.head, cursorDirectory: grokDir)
        #expect(aBefore.text == "alpha\nbeta\ngamma\n")
        #expect(aAfter.text == "alpha\nBETA\ngamma\n")
        #expect(newBefore.text == nil)
        #expect(newAfter.text == "created in turn 0\n")

        // 3. Diff Turn 2 only (2 -> live worktree)
        let turn2Changes = try await Checkout.changes(
            in: rootPath,
            shown: .turns(from: "m2", to: "m2"),
            sessionID: sessionID,
            cursorDirectory: grokDir
        )
        #expect(turn2Changes.base == .checkpoint(sessionID: sessionID, id: "2"))
        #expect(turn2Changes.head == .worktree)
        #expect(turn2Changes.files.map(\.file.path) == ["b.txt", "new.txt"])
        #expect(turn2Changes.files[0].file.status == "removed")
        #expect(turn2Changes.files[1].file.status == "modified")

        let latest = try await Checkout.changes(
            in: rootPath, shown: .lastAgentTurn, sessionID: sessionID, cursorDirectory: grokDir)
        #expect(latest.base == turn2Changes.base)
        #expect(latest.head == turn2Changes.head)
        #expect(latest.files == turn2Changes.files)

        // 4. Diff full range Turn 0..Turn 2 (0 -> live worktree)
        let rangeChanges = try await Checkout.changes(
            in: rootPath,
            shown: .turns(from: "m0", to: "m2"),
            sessionID: sessionID,
            cursorDirectory: grokDir
        )
        #expect(rangeChanges.base == .checkpoint(sessionID: sessionID, id: "0"))
        #expect(rangeChanges.head == .worktree)
        #expect(rangeChanges.files.map(\.file.path) == ["a.txt", "b.txt", "new.txt"])
        #expect(rangeChanges.files[0].file.status == "modified")
        #expect(rangeChanges.files[1].file.status == "removed")
        #expect(rangeChanges.files[2].file.status == "added")
    }

    @Test func classifiesUnpushedTurnsRelativeToPushedUpstream() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("cursor-unpushed-turns-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let repoURL = tempRoot.appendingPathComponent("repo")
        try FileManager.default.createDirectory(at: repoURL, withIntermediateDirectories: true)

        try runGit(in: repoURL, ["init", "-b", "main"])
        try runGit(in: repoURL, ["config", "user.email", "test@example.com"])
        try runGit(in: repoURL, ["config", "user.name", "Test"])

        let aURL = repoURL.appendingPathComponent("a.txt")
        try "v1\n".write(to: aURL, atomically: true, encoding: .utf8)
        try runGit(in: repoURL, ["add", "."])
        try runGit(
            in: repoURL,
            ["commit", "-m", "pushed commit"],
            env: [
                "GIT_AUTHOR_DATE": "2026-12-03T10:05:00Z",
                "GIT_COMMITTER_DATE": "2026-12-03T10:05:00Z",
            ]
        )
        let pushedOid = try runGitOutput(in: repoURL, ["rev-parse", "HEAD"])

        let fmt = ISO8601DateFormatter()
        let turns = [
            CursorTurn(
                id: "t1", number: 1, headline: "Before push",
                date: fmt.date(from: "2026-12-03T10:00:00Z")!,
                startCheckpointID: "0", endCheckpointID: "1", changedFiles: 1),
            CursorTurn(
                id: "t2", number: 2, headline: "Same second as push",
                date: fmt.date(from: "2026-12-03T10:05:00Z")!,
                startCheckpointID: "1", endCheckpointID: "2", changedFiles: 1),
            CursorTurn(
                id: "t3", number: 3, headline: "After push",
                date: fmt.date(from: "2026-12-03T10:06:00Z")!,
                startCheckpointID: "2", endCheckpointID: nil, changedFiles: 1),
        ]

        #expect(
            Checkout.unpushedTurnsStart(
                repoURL.path, turns: turns, upstream: nil,
                hasUnpushedCommits: false, uncommittedCount: 1) == 0)

        #expect(
            Checkout.unpushedTurnsStart(
                repoURL.path, turns: turns, upstream: pushedOid,
                hasUnpushedCommits: false, uncommittedCount: 0) == 3)

        #expect(
            Checkout.unpushedTurnsStart(
                repoURL.path, turns: turns, upstream: pushedOid,
                hasUnpushedCommits: false, uncommittedCount: 1) == 2)

        #expect(
            Checkout.unpushedTurnsStart(
                repoURL.path, turns: turns, upstream: pushedOid,
                hasUnpushedCommits: true, uncommittedCount: 0) == 2)

        #expect(
            Checkout.unpushedTurnsStart(
                repoURL.path, turns: Array(turns.prefix(2)), upstream: pushedOid,
                hasUnpushedCommits: false, uncommittedCount: 1) == 2)
    }
}

// MARK: Test fixture builders for Grok Build session.sqlite

private func encodeVarint(_ value: UInt64) -> Data {
    var v = value
    var out = Data()
    while true {
        var byte = UInt8(v & 0x7f)
        v >>= 7
        if v != 0 { byte |= 0x80 }
        out.append(byte)
        if v == 0 { break }
    }
    return out
}

private func protoBytes(field: Int, _ data: Data) -> Data {
    var out = encodeVarint(UInt64((field << 3) | 2))
    out.append(encodeVarint(UInt64(data.count)))
    out.append(data)
    return out
}

private func protoVarint(field: Int, _ value: UInt64) -> Data {
    var out = encodeVarint(UInt64((field << 3) | 0))
    out.append(encodeVarint(value))
    return out
}

private func storeBlob(db: OpaquePointer?, data: Data) -> (id: Data, hex: String) {
    let digest = SHA256.hash(data: data)
    let id = Data(digest)
    let hex = id.map { String(format: "%02x", $0) }.joined()
    try! insertBlob(db, "cursorDiskKV", "agentKv:blob:\(hex)", data)
    return (id, hex)
}

private func encodeTurn(
    db: OpaquePointer?,
    messageID: String,
    text: String,
    startedAtMs: UInt64,
    spillTextToBlob: Bool
) -> (id: Data, hex: String) {
    var userMsg = Data()
    if spillTextToBlob {
        let textBlob = storeBlob(db: db, data: Data(text.utf8))
        userMsg.append(protoBytes(field: 18, textBlob.id))
    } else {
        userMsg.append(protoBytes(field: 1, Data(text.utf8)))
    }
    userMsg.append(protoBytes(field: 2, Data(messageID.utf8)))
    userMsg.append(protoVarint(field: 25, startedAtMs))
    let userBlob = storeBlob(db: db, data: userMsg)

    let agentTurn = protoBytes(field: 1, userBlob.id)
    let turnStructure = protoBytes(field: 1, agentTurn)
    return storeBlob(db: db, data: turnStructure)
}

private func insertCheckpoint(_ db: OpaquePointer?, turn: Int, path: String, before: String?) throws {
    let hash = SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
    let key = String(format: "agentHost:checkpoints:%012d:%@", turn, hash)
    var obj: [String: Any] = ["v": 1, "path": path, "origin": "daemon"]
    if let before { obj["before"] = before }
    try insertItemJSON(db, key, obj)
}

private func insertItemJSON(_ db: OpaquePointer?, _ key: String, _ json: Any) throws {
    let data = try JSONSerialization.data(withJSONObject: json)
    try insertBlob(db, "ItemTable", key, data)
}

private func insertBlob(_ db: OpaquePointer?, _ table: String, _ key: String, _ data: Data) throws {
    var stmt: OpaquePointer?
    #expect(
        sqlite3_prepare_v2(db, "INSERT INTO \(table) (key, value) VALUES (?, ?);", -1, &stmt, nil)
            == SQLITE_OK)
    defer { sqlite3_finalize(stmt) }
    let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    sqlite3_bind_text(stmt, 1, key, -1, transient)
    _ = data.withUnsafeBytes { raw in
        sqlite3_bind_blob(stmt, 2, raw.baseAddress, Int32(raw.count), transient)
    }
    #expect(sqlite3_step(stmt) == SQLITE_DONE)
}

private func runGit(in dir: URL, _ args: [String], env: [String: String] = [:]) throws {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    proc.arguments = args
    proc.currentDirectoryURL = dir
    if !env.isEmpty {
        proc.environment = ProcessInfo.processInfo.environment.merging(env) { _, new in new }
    }
    proc.standardOutput = Pipe()
    proc.standardError = Pipe()
    try proc.run()
    proc.waitUntilExit()
    #expect(proc.terminationStatus == 0)
}

private func runGitOutput(in dir: URL, _ args: [String]) throws -> String {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    proc.arguments = args
    proc.currentDirectoryURL = dir
    let out = Pipe()
    proc.standardOutput = out
    proc.standardError = Pipe()
    try proc.run()
    proc.waitUntilExit()
    #expect(proc.terminationStatus == 0)
    return String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        .trimmingCharacters(in: .whitespacesAndNewlines)
}
