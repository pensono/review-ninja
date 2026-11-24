import Foundation
import Testing

@testable import ReviewCore

struct GotoTests {
    private func pull(
        _ id: String, _ owner: String, _ repo: String, number: Int = 1, updated: TimeInterval = 0
    ) -> PullSummary {
        PullSummary(
            id: id, ref: PullRef(owner: owner, repo: repo, number: number), title: id, url: nil, state: .open,
            isDraft: false, author: nil, createdAt: .distantPast, updatedAt: Date(timeIntervalSince1970: updated),
            reviewDecision: nil, checkState: nil)
    }

    @Test func listsEachRepositoryOnceWithTheOpenOneFirst() {
        let pulls = [pull("a", "acme", "web"), pull("b", "Acme", "API"), pull("c", "acme", "api")]
        let current = PullRef(owner: "acme", repo: "api", number: 9)
        #expect(gotoRepos(current: current, pulls: pulls) == ["acme/api", "acme/web"])
        #expect(gotoRepos(current: nil, pulls: pulls) == ["acme/web", "Acme/API"])
    }

    @Test func searchesTheRepositoriesNewestFirst() {
        #expect(
            gotoQueries(" #1417 ", repos: ["acme/web", "acme/api"])
                == ["is:pr 1417 sort:updated-desc repo:acme/web repo:acme/api"])
        #expect(gotoQueries("  ", repos: ["acme/web"]).isEmpty)
        #expect(gotoQueries("1417", repos: []).isEmpty)
    }

    @Test func splitsManyRepositoriesAcrossQueries() {
        let repos = (0..<20).map { "some-organization/repository-\($0)" }
        let queries = gotoQueries("1417", repos: repos)
        #expect(queries.count > 1)
        #expect(queries.allSatisfy { $0.count <= 256 })
        #expect(queries.joined(separator: " ").components(separatedBy: "repo:").count - 1 == 20)
    }

    @Test func putsTheOpenRepositoryFirstThenTheNewest() {
        let pulls = [
            pull("old-here", "acme", "api", updated: 1), pull("new-there", "acme", "web", updated: 3),
            pull("new-here", "acme", "api", updated: 2), pull("new-here", "acme", "api", updated: 2),
        ]
        let current = PullRef(owner: "Acme", repo: "API", number: 9)
        #expect(sortGotoResults(pulls, current: current).map(\.id) == ["new-here", "old-here", "new-there"])
        #expect(sortGotoResults(pulls, current: nil).map(\.id) == ["new-there", "new-here", "old-here"])
    }

    @Test func putsTheNumberSearchedForAheadOfMentions() {
        let pulls = [
            pull("mentions-here", "acme", "api", number: 20, updated: 3),
            pull("numbered-there", "acme", "web", number: 12, updated: 1),
            pull("numbered-here", "acme", "api", number: 12, updated: 1),
        ]
        let current = PullRef(owner: "acme", repo: "api", number: 9)
        #expect(
            sortGotoResults(pulls, current: current, text: "#12").map(\.id)
                == ["numbered-here", "numbered-there", "mentions-here"])
        #expect(sortGotoResults(pulls, current: current, text: "fix").first?.id == "mentions-here")
        #expect(gotoNumber(" #12 ") == 12)
        #expect(gotoNumber("12a") == nil)
    }

    @Test func matchesKnownPullRequestsByNumberOrWords() {
        func titled(_ id: String, _ number: Int, _ title: String, updated: TimeInterval = 1) -> PullSummary {
            var summary = pull(id, "acme", "api", number: number, updated: updated)
            summary.title = title
            return summary
        }
        let pulls = [
            titled("near", 132, "Fix the login page", updated: 3), titled("exact", 1322, "Run tests in CI"),
            titled("other", 1332, "Fix the 1322 regression"),
        ]
        #expect(matchKnownPulls("1322", pulls: pulls, current: nil).map(\.id) == ["exact"])
        #expect(matchKnownPulls("#132", pulls: pulls, current: nil).map(\.id) == ["near", "exact"])
        #expect(matchKnownPulls("fix LOGIN", pulls: pulls, current: nil).map(\.id) == ["near"])
        #expect(matchKnownPulls("acme fix", pulls: pulls, current: nil).map(\.id) == ["near", "other"])
        #expect(matchKnownPulls(" ", pulls: pulls, current: nil).isEmpty)
    }
}
