import Foundation
import Testing

@testable import ReviewCore

private let commits = ["a", "b", "c", "d"].enumerated().map { index, name in
    PullCommit(
        oid: "\(name)-oid", shortOid: name, headline: "Commit \(name)", date: Date(timeIntervalSince1970: Double(index)),
        parentOid: index == 0 ? "base-oid" : "\(["a", "b", "c"][index - 1])-oid")
}

@Suite struct CommitsTests {
    @Test func spansEveryCommitGivenInOrder() {
        #expect(rangeOf(commits, oids: ["c-oid", "b-oid"]) == CommitRange(from: 1, to: 2))
        #expect(rangeOf(commits, oids: ["d-oid", "missing", "a-oid"]) == CommitRange(from: 0, to: 3))
        #expect(rangeOf(commits, oids: ["missing"]) == nil)
    }

    @Test func diffsFromTheCommitBeforeTheFirst() {
        #expect(rangeRevision(commits, CommitRange(from: 1, to: 2)) == Revision(base: "a-oid", head: "c-oid"))
        #expect(rangeRevision(commits, CommitRange(from: 0, to: 0)) == Revision(base: "base-oid", head: "a-oid"))
    }

    @Test func hasNoRevisionWithoutAParent() {
        var root = commits
        root[0].parentOid = nil
        #expect(rangeRevision(root, CommitRange(from: 0, to: 1)) == nil)
        #expect(rangeRevision(commits, CommitRange(from: 2, to: 4)) == nil)
    }

    @Test func labelsOneCommitByItsHeadline() {
        #expect(rangeLabel(commits, CommitRange(from: 2, to: 2)) == "Commit c")
        #expect(rangeLabel(commits, CommitRange(from: 3, to: 1)) == "3 commits")
    }

    @Test func labelsWhatIsStagedAndWhatIsNotInASessionsRun() {
        let local = [PullCommit.staged, PullCommit.unstaged].map { oid in
            PullCommit(oid: oid, shortOid: oid, headline: "\(oid) changes", date: .distantPast, parentOid: nil)
        }
        let session = commits + local
        #expect(rangeLabel(session, CommitRange(from: 3, to: 5)) == "1 commit, staged and unstaged changes")
        #expect(rangeLabel(session, CommitRange(from: 4, to: 5)) == "Staged and unstaged changes")
        #expect(rangeLabel(session, CommitRange(from: 2, to: 4)) == "2 commits, staged changes")
    }

    @Test func treatsEveryCommitAsTheWholePullRequest() {
        #expect(narrowed(CommitRange(from: 0, to: 3), commits: commits, total: 4) == nil)
        #expect(narrowed(CommitRange(from: 0, to: 3), commits: commits, total: 9) == CommitRange(from: 0, to: 3))
        #expect(narrowed(CommitRange(from: 1, to: 3), commits: commits, total: 4) == CommitRange(from: 1, to: 3))
        #expect(narrowed(nil, commits: commits, total: 4) == nil)
    }

    @Test func listsWhatACheckoutHasOnTopOfThePullRequest() {
        func local(_ oid: String, after parent: String) -> PullCommit {
            PullCommit(oid: oid, shortOid: oid, headline: oid, date: .distantPast, parentOid: parent)
        }
        let unstaged = local(PullCommit.unstaged, after: PullCommit.staged)
        let atHead = [local(PullCommit.staged, after: "d-oid"), unstaged]
        #expect(pendingCommits(head: "d-oid", local: commits + atHead) == atHead)
        #expect(pendingCommits(head: "d-oid", local: atHead) == atHead)

        let unpushed = local("e-oid", after: "d-oid")
        let ahead = [unpushed, local(PullCommit.staged, after: "e-oid"), unstaged]
        #expect(pendingCommits(head: "d-oid", local: commits + ahead) == ahead)
        #expect(pendingCommits(head: "e-oid", local: commits + atHead) == nil)
        #expect(pendingCommits(head: "d-oid", local: []) == nil)
    }

    @Test func findsWhatWasPushedAfterAReview() {
        #expect(pushedSince(commits, reviewed: "b-oid") == .commits(CommitRange(from: 2, to: 3)))
        #expect(pushedSince(commits, reviewed: "d-oid") == .nothing)
        #expect(pushedSince(commits, reviewed: "force-pushed-away") == .unknown)
    }
}
