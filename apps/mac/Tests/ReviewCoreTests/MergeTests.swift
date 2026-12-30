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

    @Test func computesOpenDownstackPullRequestsInOrder() {
        let stack = PullStack(
            number: 7,
            size: 4,
            position: 3,
            baseRefName: "main",
            entries: [
                PullStackEntry(position: 1, number: 101, title: "Part 1", state: .merged),
                PullStackEntry(position: 2, number: 102, title: "Part 2", state: .open),
                PullStackEntry(position: 3, number: 103, title: "Part 3", state: .open),
                PullStackEntry(position: 4, number: 104, title: "Part 4", state: .open),
            ]
        )
        #expect(stack.openDownstackEntries.map(\.number) == [102])
    }

    @Test func mergesStackedPRAsynchronouslyAndPollsUntilMerged() async throws {
        let ref = PullRef(owner: "acme", repo: "app", number: 42)
        let (session, recorder) = makeStubSession { request, count in
            if count == 0 {
                #expect(request.httpMethod == "PUT")
                #expect(request.url?.path == "/repos/acme/app/pulls/42/merge-async")
                #expect(request.value(forHTTPHeaderField: "X-GitHub-Api-Version") == "2026-03-10")
                let body = requestJSON(request)
                #expect(body["sha"] as? String == "abc123")
                #expect(body["merge_method"] as? String == "squash")
                #expect(body["bypass_rules"] == nil)
                return (
                    202,
                    #"{"status":"pending","details":{"uuid":"job-1","message":"Merge request enqueued."}}"#
                )
            }
            if count == 1 {
                #expect(request.httpMethod == "GET")
                #expect(request.url?.path == "/repos/acme/app/pulls/42/merge-async/job-1")
                #expect(request.value(forHTTPHeaderField: "X-GitHub-Api-Version") == "2026-03-10")
                return (200, #"{"status":"pending","details":{"uuid":"job-1"}}"#)
            }
            return (200, #"{"status":"merged","details":{"sha":"deadbeef"}}"#)
        }

        let client = GitHubClient(token: "t", session: session)
        try await client.mergeAsync(
            ref, method: .squash, headOid: "abc123", pollInterval: .milliseconds(1), timeout: .seconds(5))
        #expect(recorder.count == 3)
    }

    @Test func followsExistingPendingUUIDOn409AndSurfacesFailureMessage() async throws {
        let ref = PullRef(owner: "acme", repo: "app", number: 9)
        let (session, _) = makeStubSession { _, count in
            if count == 0 {
                return (409, #"{"status":"pending","details":{"uuid":"existing-9"}}"#)
            }
            return (200, #"{"status":"failed","details":{"message":"Required status check failed."}}"#)
        }
        let client = GitHubClient(token: "t", session: session)
        await #expect(throws: GitHubError("Required status check failed.", status: 422)) {
            try await client.mergeAsync(
                ref, method: .merge, headOid: "abc123", pollInterval: .milliseconds(1), timeout: .seconds(5))
        }
    }

    @Test func omitsMergeMethodForMergeQueueAndSendsBypassRulesWhenBypassing() async throws {
        let ref = PullRef(owner: "acme", repo: "app", number: 5)
        let (queueSession, _) = makeStubSession { request, _ in
            let body = requestJSON(request)
            #expect(body["merge_action"] as? String == "merge_queue")
            #expect(body["merge_method"] == nil)
            #expect(body["bypass_rules"] == nil)
            return (200, #"{"status":"enqueued","details":{"message":"Added to merge queue."}}"#)
        }
        try await GitHubClient(token: "t", session: queueSession).mergeAsync(
            ref, method: .squash, headOid: "abc123", bypass: false, useMergeQueue: true,
            pollInterval: .milliseconds(1))

        let (bypassSession, _) = makeStubSession { request, _ in
            let body = requestJSON(request)
            #expect(body["merge_action"] as? String == "direct_merge")
            #expect(body["merge_method"] as? String == "rebase")
            #expect(body["bypass_rules"] as? Bool == true)
            return (200, #"{"status":"merged","details":{"sha":"111"}}"#)
        }
        try await GitHubClient(token: "t", session: bypassSession).mergeAsync(
            ref, method: .rebase, headOid: "abc123", bypass: true, useMergeQueue: true,
            pollInterval: .milliseconds(1))
    }

    @Test func fallsBackToAsyncMergeWhenGraphQLReportsStackedPR() async throws {
        let ref = PullRef(owner: "acme", repo: "app", number: 12)
        let (session, recorder) = makeStubSession { request, count in
            switch count {
            case 0:
                // reviewContext
                return (200, #"{"data":{"repository":{"pullRequest":{"id":"PR_12","pendingReviews":{"nodes":[]}}}}}"#)
            case 1:
                // mergePullRequest GraphQL failure for a stacked PR
                return (
                    200,
                    #"{"errors":[{"message":"This pull request is part of a stack and must be merged using the asynchronous merge REST API."}]}"#
                )
            default:
                #expect(request.httpMethod == "PUT")
                #expect(request.url?.path == "/repos/acme/app/pulls/12/merge-async")
                return (200, #"{"status":"merged","details":{"sha":"feed"}}"#)
            }
        }
        let client = GitHubClient(token: "t", session: session)
        try await client.merge(ref, method: .squash, headOid: "head12", isStacked: false)
        #expect(recorder.count == 3)
    }

    @Test func passesIncludeStackForStackedAutoMergeMutations() async throws {
        let ref = PullRef(owner: "acme", repo: "app", number: 15)
        let (session, recorder) = makeStubSession { request, count in
            switch count {
            case 0, 2:
                return (200, #"{"data":{"repository":{"pullRequest":{"id":"PR_15","pendingReviews":{"nodes":[]}}}}}"#)
            case 1:
                let body = requestJSON(request)
                let vars = body["variables"] as? [String: Any]
                let input = vars?["input"] as? [String: Any]
                #expect(input?["includeStack"] as? Bool == true)
                return (200, #"{"data":{"enablePullRequestAutoMerge":{"clientMutationId":null}}}"#)
            default:
                let body = requestJSON(request)
                let vars = body["variables"] as? [String: Any]
                let input = vars?["input"] as? [String: Any]
                #expect(input?["includeStack"] as? Bool == true)
                return (200, #"{"data":{"disablePullRequestAutoMerge":{"clientMutationId":null}}}"#)
            }
        }
        let client = GitHubClient(token: "t", session: session)
        try await client.enableAutoMerge(ref, method: .squash, headOid: "h15", isStacked: true)
        try await client.disableAutoMerge(ref, isStacked: true)
        #expect(recorder.count == 4)
    }
}

private final class StubRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _count = 0
    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return _count
    }
    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        let current = _count
        _count += 1
        return current
    }
}

private final class MergeStubProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handlers: [String: (URLRequest, Int) -> (Int, String)] = [:]
    nonisolated(unsafe) static var recorders: [String: StubRecorder] = [:]
    static let lock = NSLock()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let id = request.value(forHTTPHeaderField: "X-Stub-ID") ?? ""
        Self.lock.lock()
        let handler = Self.handlers[id]
        let recorder = Self.recorders[id]
        Self.lock.unlock()
        guard let handler, let recorder, let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let (status, json) = handler(request, recorder.next())
        let response = HTTPURLResponse(
            url: url, statusCode: status, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private func makeStubSession(
    handler: @escaping (URLRequest, Int) -> (Int, String)
) -> (URLSession, StubRecorder) {
    let id = UUID().uuidString
    let recorder = StubRecorder()
    MergeStubProtocol.lock.lock()
    MergeStubProtocol.handlers[id] = handler
    MergeStubProtocol.recorders[id] = recorder
    MergeStubProtocol.lock.unlock()

    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [MergeStubProtocol.self]
    config.httpAdditionalHeaders = ["X-Stub-ID": id]
    return (URLSession(configuration: config), recorder)
}

private func requestJSON(_ request: URLRequest) -> [String: Any] {
    var data = request.httpBody ?? Data()
    if data.isEmpty, let stream = request.httpBodyStream {
        stream.open()
        defer { stream.close() }
        var buf = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let n = stream.read(&buf, maxLength: buf.count)
            if n <= 0 { break }
            data.append(buf, count: n)
        }
    }
    return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
}
