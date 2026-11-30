import Foundation
import Testing

@testable import ReviewCore

private func person(_ login: String, _ state: ReviewState?) -> ReviewerState {
    ReviewerState(reviewer: Actor(login: login), state: state)
}

private func thread(_ id: String, by login: String, resolved: Bool = false, pending: Bool = false) -> ReviewThread {
    ReviewThread(
        id: id, path: "a.swift", line: 1, isResolved: resolved,
        comments: [ReviewComment(id: id, author: Actor(login: login), body: "", isPending: pending)])
}

private func codex(_ status: BotStatus) -> BotSummary {
    BotSummary(id: "c", name: "Codex", avatarURL: nil, status: status, text: "", links: [], url: nil, date: .now)
}

@Suite struct FeaturedReviewersTests {
    @Test func showsOnlyThoseRequestingChangesInRed() {
        let featured = featuredReviewers(
            [person("ann", .approved), person("bob", nil), person("cat", .commented), person("dan", .changesRequested)],
            threads: [], reviewingBots: [codex(.success)])
        #expect(featured.people.map(\.reviewer.login) == ["dan"])
        #expect(featured.bots.isEmpty)
        #expect(featured.tone == .failure)
    }

    @Test func showsAnyoneWithAConversationStillOpenInAmber() {
        let featured = featuredReviewers(
            [person("ann", .approved), person("cat", .commented), person("dan", .commented)],
            threads: [thread("t1", by: "cat"), thread("t2", by: "dan", resolved: true), thread("t3", by: "dan", pending: true)],
            reviewingBots: [])
        #expect(featured.people.map(\.reviewer.login) == ["cat"])
        #expect(featured.tone == .warning)
    }

    @Test func showsAReviewingBotWithOpenFindingsOrAFailedRunInAmber() {
        let featured = featuredReviewers([person("ann", .approved)], threads: [], reviewingBots: [codex(.warning)])
        #expect(featured.bots.map(\.name) == ["Codex"])
        #expect(featured.tone == .warning)
        #expect(featuredReviewers([], threads: [], reviewingBots: [codex(.failure)]).bots.map(\.name) == ["Codex"])
    }

    @Test func showsNoOneWithoutAProblemAmberWhileAnyoneIsYetToReviewGreenOnceSomeoneApproved() {
        let approved = featuredReviewers([person("ann", .approved)], threads: [], reviewingBots: [codex(.success)])
        #expect(approved.people.isEmpty && approved.bots.isEmpty && approved.tone == .success)
        #expect(featuredReviewers([], threads: [], reviewingBots: [codex(.success)]).tone == .success)
        let unreviewed = featuredReviewers(
            [person("ann", .approved), person("bob", nil)], threads: [], reviewingBots: [])
        #expect(unreviewed.tone == .warning)
        let running = featuredReviewers([person("ann", .approved)], threads: [], reviewingBots: [codex(.pending)])
        #expect(running.tone == .warning)
        #expect(featuredReviewers([person("cat", .commented)], threads: [], reviewingBots: []).tone == nil)
    }

    @Test func fuzzyAndSubstringMatchesOrgMembersAndRepoParticipantsInOrder() {
        let candidates = [
            ReviewerCandidate(login: "author", name: "PR Author", group: .org),
            ReviewerCandidate(login: "pending-user", name: "Already Requested", group: .org),
            ReviewerCandidate(login: "jannisp", name: "Jannis Peters", group: .org),
            ReviewerCandidate(login: "alex-dev", name: "Alex Jannis", group: .org),
            ReviewerCandidate(login: "contrib", name: "External Jannis", group: .participant),
            ReviewerCandidate(login: "other", name: "Someone Else", group: .participant),
        ]

        // Substring match ranks login prefix match ahead of display-name substring, and separates participants.
        let sub = filterReviewerCandidates(
            candidates, query: "jannis", authorLogin: "author", pendingKeys: ["pending-user"])
        #expect(sub.org.map(\.login) == ["jannisp", "alex-dev"])
        #expect(sub.participants.map(\.login) == ["contrib"])

        // Fuzzy subsequence match finds org members by initials/abbreviations.
        let fuzzy = filterReviewerCandidates(
            candidates, query: "jnsp", authorLogin: "author", pendingKeys: ["pending-user"])
        #expect(fuzzy.org.map(\.login) == ["jannisp"])
        #expect(fuzzy.participants.isEmpty)

        // Excludes PR author and already-pending reviewers even with empty query.
        let all = filterReviewerCandidates(
            candidates, query: "", authorLogin: "author", pendingKeys: ["pending-user"])
        #expect(all.org.map(\.login) == ["jannisp", "alex-dev"])
        #expect(all.participants.map(\.login) == ["contrib", "other"])
    }
}
