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
}
