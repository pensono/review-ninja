import Foundation
import Testing

@testable import ReviewCore

private func detail(
    author: Bool = false, state: PullState = .open, latest: ReviewState? = nil, pending: Bool = false,
    decision: ReviewDecision? = nil
) -> PullDetail {
    PullDetail(
        summary: PullSummary(
            id: "p", ref: PullRef(owner: "o", repo: "r", number: 1), title: "t", url: nil, state: state,
            isDraft: false, author: nil, createdAt: .distantPast, updatedAt: .distantPast, reviewDecision: decision,
            checkState: nil),
        additions: 0, deletions: 0, changedFiles: 0, body: "", baseRefName: "main", baseOid: "b", headLabel: "h",
        headOid: "h", commitCount: 0, commits: [], viewerDidAuthor: author, pendingReviewID: pending ? "r" : nil,
        viewerHasReviewed: latest != nil, viewerLatestReview: latest, files: [],
        filesTruncated: false, threads: [], activity: [], bots: [], reviewers: [], checks: [], previewPages: [])
}

private func rule(_ type: String, methods: [String]? = nil, ruleset: Int? = nil) -> BaseRule {
    BaseRule(
        type: type, parameters: methods.map { BaseRule.Parameters(allowedMergeMethods: $0) },
        repositoryRuleset: BaseRule.Ruleset(databaseId: ruleset))
}

@Suite struct MergeTests {
    @Test func picksTheHeaderActionFromTheViewersPartInThePullRequest() {
        #expect(detail().headerAction == .review(update: false))
        #expect(detail(latest: .commented).headerAction == .review(update: true))
        #expect(detail(latest: .approved).headerAction == .approved)
        #expect(detail(author: true).headerAction == .merge)
        #expect(detail(author: true, state: .closed).headerAction == .review(update: false))
    }

    @Test func saysAMergedPullRequestHasMergedWhoeverWroteOrApprovedIt() {
        #expect(detail(state: .merged).headerAction == .merged)
        #expect(detail(author: true, state: .merged).headerAction == .merged)
        #expect(detail(state: .merged, latest: .approved).headerAction == .merged)
    }

    @Test func putsAnUnsubmittedReviewFirst() {
        #expect(detail(latest: .approved, pending: true).headerAction == .review(update: true))
        #expect(detail(author: true, pending: true).headerAction == .review(update: false))
        #expect(detail(state: .merged, pending: true).headerAction == .review(update: false))
    }

    @Test func offersMergeControlsInPopoverForApprovedOpenPullRequests() {
        #expect(detail(latest: .approved).showsMergeInPopover)
        #expect(detail(decision: .approved).showsMergeInPopover)
        #expect(detail(author: true).showsMergeInPopover)
        #expect(!detail().showsMergeInPopover)
        #expect(!detail(latest: .commented).showsMergeInPopover)
        #expect(!detail(latest: .approved, pending: true).showsMergeInPopover)
        #expect(!detail(pending: true, decision: .approved).showsMergeInPopover)
        #expect(!detail(state: .closed, latest: .approved).showsMergeInPopover)
        #expect(!detail(state: .merged, latest: .approved).showsMergeInPopover)
    }

    @Test func offersTheStateChangesTheViewerMayMake() {
        func changes(_ state: PullState, draft: Bool = false, canUpdate: Bool = true) -> [Bool?] {
            var pull = detail(state: state).summary
            pull.isDraft = draft
            pull.viewerCanUpdate = canUpdate
            return [pull.stateChanges.draft, pull.stateChanges.closed]
        }
        #expect(changes(.open) == [true, true])
        #expect(changes(.open, draft: true) == [false, true])
        #expect(changes(.closed) == [nil, false])
        #expect(changes(.merged) == [nil, nil])
        #expect(changes(.open, canUpdate: false) == [nil, nil])
        var kept = detail().summary
        kept.viewerCanUpdate = nil
        #expect(kept.stateChanges.draft == nil && kept.stateChanges.closed == nil)
    }

    @Test func mergesNowOnlyWhenGitHubWould() {
        #expect(mergeReadiness(status: .clean, isDraft: false, decision: .approved) == .ready(note: nil))
        guard case .ready(let note?) = mergeReadiness(status: .unstable, isDraft: false, decision: nil) else {
            Issue.record("Failing optional checks should not stop a merge")
            return
        }
        #expect(note.contains("checks"))
        #expect(mergeReadiness(status: .dirty, isDraft: false, decision: .approved, canBypass: true)
            == .blocked("This branch has conflicts to resolve first."))
        guard case .blocked = mergeReadiness(status: .clean, isDraft: true, decision: .approved) else {
            Issue.record("Drafts can't merge")
            return
        }
        #expect(mergeReadiness(status: .dirty, isDraft: true, decision: .approved)
            == .blocked("This branch has conflicts to resolve first."))
    }

    @Test func offersABypassOnlyToThoseAllowed() {
        let blocked = mergeReadiness(status: .blocked, isDraft: false, decision: .reviewRequired)
        #expect(blocked == .blocked("It needs an approving review."))
        let bypass = mergeReadiness(status: .blocked, isDraft: false, decision: .reviewRequired, canBypass: true)
        #expect(bypass == .needsBypass("It needs an approving review."))
    }

    @Test func allowsTheMethodsBothTheRepositoryAndTheRulesAllow() {
        let rules = [
            rule("PULL_REQUEST", methods: ["SQUASH", "REBASE"], ruleset: 1), rule("NON_FAST_FORWARD", ruleset: 1),
            rule("PULL_REQUEST", methods: ["SQUASH", "MERGE"], ruleset: 2),
        ]
        #expect(allowedMergeMethods(repository: [.merge, .squash, .rebase], rules: rules) == [.squash])
        #expect(allowedMergeMethods(repository: [.merge, .rebase], rules: []) == [.merge, .rebase])
    }

    @Test func startsWithGitHubsChoiceWhenItIsAllowed() {
        #expect(MergeOptions(methods: [.merge, .squash], preferred: .squash, status: nil, canBypass: false)
            .initialMethod == .squash)
        #expect(MergeOptions(methods: [.squash], preferred: .rebase, status: nil, canBypass: false)
            .initialMethod == .squash)
        #expect(
            MergeOptions(
                methods: [.merge, .squash], preferred: .merge, status: .blocked, canBypass: false,
                autoMerge: AutoMerge(method: .squash)
            ).initialMethod == .squash)
    }

    @Test func accountsForAutoMergeInTheHeaderButton() {
        func options(
            status: MergeStatus?, methods: [MergeMethod] = [.squash], autoMerge: AutoMerge? = nil,
            canEnable: Bool = true
        ) -> MergeOptions {
            MergeOptions(
                methods: methods, preferred: nil, status: status, canBypass: false,
                autoMerge: autoMerge, canEnableAutoMerge: canEnable)
        }
        #expect(mergeButton(options: nil, isDraft: false) == .merge)
        #expect(mergeButton(options: nil, isDraft: true) == .draft)
        #expect(mergeButton(options: options(status: .clean), isDraft: false) == .ready)
        #expect(mergeButton(options: options(status: .hasHooks), isDraft: false) == .ready)
        #expect(mergeButton(options: options(status: .unstable), isDraft: false) == .ready)
        #expect(mergeButton(options: options(status: .clean, methods: []), isDraft: false) == .merge)
        #expect(mergeButton(options: options(status: .clean), isDraft: true) == .draft)
        #expect(mergeButton(options: options(status: .blocked), isDraft: false) == .enableAutoMerge)
        #expect(mergeButton(options: options(status: .behind), isDraft: false) == .enableAutoMerge)
        #expect(mergeButton(options: options(status: .blocked, canEnable: false), isDraft: false) == .merge)
        #expect(mergeButton(options: options(status: .blocked, methods: []), isDraft: false) == .merge)
        #expect(mergeButton(options: options(status: .blocked), isDraft: true) == .draft)
        #expect(mergeButton(options: options(status: .dirty), isDraft: true) == .conflicts)
        #expect(mergeButton(options: options(status: .unknown), isDraft: false) == .merge)
        #expect(
            mergeButton(options: options(status: .blocked, autoMerge: AutoMerge(method: .squash)), isDraft: false)
                == .autoMerging(.squash))
        #expect(
            mergeButton(options: options(status: .dirty, autoMerge: AutoMerge(method: .squash)), isDraft: false)
                == .conflicts)
    }
}
