import Foundation
import Testing

@testable import ReviewCore

/// A throwaway repository with a modified file that is partly staged, a deletion, a rename, a binary file,
/// and a new file with a space in its name.
private final class Repository {
    let root: String

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("review-ninja-git-\(UUID().uuidString)")
            .path
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        try git("init", "--quiet", "--initial-branch=main")
        try git("config", "user.email", "test@example.com")
        try git("config", "user.name", "Test")
        try write("kept.txt", "one\ntwo\nthree\n")
        try write("gone.txt", "bye\n")
        try write("moved.txt", "a\nb\nc\nd\ne\nf\n")
        try write("image.bin", Data([0, 1, 2, 3]))
        try git("add", ".")
        try git("commit", "--quiet", "-m", "start")

        try write("kept.txt", "one\n2\nthree\nfour\n")
        try git("rm", "--quiet", "gone.txt")
        try git("mv", "moved.txt", "renamed.txt")
        try write("image.bin", Data([0, 1, 2, 4]))
        try write("with space.txt", "new\n")
        try git("add", "kept.txt", "image.bin")
        // Partly staged: changed again after staging.
        try write("kept.txt", "one\n2\nthree\nfour\nfive\n")
    }

    deinit {
        try? FileManager.default.removeItem(atPath: root)
    }

    @discardableResult
    func git(_ arguments: String...) throws -> String {
        String(decoding: try Checkout.run(root, arguments), as: UTF8.self)
    }

    func write(_ path: String, _ text: String) throws {
        try write(path, Data(text.utf8))
    }

    func write(_ path: String, _ data: Data) throws {
        try data.write(to: URL(fileURLWithPath: root).appendingPathComponent(path))
    }
}

@Suite struct CheckoutTests {
    @Test func readsWhatIsStagedAndWhatIsNot() throws {
        let repo = try Repository()
        let entries = parseStatus(try repo.git("status", "--porcelain=v1", "-z", "--untracked-files=all"))
        let byPath = Dictionary(uniqueKeysWithValues: entries.map { ($0.path, $0) })
        #expect(byPath["kept.txt"].map { [$0.index, $0.worktree] } == ["M", "M"])
        #expect(byPath["renamed.txt"].map { [$0.index, $0.worktree] } == ["R", " "])
        #expect(byPath["moved.txt"] == nil)
        #expect(byPath["with space.txt"].map { [$0.index, $0.worktree] } == ["?", "?"])
        #expect(!isFullyStaged(byPath["kept.txt"]))
        #expect(isFullyStaged(byPath["renamed.txt"]))
        #expect(!isFullyStaged(byPath["with space.txt"]))
    }

    @Test func listsTheBranchWithEachFilesHunks() throws {
        let repo = try Repository()
        let changes = try Checkout.changesNow(in: repo.root, shown: .all)
        let byPath = Dictionary(uniqueKeysWithValues: changes.files.map { ($0.file.path, $0) })
        #expect(changes.branch == "main")
        #expect(changes.baseName == "main")

        let kept = try #require(byPath["kept.txt"])
        #expect(kept.file.status == "modified")
        #expect(kept.file.additions == 3)
        #expect(kept.file.deletions == 1)
        let hunk = ["@@ -1,3 +1,5 @@", " one", "-two", "+2", " three", "+four", "+five"]
        #expect(kept.file.patch == hunk.joined(separator: "\n"))
        #expect(kept.staged && !kept.file.viewed)

        #expect(byPath["gone.txt"]?.file.status == "removed")
        #expect(byPath["gone.txt"]?.file.patch == "@@ -1 +0,0 @@\n-bye")
        #expect(byPath["renamed.txt"]?.file.previousPath == "moved.txt")
        #expect(byPath["renamed.txt"]?.file.status == "renamed")
        #expect(byPath["renamed.txt"]?.file.viewed == true)
        #expect(byPath["image.bin"]?.file.patch == nil)
        #expect(byPath["with space.txt"]?.file.status == "added")
        #expect(byPath["with space.txt"]?.file.additions == 1)
    }

    @Test func listsEverythingNotCommittedWithWhatIsFullyStagedAsReviewed() throws {
        let repo = try Repository()
        let head = try repo.git("rev-parse", "HEAD").trimmingCharacters(in: .whitespacesAndNewlines)
        let changes = try Checkout.changesNow(in: repo.root, shown: .uncommitted)
        #expect(changes.base == .commit(head) && changes.head == .worktree)
        let viewed = Dictionary(uniqueKeysWithValues: changes.files.map { ($0.file.path, $0.file.viewed) })
        #expect(
            viewed == [
                "kept.txt": false, "gone.txt": true, "renamed.txt": true, "image.bin": true, "with space.txt": false,
            ])
        let patch = try #require(changes.files.first { $0.file.path == "kept.txt" }?.file.patch)
        #expect(patch.hasPrefix("@@ -1,3 +1,5 @@"))
        #expect(patch.hasSuffix("+four\n+five"))
    }

    @Test func listsTheBranchsCommitsThenWhatIsStagedAndWhatIsNot() throws {
        let repo = try Repository()
        let oid = { try repo.git("rev-parse", "HEAD").trimmingCharacters(in: .whitespacesAndNewlines) }
        let start = try oid()
        try repo.git("switch", "--quiet", "-c", "feature")
        try repo.git("commit", "--quiet", "-m", "Staged work")
        let work = try oid()
        let paths = { (shown: SessionShown) in
            Set(try Checkout.changesNow(in: repo.root, shown: shown).files.map(\.file.path))
        }

        let all = try Checkout.changesNow(in: repo.root, shown: .all)
        #expect(all.baseOid == start)
        #expect(all.commits.map(\.headline) == ["Staged work", "Staged changes", "Unstaged changes"])
        #expect(all.commits.first?.parentOid == start)
        #expect(all.commits.first?.author?.login == "Test")
        #expect(all.commits[1].parentOid == work)
        #expect(all.commitCount == 3)
        #expect(all.base == .commit(start) && all.head == .worktree)

        let committed: Set = ["kept.txt", "gone.txt", "renamed.txt", "image.bin"]
        let one = try Checkout.changesNow(in: repo.root, shown: .commits(from: work, to: work))
        #expect(one.base == .commit(start) && one.head == .commit(work))
        #expect(Set(one.files.map(\.file.path)) == committed)
        #expect(try paths(.commits(from: String(work.prefix(7)), to: PullCommit.staged)) == committed)
        #expect(try paths(.commits(from: PullCommit.staged, to: PullCommit.staged)).isEmpty)
        let unstaged = try paths(.commits(from: PullCommit.unstaged, to: PullCommit.unstaged))
        #expect(unstaged == ["kept.txt", "with space.txt"])
        #expect(throws: GitError.self) {
            try Checkout.changesNow(in: repo.root, shown: .commits(from: PullCommit.unstaged, to: PullCommit.staged))
        }
        #expect(throws: GitError.self) {
            try Checkout.changesNow(in: repo.root, shown: .commits(from: "--output=x", to: work))
        }
    }

    @Test func readsCommitsOldestFirstKeepingAMergesFirstParent() {
        let output = "b2\0a1 c3\0Merge c\0Ada\0200\u{1e}\na1\0\0start\0Ada\0100\u{1e}\n"
        let commits = parseLog(output)
        #expect(commits.map(\.oid) == ["a1", "b2"])
        #expect(commits.map(\.parentOid) == [nil, "a1"])
        #expect(commits.first?.date == Date(timeIntervalSince1970: 100))
        #expect(commits.first?.author?.login == "Ada")
    }

    @Test func readsEachSideOfAFile() throws {
        let repo = try Repository()
        let head = try repo.git("rev-parse", "HEAD").trimmingCharacters(in: .whitespacesAndNewlines)
        let read = { (path: String, side: FileSide) in
            try Checkout.fileContentNow(in: repo.root, path: path, side: side)
        }
        #expect(try read("kept.txt", .worktree).text == "one\n2\nthree\nfour\nfive\n")
        #expect(try read("kept.txt", .index).text == "one\n2\nthree\nfour\n")
        #expect(try read("kept.txt", .commit(head)).text == "one\ntwo\nthree\n")
        #expect(try read("image.bin", .worktree).reason == .binary)
        #expect(try read("../outside", .worktree).reason == .missing)
    }

    @Test func stagesAndUnstages() throws {
        let repo = try Repository()
        try Checkout.stageNow(in: repo.root, paths: ["kept.txt", "with space.txt"], staged: true)
        let unstaged = { try Checkout.changesNow(in: repo.root, shown: .uncommitted).files.filter { !$0.file.viewed } }
        #expect(try unstaged().isEmpty)
        try Checkout.stageNow(in: repo.root, paths: ["with space.txt"], staged: false)
        #expect(try unstaged().map(\.file.path) == ["with space.txt"])
    }

    @Test func saysWhenTheFolderIsGone() {
        #expect(throws: GitError.self) { try Checkout.changesNow(in: "/nonexistent/review-ninja", shown: .all) }
    }

    @Test func keepsAChangedLineThatBeginsLikeAFileHeader() {
        let output = [
            "diff --git a/x b/x", "index 1..2 100644", "--- a/x", "+++ b/x", "@@ -1 +1 @@", "-diff --git a/y b/y",
            "+same", "",
        ].joined(separator: "\n")
        let expected = PatchSection(status: "modified", patch: "@@ -1 +1 @@\n-diff --git a/y b/y\n+same")
        #expect(splitPatch(output) == [expected])
    }

    @Test func givesFilesWithConflictsNoHunksToRead() {
        #expect(
            splitPatch("diff --cc x\nindex 1,2..3\n@@@ -1,1 -1,1 +1,1 @@@\n- a\n -b\n++c\n") == [
                PatchSection(status: "modified", patch: nil)
            ])
    }

    @Test func keepsCarriageReturnsInHunks() {
        let output = "diff --git a/x b/x\n--- a/x\n+++ b/x\n@@ -1 +1 @@\n-a\r\n+b\r\n"
        #expect(splitPatch(output).first?.patch == "@@ -1 +1 @@\n-a\r\n+b\r")
    }

    @Test func countsALastLineWithOrWithoutItsNewline() {
        #expect(countLines(Data()) == 0)
        #expect(countLines(Data("a".utf8)) == 1)
        #expect(countLines(Data("a\n".utf8)) == 1)
        #expect(countLines(Data("a\nb".utf8)) == 2)
    }

    @Test func allowsOnlyPathsInsideTheCheckout() {
        #expect(isSafePath("src/app.ts"))
        #expect(isSafePath("with space.txt"))
        #expect(!isSafePath("../outside"))
        #expect(!isSafePath("a/../../b"))
        #expect(!isSafePath("/etc/passwd"))
        #expect(!isSafePath("C:\\x"))
        #expect(!isSafePath(""))
    }

    @Test func tellsACheckoutOfAPullRequestsBranch() throws {
        let repo = try Repository()
        try repo.git("remote", "add", "origin", "git@github.com:Octo/Widgets.git")
        #expect(Checkout.isCheckoutNow(repo.root, of: ["octo/widgets"], on: "main"))
        #expect(!Checkout.isCheckoutNow(repo.root, of: ["octo/widgets"], on: "feature"))
        #expect(!Checkout.isCheckoutNow(repo.root, of: ["someone/widgets"], on: "main"))
        #expect(githubRepo(ofRemote: "https://github.com/octo/widgets/") == "octo/widgets")
        #expect(githubRepo(ofRemote: "https://gitlab.com/octo/widgets.git") == nil)
    }

    @Test func standsInForASessionWithARefNoPullRequestHas() {
        #expect(PullRef.session("abc").sessionID == "abc")
        #expect(PullRef(owner: "octo", repo: "abc", number: 1).sessionID == nil)
    }

    @Test func tracksUnpushedCommitsAndStagedUnstagedCounts() throws {
        let remote = try Repository()
        let bare = remote.root + ".bare"
        try remote.git("init", "--bare", "--quiet", bare)
        defer { try? FileManager.default.removeItem(atPath: bare) }

        let repo = try Repository()
        try repo.git("remote", "add", "origin", bare)
        try repo.write("base.txt", "base\n")
        try repo.git("add", ".")
        try repo.git("commit", "--quiet", "-m", "Base commit")
        try repo.git("push", "--quiet", "-u", "origin", "main")

        try repo.git("checkout", "--quiet", "-b", "feature")
        try repo.write("a.txt", "one\n")
        try repo.git("add", "a.txt")
        try repo.git("commit", "--quiet", "-m", "First commit")

        // Never pushed yet: all branch commits are unpushed.
        var changes = try Checkout.changesNow(in: repo.root, shown: .all)
        #expect(changes.unpushedFrom == 0)
        #expect(changes.uncommittedCount == 0)
        #expect(changes.stagedCount == 0)
        #expect(changes.unstagedCount == 0)

        // Push the first commit, then add a second local commit + staged & unstaged edits.
        try repo.git("push", "--quiet", "-u", "origin", "feature")
        try repo.write("b.txt", "two\n")
        try repo.git("add", "b.txt")
        try repo.git("commit", "--quiet", "-m", "Second unpushed commit")

        try repo.write("staged.txt", "staged\n")
        try repo.git("add", "staged.txt")
        try repo.write("unstaged.txt", "unstaged\n")
        try repo.write("both.txt", "v1\n")
        try repo.git("add", "both.txt")
        try repo.write("both.txt", "v2\n")

        changes = try Checkout.changesNow(in: repo.root, shown: .all)
        #expect(changes.unpushedFrom == 1)
        #expect(changes.stagedCount == 2)
        #expect(changes.unstagedCount == 2)
        #expect(changes.uncommittedCount == 3)
        let localByPath = Dictionary(uniqueKeysWithValues: changes.files.map { ($0.file.path, $0.local) })
        #expect(localByPath["a.txt"] == Optional<LocalChangeKind>.none)
        #expect(localByPath["b.txt"] == .unpushed)
        #expect(localByPath["staged.txt"] == .uncommitted)
        #expect(localByPath["unstaged.txt"] == .uncommitted)
        #expect(localByPath["both.txt"] == .uncommitted)

        // Push the second commit: no commits left unpushed, only uncommitted files remain local.
        let firstOid = changes.commits[0].oid
        try repo.git("push", "--quiet", "origin", "feature")
        changes = try Checkout.changesNow(in: repo.root, shown: .all)
        #expect(changes.unpushedFrom == nil)
        let afterPush = Dictionary(uniqueKeysWithValues: changes.files.map { ($0.file.path, $0.local) })
        #expect(afterPush["a.txt"] == Optional<LocalChangeKind>.none)
        #expect(afterPush["b.txt"] == Optional<LocalChangeKind>.none)
        #expect(afterPush["staged.txt"] == .uncommitted)
        #expect(afterPush["unstaged.txt"] == .uncommitted)
        #expect(afterPush["both.txt"] == .uncommitted)

        // Passing an explicit pushedHead overrides upstream when computing unpushed files (e.g. a PR's headOid).
        let withExplicitPushed = try Checkout.changesNow(in: repo.root, shown: .all, pushedHead: firstOid)
        let explicitLocal = Dictionary(uniqueKeysWithValues: withExplicitPushed.files.map { ($0.file.path, $0.local) })
        #expect(withExplicitPushed.unpushedFrom == 1)
        #expect(explicitLocal["a.txt"] == Optional<LocalChangeKind>.none)
        #expect(explicitLocal["b.txt"] == .unpushed)
        #expect(explicitLocal["staged.txt"] == .uncommitted)
    }
}
