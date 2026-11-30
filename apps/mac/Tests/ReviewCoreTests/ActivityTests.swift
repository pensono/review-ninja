import Foundation
import Testing

@testable import ReviewCore

private let ann = Actor(login: "ann")
private let bob = Actor(login: "bob")

private func comment(_ id: String, at hours: Double, automated: Bool = false, hidden: String? = nil) -> ActivityEntry {
    ActivityEntry(
        id: id, author: bob, date: Date(timeIntervalSince1970: hours * 3600), kind: .comment, body: "Looks good",
        isAutomated: automated, hiddenReason: hidden)
}

private func commit(_ id: String, at hours: Double, by author: Actor = ann) -> TimelineCommit {
    TimelineCommit(
        id: id, author: author,
        commit: PushedCommit(
            oid: "\(id)-oid", shortOid: id, headline: "Commit \(id)", date: Date(timeIntervalSince1970: hours * 3600)))
}

private func pushed(_ entry: ActivityEntry) -> [String] {
    if case .push(let commits) = entry.kind { commits.map(\.shortOid) } else { [] }
}

@Suite struct ActivityTests {
    @Test func gathersCommitsWithNothingBetweenIntoOnePush() {
        let activity = buildActivity(
            [comment("c1", at: 12)], commits: [commit("a", at: 10), commit("b", at: 11), commit("d", at: 13)])
        #expect(activity.map(\.id) == ["a", "c1", "d"])
        #expect(pushed(activity[0]) == ["a", "b"])
        #expect(activity[0].date == Date(timeIntervalSince1970: 11 * 3600))
        #expect(pushed(activity[2]) == ["d"])
    }

    @Test func startsANewPushWhenTheAuthorChanges() {
        let activity = buildActivity([], commits: [commit("a", at: 10), commit("b", at: 11, by: bob)])
        #expect(activity.map(\.author?.login) == ["ann", "bob"])
    }

    @Test func groupsConsecutiveBodylessInlineReviewsByOneAuthor() {
        func inlineReview(
            _ id: String, at hours: Double, by author: Actor = bob, state: ReviewState = .commented, body: String = ""
        ) -> ActivityEntry {
            let item = InlineComment(
                threadID: "t-\(id)", path: "a.swift", line: 1, replyTo: "codex",
                comment: ReviewComment(id: "c-\(id)", author: author, body: "fixed", createdAt: .distantPast))
            return ActivityEntry(
                id: id, author: author, date: Date(timeIntervalSince1970: hours * 3600),
                kind: .review(state, inlineComments: 1, inline: [item]), body: body)
        }
        let activity = buildActivity(
            [
                inlineReview("r1", at: 10),
                inlineReview("r2", at: 11),
                inlineReview("r3", at: 13),
                inlineReview("r4", at: 14, body: "Summary"),
                inlineReview("r5", at: 15, state: .approved),
            ],
            commits: [commit("p1", at: 12)])
        #expect(activity.map(\.id) == ["r1", "p1", "r3", "r4", "r5"])
        if case .review(.commented, let count, let inline) = activity[0].kind {
            #expect(count == 2)
            #expect(inline.map(\.comment.id) == ["c-r1", "c-r2"])
        } else {
            Issue.record("Expected grouped review")
        }
    }

    @Test func leavesOutSummarizedPostsUnlessTheyAreReviewsWithInlineComments() {
        func review(_ id: String, inlineComments: Int) -> ActivityEntry {
            var entry = comment(id, at: 0)
            entry.kind = .review(.commented, inlineComments: inlineComments, inline: [])
            return entry
        }
        let entries = [
            comment("status", at: 0), review("receipt", inlineComments: 0), review("findings", inlineComments: 2),
            comment("person", at: 0),
        ]
        let kept = withoutStatusReports(entries, handled: ["status", "receipt", "findings"])
        #expect(kept.map(\.id) == ["findings", "person"])
    }

    @Test func collapsesPushesAutomatedAndHiddenPostsButNotPeoplesPosts() {
        let push = buildActivity([], commits: [commit("a", at: 0)])[0]
        #expect(push.collapsedByDefault)
        #expect(comment("c", at: 0, automated: true).collapsedByDefault)
        #expect(comment("c", at: 0, hidden: "outdated").collapsedByDefault)
        #expect(!comment("c", at: 0).collapsedByDefault)
    }

    @Test func putsGitHubsHiddenReasonInWords() {
        #expect(hiddenReason(isMinimized: true, reason: "OFF_TOPIC") == "off topic")
        #expect(hiddenReason(isMinimized: true, reason: nil) == "")
        #expect(hiddenReason(isMinimized: false, reason: "OUTDATED") == nil)
    }

    @Test func placesOpenedEventBeforeInitialCommitsAndSplitsCommitsAcrossLifecycleEvents() {
        let opened = ActivityEntry(
            id: "opened:1", author: ann, date: Date(timeIntervalSince1970: 10 * 3600), kind: .opened(draft: true))
        let renamed = ActivityEntry(
            id: "rename:1", author: ann, date: Date(timeIntervalSince1970: 11.5 * 3600),
            kind: .renamed(from: "Old", to: "New"))
        let ready = ActivityEntry(
            id: "ready:1", author: ann, date: Date(timeIntervalSince1970: 13 * 3600), kind: .readyForReview)
        let merged = ActivityEntry(
            id: "merged:1", author: bob, date: Date(timeIntervalSince1970: 15 * 3600),
            kind: .merged(commit: "abc1234", target: "main"))

        let activity = buildActivity(
            [merged, ready, opened, renamed],
            commits: [commit("c1", at: 9.5), commit("c2", at: 11), commit("c3", at: 12), commit("c4", at: 14)])

        #expect(activity.map(\.id) == ["opened:1", "c1", "rename:1", "c3", "ready:1", "c4", "merged:1"])
        #expect(pushed(activity[1]) == ["c1", "c2"])
        #expect(pushed(activity[3]) == ["c3"])
        #expect(pushed(activity[5]) == ["c4"])
        #expect(opened.collapsedByDefault)
        #expect(ready.collapsedByDefault)
        #expect(merged.collapsedByDefault)
    }
}
