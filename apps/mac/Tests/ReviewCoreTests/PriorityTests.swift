import Foundation
import Testing

@testable import ReviewCore

private func pull(_ id: String, _ updated: TimeInterval) -> PullSummary {
    PullSummary(
        id: id, ref: PullRef(owner: "o", repo: "r", number: 1), title: id, url: nil, state: .open, isDraft: false,
        author: nil, createdAt: .distantPast, updatedAt: Date(timeIntervalSince1970: updated), reviewDecision: nil,
        checkState: nil)
}

@Suite struct PriorityTests {
    @Test func hasNoRulesByDefault() {
        #expect(PriorityRules().isEmpty)
        #expect(PriorityRules().queries.isEmpty)
        #expect(PriorityRules(query: "  ").isEmpty)
    }

    @Test func asksForReviewsRequestedByNameNotThroughATeam() {
        #expect(
            PriorityRules(requestedByName: true).queries == [
                "is:pr is:open archived:false user-review-requested:@me sort:updated-desc"
            ])
    }

    @Test func searchesEachPersonAloneAndTheReposAndLabelsAsOneSearchEach() {
        let rules = PriorityRules(people: ["ann", "bob"], repos: ["a/x", "a/y"], labels: ["p0", "needs review"])
        #expect(
            rules.queries == [
                "is:pr is:open archived:false author:ann sort:updated-desc",
                "is:pr is:open archived:false author:bob sort:updated-desc",
                "is:pr is:open archived:false review-requested:@me repo:a/x repo:a/y sort:updated-desc",
                #"is:pr is:open archived:false review-requested:@me label:"p0","needs review" sort:updated-desc"#,
            ])
    }

    @Test func runsACustomSearchAsWrittenSortedUnlessItSaysOtherwise() {
        #expect(
            PriorityRules(query: " org:acme label:urgent ").queries == [
                "is:pr is:open archived:false org:acme label:urgent sort:updated-desc"
            ])
        #expect(
            PriorityRules(query: "org:acme sort:created-asc").queries == [
                "is:pr is:open archived:false org:acme sort:created-asc"
            ])
    }

    @Test func parsesPeopleReposAndLabelsDroppingWhatIsNotValid() {
        #expect(parsePeople("@ann, bob  ann -bad- renovate[bot]") == ["ann", "bob", "renovate[bot]"])
        #expect(parseRepos("a/x, nope a/y.js a/x") == ["a/x", "a/y.js"])
        #expect(parseLabels(#"p0, "needs review" ,, p0"#) == ["p0", "needs review"])
    }

    @Test func mergesSearchesListingEachPullRequestOnceMostRecentFirst() {
        let merged = mergeSearches(
            [(2, [pull("a", 3), pull("b", 1)]), (2, [pull("b", 1), pull("c", 2)])], limit: 2)
        #expect(merged.pulls.map(\.id) == ["a", "c"])
        #expect(merged.total == 3)
        #expect(mergeSearches([(120, [pull("a", 1)])], limit: 50).total == 120)
    }

    @Test func survivesASaveAndLoad() throws {
        let rules = PriorityRules(requestedByName: true, people: ["ann"], repos: ["a/x"], labels: ["p0"], query: "q")
        let data = try JSONEncoder().encode(rules)
        #expect(try JSONDecoder().decode(PriorityRules.self, from: data) == rules)
    }
}
