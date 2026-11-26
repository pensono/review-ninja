import Foundation
import SQLite3
import Testing

@testable import ReviewCore

private func row(_ header: String, archived: Bool = false) -> HeaderRow {
    HeaderRow(id: "s1", archived: archived, updatedAt: 1_795_564_800_000, value: header)
}

@Suite struct CursorSessionsTests {
    let worktree = "/Users/me/.cursor/worktrees/regbase-research/jiu2"

    @Test func takesTheFolderAndLatestBranchFromWhereTheAgentWorks() throws {
        let header = """
            {"name": "Global law tracking", "workspaceIdentifier": {"uri": {"fsPath": "\(worktree)"}},
             "trackedGitRepos": [
               {"repoPath": "\(worktree)/.pr-1", "branches": [{"branchName": "elsewhere", "lastInteractionAt": 9}]},
               {"repoPath": "\(worktree)", "branches": [
                 {"branchName": "cursor/new", "lastInteractionAt": 5},
                 {"branchName": "cursor/old", "lastInteractionAt": 2}]}]}
            """
        let session = try #require(readSession(id: "s1", row: row(header)) { nil })
        #expect(session.name == "Global law tracking")
        #expect(session.folder == worktree)
        #expect(session.project == "regbase-research")
        #expect(session.branch == "cursor/new")
        #expect(session.updatedAt == Date(timeIntervalSince1970: 1_795_564_800))
    }

    @Test func leavesOutArchivedSessions() {
        #expect(readSession(id: "s1", row: row(#"{"name": "Old"}"#, archived: true)) { nil } == nil)
    }

    @Test func namesADraftByItsPromptAndACloudAgentItKnowsNothingAbout() {
        let draft = readSession(id: "s1", row: row("{}")) { "Let's combine the clients" }
        #expect(draft?.name == "Let's combine the clients")
        let cloud = readSession(id: "bc-1", row: nil) { nil }
        #expect(cloud?.name == "Cloud agent")
        #expect(cloud?.folder == nil && cloud?.updatedAt == nil)
    }

    @Test func titlesADraftByTheFirstLineOfItsPrompt() {
        #expect(draftTitle(#"{"text": "\n  First line  \nSecond"}"#) == "First line")
        #expect(draftTitle(#"{"text": "\#(String(repeating: "x", count: 100))"}"#)?.count == 80)
        #expect(draftTitle(#"{"text": ""}"#) == nil)
        #expect(draftTitle("not json") == nil)
    }

    @Test func keepsThePinnedIdsInOrder() {
        #expect(parsePins(#"["a", 3, "bc-b"]"#) == ["a", "bc-b"])
        #expect(parsePins(nil) == [])
        #expect(parsePins("{") == [])
    }

    @Test func namesACursorWorktreeForTheRepositoryItCameFrom() {
        #expect(projectOf(worktree) == "regbase-research")
        #expect(projectOf("/Users/me/code/regbase-research") == "regbase-research")
        #expect(projectOf("/Users/me/.cursor/review-ninja-2") == "review-ninja-2")
    }

    @Test func readsPinsFromCursorsDatabases() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("cursor-user-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(
            at: directory.appendingPathComponent("workspaceStorage/empty-window"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: directory.appendingPathComponent("globalStorage"), withIntermediateDirectories: true)
        try execute(
            directory.appendingPathComponent("workspaceStorage/empty-window/state.vscdb").path,
            """
            CREATE TABLE ItemTable (key TEXT UNIQUE ON CONFLICT REPLACE, value BLOB);
            INSERT INTO ItemTable VALUES ('cursor/pinnedComposers', '["old", "draft", "gone", "bc-1", "new"]');
            """)
        try execute(
            directory.appendingPathComponent("globalStorage/state.vscdb").path,
            """
            CREATE TABLE composerHeaders (composerId TEXT, isArchived INTEGER, lastUpdatedAt INTEGER, value TEXT);
            INSERT INTO composerHeaders VALUES ('old', 0, 1000, '{"name": "Old"}');
            INSERT INTO composerHeaders VALUES ('new', 0, 3000, '{"name": "New", "workspaceIdentifier": {"uri": {"fsPath": "/w/app"}}}');
            INSERT INTO composerHeaders VALUES ('draft', 0, 2000, '{}');
            INSERT INTO composerHeaders VALUES ('gone', 1, 4000, '{"name": "Archived"}');
            CREATE TABLE cursorDiskKV (key TEXT UNIQUE ON CONFLICT REPLACE, value BLOB);
            INSERT INTO cursorDiskKV VALUES ('composerData:draft', '{"text": "Fix the build"}');
            """)
        let sessions = CursorStore.pinnedSessions(in: directory)
        #expect(sessions.map(\.name) == ["New", "Fix the build", "Old", "Cloud agent"])
        #expect(sessions.first?.folder == "/w/app")
        #expect(sessions.first?.project == "app")
    }

    @Test func hasNoPinsWithoutCursor() {
        #expect(CursorStore.pinnedSessions(in: URL(fileURLWithPath: "/nonexistent/cursor")).isEmpty)
    }
}

private func execute(_ path: String, _ sql: String) throws {
    var db: OpaquePointer?
    guard sqlite3_open(path, &db) == SQLITE_OK else { throw GitError(message: "could not create \(path)") }
    defer { sqlite3_close(db) }
    guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
        throw GitError(message: String(cString: sqlite3_errmsg(db)))
    }
}
