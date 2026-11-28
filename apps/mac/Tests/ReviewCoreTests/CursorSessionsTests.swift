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

    @Test func matchesSessionsAgainstOpenPullRequestsAndFiltersInDevelopment() {
        let openPR = PullSummary(
            id: "pr1", ref: PullRef(owner: "acme", repo: "web", number: 10), title: "Feature",
            url: nil, state: .open, isDraft: false, author: nil, createdAt: .distantPast, updatedAt: .distantPast,
            reviewDecision: nil, checkState: nil, headRefName: "feat/one")
        let mergedPR = PullSummary(
            id: "pr2", ref: PullRef(owner: "acme", repo: "web", number: 11), title: "Merged",
            url: nil, state: .merged, isDraft: false, author: nil, createdAt: .distantPast, updatedAt: .distantPast,
            reviewDecision: nil, checkState: nil, headRefName: "feat/merged")

        let matchedByRemote = CursorSession(
            id: "s1", name: "Worktree", project: "default", branch: "feat/one", repos: ["acme/web"])
        let matchedByProject = CursorSession(id: "s2", name: "Project", project: "web", branch: "feat/one")
        let onMergedBranch = CursorSession(
            id: "s3", name: "Merged", project: "web", branch: "feat/merged", repos: ["acme/web"])
        let localOnly = CursorSession(id: "s4", name: "WIP", project: "web", branch: "main", repos: ["acme/web"])

        #expect(matchedByRemote.matches(openPR))
        #expect(matchedByProject.matches(openPR))
        #expect(!onMergedBranch.matches(mergedPR))
        #expect(!localOnly.matches(openPR))
        #expect(session(for: openPR, in: [localOnly, matchedByRemote])?.id == "s1")
        #expect(
            sessionsWithoutPull([matchedByRemote, onMergedBranch, localOnly], pulls: [openPR, mergedPR]).map(\.id)
                == ["s3", "s4"])
    }

    @Test func readsBranchAndGithubRemotesFromGitWorktreeMetadata() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("git-meta-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let mainGit = root.appendingPathComponent("repo/.git")
        let wtGit = mainGit.appendingPathComponent("worktrees/wt1")
        let worktree = root.appendingPathComponent("wt")
        try FileManager.default.createDirectory(at: wtGit, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: worktree, withIntermediateDirectories: true)
        try """
        [core]
          bare = false
        [remote "origin"]
          url = git@github.com:RegBase/RegBase-Research.git
        """.write(to: mainGit.appendingPathComponent("config"), atomically: true, encoding: .utf8)
        try "../..".write(to: wtGit.appendingPathComponent("commondir"), atomically: true, encoding: .utf8)
        try "ref: refs/heads/cursor/feat\n".write(
            to: wtGit.appendingPathComponent("HEAD"), atomically: true, encoding: .utf8)
        try "gitdir: \(wtGit.path)\n".write(
            to: worktree.appendingPathComponent(".git"), atomically: true, encoding: .utf8)

        let meta = gitMetadata(in: worktree.path)
        #expect(meta.branch == "cursor/feat")
        #expect(meta.repos == ["regbase/regbase-research"])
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
