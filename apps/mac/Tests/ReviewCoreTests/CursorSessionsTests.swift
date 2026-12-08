import Foundation
import Testing

@testable import ReviewCore

@Suite struct CursorSessionsTests {
    let cursorWorktree = "/Users/me/.cursor/worktrees/regbase-research/jiu2"
    let grokWorktree = "/Users/me/.grok/build-desktop/worktrees/regbase-research-2/36a58e"

    @Test func readsPinnedNonArchivedSessionMeta() throws {
        let meta = SessionMeta(
            sessionId: "s1",
            title: "Global law tracking",
            isArchived: false,
            pinnedAtMs: 1_796_675_073_413,
            updatedAtMs: 1_795_564_800_000,
            createdAtMs: 1_795_560_000_000,
            workspacePaths: [grokWorktree]
        )
        let session = try #require(readSession(fallbackID: "fallback", meta: meta))
        #expect(session.id == "s1")
        #expect(session.name == "Global law tracking")
        #expect(session.folder == grokWorktree)
        #expect(session.project == "regbase-research-2")
        #expect(session.branch == nil)
        #expect(session.updatedAt == Date(timeIntervalSince1970: 1_795_564_800))
    }

    @Test func leavesOutArchivedAndUnpinnedSessions() {
        let archived = SessionMeta(
            sessionId: "s1", title: "Old", isArchived: true, pinnedAtMs: 1000, updatedAtMs: 2000)
        #expect(readSession(fallbackID: "s1", meta: archived) == nil)

        let unpinned = SessionMeta(
            sessionId: "s2", title: "Unpinned", isArchived: false, pinnedAtMs: nil, updatedAtMs: 2000)
        #expect(readSession(fallbackID: "s2", meta: unpinned) == nil)
    }

    @Test func fallsBackToNewAgentAndCreatedAtWhenOptionalFieldsMissing() throws {
        let meta = SessionMeta(
            sessionId: nil, title: "   ", isArchived: false, pinnedAtMs: 1000,
            updatedAtMs: nil, createdAtMs: 1_795_564_800_000, workspacePaths: [])
        let session = try #require(readSession(fallbackID: "dir-id", meta: meta))
        #expect(session.id == "dir-id")
        #expect(session.name == "New Agent")
        #expect(session.folder == nil)
        #expect(session.updatedAt == Date(timeIntervalSince1970: 1_795_564_800))
    }

    @Test func namesGrokBuildAndCursorWorktreesForTheRepositoryTheyCameFrom() {
        #expect(projectOf(cursorWorktree) == "regbase-research")
        #expect(projectOf(grokWorktree) == "regbase-research-2")
        #expect(projectOf("/Users/me/code/regbase-research") == "regbase-research")
        #expect(projectOf("/Users/me/.cursor/review-ninja-2") == "review-ninja-2")
    }

    @Test func readsPinnedSessionsFromGrokBuildDirectory() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("grok-build-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let sessionsDir = directory.appendingPathComponent("sessions", isDirectory: true)

        func writeMeta(_ id: String, _ json: String) throws {
            let dir = sessionsDir.appendingPathComponent(id, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try json.write(to: dir.appendingPathComponent("meta.json"), atomically: true, encoding: .utf8)
        }

        try writeMeta(
            "old",
            #"{"schemaVersion":1,"sessionId":"old","title":"Old","isArchived":false,"pinnedAtMs":100,"updatedAtMs":1000}"#
        )
        try writeMeta(
            "new",
            #"{"schemaVersion":1,"sessionId":"new","title":"New","isArchived":false,"pinnedAtMs":200,"updatedAtMs":3000,"workspacePaths":["/w/app"]}"#
        )
        try writeMeta(
            "untitled",
            #"{"schemaVersion":1,"sessionId":"untitled","isArchived":false,"pinnedAtMs":150,"updatedAtMs":2000}"#
        )
        try writeMeta(
            "archived",
            #"{"schemaVersion":1,"sessionId":"archived","title":"Archived","isArchived":true,"pinnedAtMs":300,"updatedAtMs":4000}"#
        )
        try writeMeta(
            "unpinned",
            #"{"schemaVersion":1,"sessionId":"unpinned","title":"Unpinned","isArchived":false,"updatedAtMs":5000}"#
        )

        #expect(CursorStore.hasLocalDatabase(in: directory))
        let sessions = CursorStore.pinnedSessions(in: directory)
        #expect(sessions.map(\.name) == ["New", "New Agent", "Old"])
        #expect(sessions.first?.folder == "/w/app")
        #expect(sessions.first?.project == "app")
    }

    @Test func hasNoPinsWithoutGrokBuild() {
        let missing = URL(fileURLWithPath: "/nonexistent/grok-build")
        #expect(!CursorStore.hasLocalDatabase(in: missing))
        #expect(CursorStore.pinnedSessions(in: missing).isEmpty)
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
