import Foundation
import Testing

@testable import ReviewCore

private final class StubGitHub: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let body = Data(#"{"data":{"viewer":{"login":"octocat"}}}"#.utf8)
        let response = HTTPURLResponse(
            url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

struct ResponseCacheTests {
    let directory = FileManager.default.temporaryDirectory.appending(path: "ResponseCacheTests-\(UUID().uuidString)")
    let url = URL(string: "https://api.github.com/graphql")!

    @Test func keysIgnoreWhoIsAsking() {
        var first = URLRequest(url: url)
        first.setValue("Bearer one", forHTTPHeaderField: "Authorization")
        var second = first
        second.setValue("Bearer two", forHTTPHeaderField: "Authorization")
        var other = first
        other.httpBody = Data("{}".utf8)
        #expect(ResponseCache.key(for: first) == ResponseCache.key(for: second))
        #expect(ResponseCache.key(for: first) != ResponseCache.key(for: other))
    }

    @Test func encodesGraphQLVariablesInAFixedOrder() throws {
        let body = try GitHubClient.graphqlBody(
            "query", variables: ["owner": "o", "repo": "r", "number": 1, "nested": ["b": true, "a": false]])
        #expect(
            String(decoding: body, as: UTF8.self)
                == #"{"query":"query","variables":{"nested":{"a":false,"b":true},"number":1,"owner":"o","repo":"r"}}"#)
    }

    @Test func namesGraphQLOperationsForTheLog() {
        #expect(GitHubClient.operationName("\n  query PullDetail($owner: String!) { a }") == "query PullDetail")
        #expect(GitHubClient.operationName("mutation AddComment($input: AddCommentInput!) {") == "mutation AddComment")
        #expect(GitHubClient.operationName("query { viewer { login } }") == "query")
        #expect(GitHubClient.operationName("query($q: String!) { a }") == "query")
    }

    @Test func answersWithWhatWasStoredUntilCleared() async throws {
        let cache = ResponseCache(directory: directory)
        await cache.store(Data("hello".utf8), headers: ["Content-Type": "text/plain"], for: "key")
        let (data, response) = try #require(await cache.response(for: "key", url: url))
        #expect(String(decoding: data, as: UTF8.self) == "hello")
        #expect(response.value(forHTTPHeaderField: "Content-Type") == "text/plain")
        await cache.removeAll()
        #expect(await cache.response(for: "key", url: url) == nil)
    }

    @Test func persistsReviewerCandidatesPerRepositoryAcrossLaunches() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "ResponseCacheReviewers-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        let alice = ReviewerCandidate(login: "alice", name: "Alice", avatarURL: nil, isTeam: false, group: .org)
        let now = Date(timeIntervalSince1970: 1_766_500_000)

        let first = ResponseCache(directory: dir)
        await first.writeReviewerCandidates(
            ResponseCache.CachedReviewerCandidates(candidates: [alice], updatedAt: now),
            for: ResponseCache.repoKey(owner: "Acme", repo: "Web")
        )

        // Fresh ResponseCache instance (simulating relaunch) reads synchronously from disk, case-insensitively.
        let second = ResponseCache(directory: dir)
        let restored = try #require(second.reviewerCandidates(owner: "acme", repo: "web"))
        #expect(restored.candidates == [alice])
        #expect(abs(restored.updatedAt.timeIntervalSince(now)) < 1)

        await second.removeAll()
        #expect(second.reviewerCandidates(owner: "acme", repo: "web") == nil)
    }

    @Test func dropsTheLeastRecentlyUsedPastTheLimitAndAnyUnusedTooLong() {
        let now = Date.now
        let files = [
            ResponseCache.CacheFile(name: "old", size: 10, usedAt: now.addingTimeInterval(-30)),
            ResponseCache.CacheFile(name: "new", size: 10, usedAt: now.addingTimeInterval(-10)),
            ResponseCache.CacheFile(name: "mid", size: 10, usedAt: now.addingTimeInterval(-20)),
            ResponseCache.CacheFile(name: "stale", size: 1, usedAt: now.addingTimeInterval(-1000)),
        ]
        #expect(ResponseCache.overLimit(files, now: now, limit: 20, maxAge: 500) == ["old", "stale"])
        #expect(ResponseCache.overLimit(files, now: now, limit: 100, maxAge: 5000).isEmpty)
    }

    @Test func aKeptClientAnswersWithWhatTheNetworkClientSaw() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubGitHub.self]
        let cache = ResponseCache(directory: directory)
        defer { Task { await cache.removeAll() } }
        let kept = GitHubClient.kept(cache)
        await #expect(throws: NotKept.self) { try await kept.viewer() }

        let online = GitHubClient(token: "token", session: URLSession(configuration: configuration), cache: cache)
        #expect(try await online.viewer().login == "octocat")
        #expect(try await kept.viewer().login == "octocat")

        struct Ignored: Decodable {}
        _ = try? await online.graphql("mutation { doSomething }", as: Ignored.self)
        await #expect(throws: NotKept.self) { try await kept.graphql("mutation { doSomething }", as: Ignored.self) }
    }

    @Test func hydratesPartialPullFromSyncedSummaryAndUpgradesToFullDetail() async {
        let cache = ResponseCache(directory: directory)
        let ref = PullRef(owner: "acme", repo: "app", number: 42)
        let summary = PullSummary(
            id: "PR_42",
            ref: ref,
            title: "Ship sync hydration",
            url: URL(string: "https://github.com/acme/app/pull/42"),
            state: .open,
            isDraft: false,
            author: Actor(login: "octocat", avatarURL: nil),
            createdAt: .now,
            updatedAt: .now,
            reviewDecision: .approved,
            checkState: .success,
            viewerCanUpdate: true,
            headRefName: "feat/sync",
            openThreadCount: 2,
            labels: [PullLabel(name: "sync", color: "0e8a16")]
        )

        #expect(cache.pull(for: ref, viewerLogin: "octocat") == nil)

        cache.recordSummaries([summary])
        let partial = cache.pull(for: ref, viewerLogin: "octocat")
        #expect(partial?.isPartial == true)
        #expect(partial?.summary.title == "Ship sync hydration")
        #expect(partial?.headLabel == "feat/sync")
        #expect(partial?.viewerDidAuthor == true)
        #expect(partial?.headerAction == .merge)

        // Recording a partial detail must not overwrite or masquerade as full detail.
        if let partial { cache.recordPull(partial) }
        #expect(cache.pull(for: ref, viewerLogin: "octocat")?.isPartial == true)

        var full = PullDetail.partial(from: summary, viewerLogin: "octocat")
        full.isPartial = false
        full.body = "Full body"
        full.baseRefName = "main"
        cache.recordPull(full)

        let hydrated = cache.pull(for: ref, viewerLogin: "octocat")
        #expect(hydrated?.isPartial == false)
        #expect(hydrated?.body == "Full body")
        #expect(hydrated?.baseRefName == "main")

        await cache.removeAll()
        #expect(cache.pull(for: ref, viewerLogin: "octocat") == nil)
    }
}
