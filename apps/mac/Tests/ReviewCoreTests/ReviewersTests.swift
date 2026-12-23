import Foundation
import Testing

@testable import ReviewCore

private func person(
    _ login: String, _ state: ReviewState?, reviewedOid: String? = nil, isBot: Bool = false
) -> ReviewerState {
    ReviewerState(reviewer: Actor(login: login), state: state, reviewedOid: reviewedOid, isBot: isBot)
}

private func thread(_ id: String, by login: String, resolved: Bool = false, pending: Bool = false) -> ReviewThread {
    ReviewThread(
        id: id, path: "a.swift", line: 1, isResolved: resolved,
        comments: [ReviewComment(id: id, author: Actor(login: login), body: "", isPending: pending)])
}

private func codex(_ status: BotStatus, reviewedOids: [String] = ["665d4b0"]) -> BotSummary {
    BotSummary(
        id: "c", name: "Codex", avatarURL: nil, status: status, text: "", links: [], url: nil, date: .now,
        reviewedOids: reviewedOids)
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
        let head = "665d4b01234567890abcdef1234567890abcdef1"
        let approved = featuredReviewers(
            [person("ann", .approved)], threads: [], reviewingBots: [codex(.success)], headOid: head)
        #expect(approved.people.isEmpty && approved.bots.isEmpty && approved.tone == .success)
        #expect(featuredReviewers([], threads: [], reviewingBots: [codex(.success)], headOid: head).tone == .success)
        let unreviewed = featuredReviewers(
            [person("ann", .approved), person("bob", nil)], threads: [], reviewingBots: [], headOid: head)
        #expect(unreviewed.tone == .warning)
        let running = featuredReviewers(
            [person("ann", .approved)], threads: [], reviewingBots: [codex(.pending)], headOid: head)
        #expect(running.tone == .warning)
        #expect(featuredReviewers([person("cat", .commented)], threads: [], reviewingBots: [], headOid: head).tone == nil)
    }

    @Test func botReadyRuleDefaultsToLastCommitAndCanBeConfigured() {
        let oldOid = "1111111aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        let headOid = "2222222bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
        let staleCodex = codex(.success, reviewedOids: ["1111111"])
        let freshCodex = codex(.success, reviewedOids: ["2222222"])
        let mixedCodex = codex(.success, reviewedOids: ["2222222", "1111111"])
        let staleAppBot = person("coderabbitai", .approved, reviewedOid: oldOid, isBot: true)
        let freshAppBot = person("coderabbitai", .approved, reviewedOid: headOid, isBot: true)

        // Default rules (humans: anyCommit, bots: lastCommit): stale or non-affirmative bot reviews are not green.
        let resolvedCodex = codex(.neutral, reviewedOids: ["2222222"])
        let missingOidCodex = codex(.success, reviewedOids: [])
        #expect(featuredReviewers([], threads: [], reviewingBots: [staleCodex], headOid: headOid).tone == nil)
        #expect(featuredReviewers([], threads: [], reviewingBots: [mixedCodex], headOid: headOid).tone == nil)
        #expect(featuredReviewers([], threads: [], reviewingBots: [resolvedCodex], headOid: headOid).tone == nil)
        #expect(featuredReviewers([], threads: [], reviewingBots: [missingOidCodex], headOid: headOid).tone == nil)
        #expect(featuredReviewers([staleAppBot], threads: [], reviewingBots: [], headOid: headOid).tone == nil)
        #expect(featuredReviewers([], threads: [], reviewingBots: [freshCodex], headOid: headOid).tone == .success)
        #expect(featuredReviewers([freshAppBot], threads: [], reviewingBots: [], headOid: headOid).tone == .success)

        // Individual bot indicators also only show green for an affirmative review on the latest commit.
        #expect(botReviewStatus(staleCodex, headOid: headOid) == .neutral)
        #expect(botReviewStatus(mixedCodex, headOid: headOid) == .neutral)
        #expect(botReviewStatus(resolvedCodex, headOid: headOid) == .neutral)
        #expect(botReviewStatus(missingOidCodex, headOid: headOid) == .neutral)
        #expect(botReviewStatus(freshCodex, headOid: headOid) == .success)
        #expect(!reviewerApprovalIsGreen(staleAppBot, headOid: headOid))
        #expect(reviewerApprovalIsGreen(freshAppBot, headOid: headOid))

        // Bots set to anyCommit: stale bot approval counts as green.
        let anyBot = ReviewReadyRules(humans: .anyCommit, bots: .anyCommit)
        #expect(
            featuredReviewers([], threads: [], reviewingBots: [staleCodex], headOid: headOid, rules: anyBot).tone
                == .success)
        #expect(
            featuredReviewers([staleAppBot], threads: [], reviewingBots: [], headOid: headOid, rules: anyBot).tone
                == .success)

        // Bots set to repository: follows GitHub reviewDecision when a bot approved.
        let repoBot = ReviewReadyRules(humans: .lastCommit, bots: .repository)
        #expect(
            featuredReviewers(
                [], threads: [], reviewingBots: [freshCodex], headOid: headOid, reviewDecision: .reviewRequired,
                rules: repoBot
            ).tone == nil)
        #expect(
            featuredReviewers(
                [], threads: [], reviewingBots: [freshCodex], headOid: headOid, reviewDecision: .approved,
                rules: repoBot
            ).tone == .success)
        // A human-only repo approval must not bypass the human lastCommit rule through the bot repository rule.
        #expect(
            featuredReviewers(
                [person("ann", .approved, reviewedOid: oldOid)], threads: [], reviewingBots: [], headOid: headOid,
                reviewDecision: .approved, rules: repoBot
            ).tone == nil)
    }

    @Test func humanReadyRuleSupportsAnyCommitLastCommitAndRepository() {
        let oldOid = "1111111aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        let headOid = "2222222bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
        let staleHuman = person("ann", .approved, reviewedOid: oldOid)
        let freshHuman = person("ann", .approved, reviewedOid: headOid)

        // Default humans: anyCommit.
        #expect(featuredReviewers([staleHuman], threads: [], reviewingBots: [], headOid: headOid).tone == .success)

        // Humans: lastCommit.
        let lastHuman = ReviewReadyRules(humans: .lastCommit, bots: .lastCommit)
        #expect(
            featuredReviewers([staleHuman], threads: [], reviewingBots: [], headOid: headOid, rules: lastHuman).tone
                == nil)
        #expect(
            featuredReviewers([freshHuman], threads: [], reviewingBots: [], headOid: headOid, rules: lastHuman).tone
                == .success)

        // Humans: repository.
        let repoHuman = ReviewReadyRules(humans: .repository, bots: .lastCommit)
        #expect(
            featuredReviewers(
                [freshHuman], threads: [], reviewingBots: [], headOid: headOid, reviewDecision: .reviewRequired,
                rules: repoHuman
            ).tone == nil)
        #expect(
            featuredReviewers(
                [staleHuman], threads: [], reviewingBots: [], headOid: headOid, reviewDecision: .approved,
                rules: repoHuman
            ).tone == .success)
        // Without repository review requirements (reviewDecision == nil), falls back to approval.
        #expect(
            featuredReviewers(
                [staleHuman], threads: [], reviewingBots: [], headOid: headOid, reviewDecision: nil, rules: repoHuman
            ).tone == .success)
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

    @Test func extractsApprovalNotesAndOrdersApprovedThreadsFirstForMerge() {
        let t1 = Date(timeIntervalSince1970: 1_700_000_000)
        let t2 = t1.addingTimeInterval(60)
        let reviewers = [
            person("maya", .approved),
            person("alex", .approved),
            person("bob", .changesRequested),
        ]
        let activity = [
            ActivityEntry(
                id: "r1", author: Actor(login: "maya"), date: t1,
                kind: .review(.approved, inlineComments: 1, inline: []),
                body: "LGTM once you fix [this](https://example.com) nit\n"),
            ActivityEntry(
                id: "r2", author: Actor(login: "alex"), date: t1,
                kind: .review(.approved, inlineComments: 0, inline: []),
                body: "First note"),
            ActivityEntry(
                id: "r3", author: Actor(login: "alex"), date: t2,
                kind: .review(.approved, inlineComments: 0, inline: []),
                body: "  "),
            ActivityEntry(
                id: "r4", author: Actor(login: "bob"), date: t1,
                kind: .review(.approved, inlineComments: 0, inline: []),
                body: "Stale approval before change request"),
        ]
        let threads = [
            ReviewThread(
                id: "bob-open", path: "a.swift", line: 10, side: .right,
                comments: [ReviewComment(id: "c1", author: Actor(login: "bob"), body: "Fix this")]),
            ReviewThread(
                id: "maya-open", path: "b.swift", line: 45, side: .right,
                comments: [ReviewComment(id: "c2", author: Actor(login: "maya"), body: "Don't drop inFlight")]),
            ReviewThread(
                id: "maya-resolved", path: "c.swift", line: 5, side: .right, isResolved: true,
                comments: [ReviewComment(id: "c3", author: Actor(login: "maya"), body: "Resolved nit")]),
            ReviewThread(
                id: "maya-pending", path: "d.swift", line: 8, side: .right,
                comments: [ReviewComment(id: "c4", author: Actor(login: "maya"), body: "Draft", isPending: true)]),
        ]

        let byReviewer = reviewerComments(reviewers: reviewers, activity: activity, threads: threads)
        #expect(byReviewer["maya"]?.approvalNote?.text == "LGTM once you fix this nit")
        #expect(byReviewer["maya"]?.openThreads.map(\.id) == ["maya-open"])
        // Alex's newer empty approval supersedes the earlier approval note.
        #expect(byReviewer["alex"]?.approvalNote == nil)
        // Bob is no longer approved, so his old approval note is excluded while his open thread remains.
        #expect(byReviewer["bob"]?.approvalNote == nil)
        #expect(byReviewer["bob"]?.openThreads.map(\.id) == ["bob-open"])

        let merge = mergeComments(reviewers: reviewers, activity: activity, threads: threads)
        #expect(merge.approvalNotes.map(\.reviewer.login) == ["maya"])
        #expect(merge.openThreads.map(\.id) == ["maya-open", "bob-open"])
    }

    @Test func stripsMarkdownFormattingFromCommentExcerpts() {
        #expect(plainCommentExcerpt("**Pipes page cannot** load `foo`") == "Pipes page cannot load foo")
        #expect(plainCommentExcerpt("### Heading\n> *Quoted* [link](https://example.com)") == "Heading Quoted link")
    }
}
