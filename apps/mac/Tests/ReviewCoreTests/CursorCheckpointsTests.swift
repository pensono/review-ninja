import Foundation
import SQLite3
import Testing

@testable import ReviewCore

@Suite struct CursorCheckpointsTests {
    @Test func appliesSingleAndMultipleHunksIncludingOutOfOrder() {
        let v0 = "line 1\nline 2\nline 3\nline 4\n"
        // Replace line 2 and insert after line 3, given out of order.
        let hunks = [
            CursorDiffHunk(
                original: .init(startLineNumber: 4, endLineNumberExclusive: 4),
                modified: ["inserted"]
            ),
            CursorDiffHunk(
                original: .init(startLineNumber: 2, endLineNumberExclusive: 3),
                modified: ["LINE TWO", "EXTRA"]
            ),
        ]
        #expect(
            CursorCheckpoints.applyDiff(v0, hunks: hunks)
                == "line 1\nLINE TWO\nEXTRA\nline 3\ninserted\nline 4\n")
    }

    @Test func appliesDiffOntoNewlyCreatedEmptyBaseline() {
        let hunks = [
            CursorDiffHunk(
                original: .init(startLineNumber: 1, endLineNumberExclusive: 2),
                modified: ["hello", "world"]
            )
        ]
        #expect(CursorCheckpoints.applyDiff("", hunks: hunks) == "hello\nworld")
    }

    @Test func deletesLinesWithEmptyModifiedArray() {
        let v0 = "a\nb\nc\nd"
        let hunks = [
            CursorDiffHunk(
                original: .init(startLineNumber: 2, endLineNumberExclusive: 4),
                modified: []
            )
        ]
        #expect(CursorCheckpoints.applyDiff(v0, hunks: hunks) == "a\nd")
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

    @Test func formatsTurnRangeLabels() {
        let now = Date()
        let turns = [
            CursorTurn(
                id: "t1", number: 1, headline: "Add parser", date: now,
                startCheckpointID: "cp1", endCheckpointID: "cp2", changedFiles: 2),
            CursorTurn(
                id: "t2", number: 2, headline: "Refine parser", date: now,
                startCheckpointID: "cp2", endCheckpointID: "cp3", changedFiles: 1),
            CursorTurn(
                id: "t3", number: 3, headline: "Add tests", date: now,
                startCheckpointID: "cp3", endCheckpointID: nil, changedFiles: 1),
        ]
        #expect(turnRangeLabel(turns, TurnRange(from: 0, to: 0)) == "Add parser")
        #expect(turnRangeLabel(turns, TurnRange(from: 0, to: 1)) == "2 turns")
        #expect(turnRangeLabel(turns, TurnRange(from: 1, to: 2)) == "Last 2 turns")
    }

    @Test func loadsTurnsReconstructsCheckpointsAndDiffsRanges() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("cursor-cp-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let repoURL = tempRoot.appendingPathComponent("repo")
        let cursorDir = tempRoot.appendingPathComponent("cursor-user")
        let globalStorage = cursorDir.appendingPathComponent("globalStorage")
        try FileManager.default.createDirectory(at: repoURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: globalStorage, withIntermediateDirectories: true)

        // Initialize a real git repo so Checkout.changes can run against it too.
        try runGit(in: repoURL, ["init", "-b", "main"])
        try runGit(in: repoURL, ["config", "user.email", "test@example.com"])
        try runGit(in: repoURL, ["config", "user.name", "Test"])

        let aURL = repoURL.appendingPathComponent("a.txt")
        let bURL = repoURL.appendingPathComponent("b.txt")
        let newURL = repoURL.appendingPathComponent("new.txt")

        // Initial commit (V0)
        try "alpha\nbeta\ngamma\n".write(to: aURL, atomically: true, encoding: .utf8)
        try "keep me\n".write(to: bURL, atomically: true, encoding: .utf8)
        try runGit(in: repoURL, ["add", "."])
        try runGit(in: repoURL, ["commit", "-m", "initial"])

        // Live worktree after Turn 3:
        // - Turn 1: edits a.txt ("beta" -> "BETA") and creates new.txt ("created in turn 1\n")
        // - Turn 2: makes no file changes (should be omitted!)
        // - Turn 3: edits new.txt and deletes b.txt
        try "alpha\nBETA\ngamma\n".write(to: aURL, atomically: true, encoding: .utf8)
        try "created in turn 1\nupdated in turn 3\n".write(to: newURL, atomically: true, encoding: .utf8)
        try FileManager.default.removeItem(at: bURL)

        let rootPath = repoURL.path
        let uriA = URL(fileURLWithPath: aURL.path).absoluteString
        let uriB = URL(fileURLWithPath: bURL.path).absoluteString
        let uriNew = URL(fileURLWithPath: newURL.path).absoluteString

        let sessionID = "sess-1"
        let dbPath = globalStorage.appendingPathComponent("state.vscdb").path
        var db: OpaquePointer?
        #expect(sqlite3_open(dbPath, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        #expect(
            sqlite3_exec(db, "CREATE TABLE cursorDiskKV (key TEXT PRIMARY KEY, value TEXT);", nil, nil, nil)
                == SQLITE_OK)

        let composerData: [String: Any] = [
            "headerLog": ["chunkCount": 1],
            "originalFileStates": [
                uriA: ["contentKey": "ofsContent:a", "isNewlyCreated": false],
                uriB: ["content": "keep me\n", "isNewlyCreated": false],
                uriNew: ["isNewlyCreated": true],
            ],
        ]
        let chunkHeaders: [[String: Any]] = [
            ["bubbleId": "b1", "type": 1],
            ["bubbleId": "a1", "type": 2],
            ["bubbleId": "b-sim", "type": 1, "grouping": ["isSimulatedMsg": true]],
            ["bubbleId": "b2", "type": 1],
            ["bubbleId": "b3", "type": 1],
        ]

        let bubble1: [String: Any] = [
            "type": 1,
            "text": "Update beta and add new.txt",
            "createdAt": "2026-12-03T10:00:00.000Z",
            "checkpointId": "cp1",
        ]
        let bubble2: [String: Any] = [
            "type": 1,
            "text": "Explain what you did",
            "createdAt": "2026-12-03T10:05:00.000Z",
            "checkpointId": "cp2",
        ]
        let bubble3: [String: Any] = [
            "type": 1,
            "text": "Extend new.txt and delete b.txt",
            "createdAt": "2026-12-03T10:10:00.000Z",
            "checkpointId": "cp3",
        ]

        let cp1: [String: Any] = [
            "files": [],
            "nonExistentFiles": [["uri": ["path": newURL.path, "external": uriNew]]],
        ]
        let cp2: [String: Any] = [
            "files": [
                [
                    "uri": ["path": aURL.path, "external": uriA],
                    "originalModelDiffWrtV0": [
                        ["original": ["startLineNumber": 2, "endLineNumberExclusive": 3], "modified": ["BETA"]]
                    ],
                ],
                [
                    "uri": ["path": newURL.path, "external": uriNew],
                    "originalModelDiffWrtV0": [
                        [
                            "original": ["startLineNumber": 1, "endLineNumberExclusive": 2],
                            "modified": ["created in turn 1", ""],
                        ]
                    ],
                ],
            ],
            "nonExistentFiles": [],
        ]

        try insertKV(db, "composerData:\(sessionID)", json: composerData)
        try insertKV(db, "composerConvHeaders:\(sessionID):000000", json: chunkHeaders)
        try insertKV(db, "ofsContent:a", raw: "alpha\nbeta\ngamma\n")
        try insertKV(db, "bubbleId:\(sessionID):b1", json: bubble1)
        try insertKV(db, "bubbleId:\(sessionID):b2", json: bubble2)
        try insertKV(db, "bubbleId:\(sessionID):b3", json: bubble3)
        try insertKV(db, "checkpointId:\(sessionID):cp1", json: cp1)
        try insertKV(db, "checkpointId:\(sessionID):cp2", json: cp2)
        try insertKV(db, "checkpointId:\(sessionID):cp3", json: cp2)

        // 1. Load turns: b2 (0 file changes) and b-sim (simulated) should be omitted.
        let turns = CursorCheckpoints.loadTurns(
            sessionID: sessionID,
            root: rootPath,
            in: cursorDir
        )
        #expect(turns.count == 2)
        #expect(turns[0].id == "b1")
        #expect(turns[0].number == 1)
        #expect(turns[0].headline == "Update beta and add new.txt")
        #expect(turns[0].changedFiles == 2)
        #expect(turns[0].startCheckpointID == "cp1")
        #expect(turns[0].endCheckpointID == "cp2")

        #expect(turns[1].id == "b3")
        #expect(turns[1].number == 2)
        #expect(turns[1].headline == "Extend new.txt and delete b.txt")
        #expect(turns[1].changedFiles == 2)
        #expect(turns[1].startCheckpointID == "cp3")
        #expect(turns[1].endCheckpointID == nil)

        // 2. Diff Turn 1 only via Checkout.changes
        let turn1Changes = try await Checkout.changes(
            in: rootPath,
            shown: .turns(from: "b1", to: "b1"),
            sessionID: sessionID,
            cursorDirectory: cursorDir
        )
        #expect(turn1Changes.base == .checkpoint(sessionID: sessionID, id: "cp1"))
        #expect(turn1Changes.head == .checkpoint(sessionID: sessionID, id: "cp2"))
        #expect(turn1Changes.files.map(\.file.path) == ["a.txt", "new.txt"])
        #expect(turn1Changes.files[0].file.status == "modified")
        #expect(turn1Changes.files[1].file.status == "added")

        // Read file content at checkpoints
        let aBefore = try await Checkout.fileContent(
            in: rootPath, path: "a.txt", side: turn1Changes.base, cursorDirectory: cursorDir)
        let aAfter = try await Checkout.fileContent(
            in: rootPath, path: "a.txt", side: turn1Changes.head, cursorDirectory: cursorDir)
        let newBefore = try await Checkout.fileContent(
            in: rootPath, path: "new.txt", side: turn1Changes.base, cursorDirectory: cursorDir)
        let newAfter = try await Checkout.fileContent(
            in: rootPath, path: "new.txt", side: turn1Changes.head, cursorDirectory: cursorDir)
        #expect(aBefore.text == "alpha\nbeta\ngamma\n")
        #expect(aAfter.text == "alpha\nBETA\ngamma\n")
        #expect(newBefore.text == nil)
        #expect(newAfter.text == "created in turn 1\n")

        // 3. Diff Turn 2 only (cp3 -> live worktree)
        let turn2Changes = try await Checkout.changes(
            in: rootPath,
            shown: .turns(from: "b3", to: "b3"),
            sessionID: sessionID,
            cursorDirectory: cursorDir
        )
        #expect(turn2Changes.base == .checkpoint(sessionID: sessionID, id: "cp3"))
        #expect(turn2Changes.head == .worktree)
        #expect(turn2Changes.files.map(\.file.path) == ["b.txt", "new.txt"])
        #expect(turn2Changes.files[0].file.status == "removed")
        #expect(turn2Changes.files[1].file.status == "modified")

        // 4. Diff full range Turn 1..Turn 2 (cp1 -> live worktree)
        let rangeChanges = try await Checkout.changes(
            in: rootPath,
            shown: .turns(from: "b1", to: "b3"),
            sessionID: sessionID,
            cursorDirectory: cursorDir
        )
        #expect(rangeChanges.base == .checkpoint(sessionID: sessionID, id: "cp1"))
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
                startCheckpointID: "cp1", endCheckpointID: "cp2", changedFiles: 1),
            CursorTurn(
                id: "t2", number: 2, headline: "Same second as push",
                date: fmt.date(from: "2026-12-03T10:05:00Z")!,
                startCheckpointID: "cp2", endCheckpointID: "cp3", changedFiles: 1),
            CursorTurn(
                id: "t3", number: 3, headline: "After push",
                date: fmt.date(from: "2026-12-03T10:06:00Z")!,
                startCheckpointID: "cp3", endCheckpointID: nil, changedFiles: 1),
        ]

        // Never pushed -> all turns are unpushed.
        #expect(
            Checkout.unpushedTurnsStart(
                repoURL.path, turns: turns, upstream: nil,
                hasUnpushedCommits: false, uncommittedCount: 1) == 0)

        // Clean working tree at pushedHead -> 0 unpushed turns.
        #expect(
            Checkout.unpushedTurnsStart(
                repoURL.path, turns: turns, upstream: pushedOid,
                hasUnpushedCommits: false, uncommittedCount: 0) == 3)

        // Local uncommitted work present -> split after pushed commit timestamp.
        #expect(
            Checkout.unpushedTurnsStart(
                repoURL.path, turns: turns, upstream: pushedOid,
                hasUnpushedCommits: false, uncommittedCount: 1) == 2)

        // Local unpushed commits present -> split after pushed commit timestamp.
        #expect(
            Checkout.unpushedTurnsStart(
                repoURL.path, turns: turns, upstream: pushedOid,
                hasUnpushedCommits: true, uncommittedCount: 0) == 2)

        // All turns before pushed commit -> 0 unpushed turns.
        #expect(
            Checkout.unpushedTurnsStart(
                repoURL.path, turns: Array(turns.prefix(2)), upstream: pushedOid,
                hasUnpushedCommits: false, uncommittedCount: 1) == 2)
    }
}

private func insertKV(_ db: OpaquePointer?, _ key: String, json: Any) throws {
    let data = try JSONSerialization.data(withJSONObject: json)
    try insertKV(db, key, raw: String(decoding: data, as: UTF8.self))
}

private func insertKV(_ db: OpaquePointer?, _ key: String, raw: String) throws {
    var stmt: OpaquePointer?
    #expect(
        sqlite3_prepare_v2(db, "INSERT INTO cursorDiskKV (key, value) VALUES (?, ?);", -1, &stmt, nil)
            == SQLITE_OK)
    defer { sqlite3_finalize(stmt) }
    sqlite3_bind_text(stmt, 1, key, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    sqlite3_bind_text(stmt, 2, raw, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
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
