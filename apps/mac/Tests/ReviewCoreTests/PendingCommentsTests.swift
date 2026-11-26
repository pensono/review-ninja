import Foundation
import Testing

@testable import ReviewCore

private func comment(_ id: String, pending: Bool = true, author: String = "me") -> ReviewComment {
    ReviewComment(id: id, author: Actor(login: author, avatarURL: nil), body: id, isPending: pending)
}

@Suite struct PendingCommentsTests {
    @Test func keepsOnlyPendingCommentsInTreeOrderThenByLine() {
        let items = pendingComments(
            [
                ReviewThread(id: "t1", path: "b.swift", line: 20, comments: [comment("b20")]),
                ReviewThread(id: "t2", path: "a.swift", line: 5, comments: [comment("published", pending: false)]),
                ReviewThread(id: "t3", path: "b.swift", line: 3, comments: [comment("b3")]),
                ReviewThread(id: "t4", path: "b.swift", line: nil, isFileLevel: true, comments: [comment("bfile")]),
                ReviewThread(id: "t5", path: "z.swift", line: 1, comments: [comment("z1")]),
                ReviewThread(id: "t6", path: "c.swift", line: 1, comments: [comment("c1")]),
            ],
            order: ["c.swift", "b.swift", "a.swift"])
        #expect(items.map(\.comment.id) == ["c1", "bfile", "b3", "b20", "z1"])
    }

    @Test func namesWhoAReplyAnswers() {
        let items = pendingComments(
            [
                ReviewThread(
                    id: "t1", path: "a.swift", line: 1,
                    comments: [comment("theirs", pending: false, author: "alice"), comment("mine")]),
                ReviewThread(id: "t2", path: "a.swift", line: 2, comments: [comment("new")]),
            ],
            order: ["a.swift"])
        #expect(items.map(\.replyTo) == ["alice", nil])
    }

    @Test func describesWhereAThreadSits() {
        #expect(threadPlace(ReviewThread(id: "t", path: "a", line: 4)) == "Line 4")
        #expect(threadPlace(ReviewThread(id: "t", path: "a", line: 9, startLine: 4)) == "Lines 4–9")
        #expect(threadPlace(ReviewThread(id: "t", path: "a", line: nil, isFileLevel: true)) == "File")
        #expect(threadPlace(ReviewThread(id: "t", path: "a", line: nil)) == "Outdated")
    }

    @Test func groupsThreadsByReviewerAndCommitLatestFirstOpenBeforeResolved() {
        func thread(
            _ id: String, _ path: String, _ line: Int, by author: String, of oid: String, day: Double,
            resolved: Bool = false
        ) -> ReviewThread {
            ReviewThread(
                id: id, path: path, line: line, isResolved: resolved,
                comments: [comment(id, pending: false, author: author)], reviewedOid: oid,
                reviewedAt: Date(timeIntervalSince1970: day * 86400))
        }
        let passes = threadsByPass(
            [
                thread("a-old-1", "b.swift", 9, by: "alice", of: "c1", day: 1),
                thread("bob", "a.swift", 1, by: "bob", of: "c1", day: 2),
                thread("a-done", "a.swift", 2, by: "alice", of: "c2", day: 3, resolved: true),
                thread("a-new-b", "b.swift", 5, by: "alice", of: "c2", day: 3),
                thread("a-new-a", "a.swift", 7, by: "alice", of: "c2", day: 4),
                thread("a-old-2", "a.swift", 3, by: "alice", of: "c1", day: 1),
            ],
            order: ["a.swift", "b.swift"])
        #expect(passes.map(\.id) == ["alice@c2", "bob@c1", "alice@c1"])
        #expect(passes.map(\.at) == [4, 2, 1].map { Date(timeIntervalSince1970: $0 * 86400) })
        #expect(
            passes.map { $0.threads.map(\.id) } == [["a-new-a", "a-new-b", "a-done"], ["bob"], ["a-old-2", "a-old-1"]])
    }
}
