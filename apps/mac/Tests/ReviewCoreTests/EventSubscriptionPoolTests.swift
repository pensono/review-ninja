import Foundation
import Testing

@testable import ReviewCore

@Suite struct EventStreamParserTests {
    @Test func parsesCloudEventWithMultilineDataAndIgnoresHeartbeats() {
        var parser = SSEParser()
        #expect(parser.feed(line: ": keepalive") == nil)
        #expect(parser.feed(line: "id: evt_1") == nil)
        #expect(parser.feed(line: "event: com.github.pull_request.review.submitted.v1") == nil)
        #expect(parser.feed(line: #"data: {"data":{"api_url":"https://api.github.com/repos/o/r/pulls/1""#) == nil)
        #expect(parser.feed(line: #"data: ,"conclusion":"success"}}"#) == nil)
        let frame = parser.feed(line: "")
        #expect(frame != nil)
        guard let frame else { return }

        let parsed = GitHubStreamEvent.parse(frame)
        #expect(
            parsed
                == .change(
                    PullStreamEvent(
                        id: "evt_1",
                        type: "com.github.pull_request.review.submitted.v1",
                        apiURL: URL(string: "https://api.github.com/repos/o/r/pulls/1"),
                        conclusion: "success"
                    )
                )
        )
    }

    @Test func parsesStreamEndOutcomes() {
        var parser = SSEParser()
        _ = parser.feed(line: "event: github.stream.end")
        _ = parser.feed(line: #"data: {"outcome":"reconnect"}"#)
        let reconnectFrame = parser.feed(line: "")
        #expect(reconnectFrame.flatMap(GitHubStreamEvent.parse) == .ended(.reconnect))

        _ = parser.feed(line: "event: github.stream.end")
        _ = parser.feed(line: #"data: {"outcome":"subscription_ended"}"#)
        let endedFrame = parser.feed(line: "")
        #expect(endedFrame.flatMap(GitHubStreamEvent.parse) == .ended(.subscriptionEnded))
    }
}

private final class FakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
        self.current = start
    }

    func now() -> Date {
        lock.withLock { current }
    }

    func advance(by seconds: TimeInterval) {
        lock.withLock { current = current.addingTimeInterval(seconds) }
    }
}

private actor MockEventTransport: EventSubscriptionTransport {
    nonisolated let supportsEventStreams: Bool

    var createdRefs: [PullRef] = []
    var deletedIDs: [String] = []
    var eventsLog: [String] = []
    var createHandler: (@Sendable (PullRef, Int) async throws -> EventSubscription)?
    var streamHandler: (@Sendable (URL) -> AsyncThrowingStream<GitHubStreamEvent, Error>)?
    private var createCallCount = 0

    init(supportsEventStreams: Bool = true) {
        self.supportsEventStreams = supportsEventStreams
    }

    func setCreateHandler(_ handler: @escaping @Sendable (PullRef, Int) async throws -> EventSubscription) {
        self.createHandler = handler
    }

    func setStreamHandler(_ handler: @escaping @Sendable (URL) -> AsyncThrowingStream<GitHubStreamEvent, Error>) {
        self.streamHandler = handler
    }

    func recordEvent(_ label: String) {
        eventsLog.append(label)
    }

    func createEventSubscription(
        for ref: PullRef,
        eventTypes: [PullEventType]
    ) async throws -> EventSubscription {
        createCallCount += 1
        let attempt = createCallCount
        createdRefs.append(ref)
        eventsLog.append("create:\(ref.number)")
        if let createHandler {
            return try await createHandler(ref, attempt)
        }
        return EventSubscription(
            id: "sub_\(ref.number)_\(attempt)",
            resourceURL: URL(string: "https://github.com/\(ref.owner)/\(ref.repo)/pull/\(ref.number)")!,
            eventTypes: eventTypes.map(\.rawValue),
            expiresAt: Date(timeIntervalSince1970: 1_700_086_400),
            eventsURL: URL(string: "https://api.github.com/event-subscriptions/sub_\(ref.number)_\(attempt)/events")!,
            createdByClient: true
        )
    }

    func deleteEventSubscription(id: String) async throws {
        deletedIDs.append(id)
        eventsLog.append("delete:\(id)")
    }

    nonisolated func streamEvents(from eventsURL: URL) -> AsyncThrowingStream<GitHubStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                if let handler = await self.streamHandler {
                    do {
                        for try await item in handler(eventsURL) {
                            continuation.yield(item)
                        }
                        continuation.finish()
                    } catch {
                        continuation.finish(throwing: error)
                    }
                } else {
                    continuation.yield(.opened)
                    await self.recordEvent("stream-open:\(eventsURL.path)")
                    try? await Task.sleep(for: .seconds(60))
                    await self.recordEvent("stream-close:\(eventsURL.path)")
                    continuation.finish()
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }
}

@Suite struct EventSubscriptionPoolTests {
    private func ref(_ number: Int) -> PullRef {
        PullRef(owner: "acme", repo: "app", number: number)
    }

    @Test func onlyDeletesOwnedSubscriptionsNeverExternal200Reuses() async throws {
        let clock = FakeClock()
        let ledger = InMemoryEventSubscriptionLedger()
        let transport = MockEventTransport()
        await transport.setCreateHandler { ref, _ in
            EventSubscription(
                id: "sub_\(ref.number)",
                resourceURL: URL(string: "https://github.com/acme/app/pull/\(ref.number)")!,
                eventTypes: PullEventType.pullDefaults.map(\.rawValue),
                expiresAt: clock.now().addingTimeInterval(86_400),
                eventsURL: URL(string: "https://api.github.com/event-subscriptions/sub_\(ref.number)/events")!,
                // PR 1 was created by Review Ninja (201); PR 2 was reused from another tool (200).
                createdByClient: ref.number == 1
            )
        }

        let pool = EventSubscriptionPool(
            transport: transport,
            ledger: ledger,
            policy: EventSubscriptionPolicy(maxRetained: 4, idleTTL: 300),
            now: { clock.now() },
            sleep: { _ in },
            jitter: { $0 }
        )

        let lease1 = try await pool.acquire(for: ref(1))
        let lease2 = try await pool.acquire(for: ref(2))
        #expect(lease1?.owned == true)
        #expect(lease2?.owned == false)
        #expect(ledger.loadOwned().keys.sorted() == ["sub_1"])

        if let lease1 { await pool.release(lease1) }
        if let lease2 { await pool.release(lease2) }

        await pool.shutdown()

        let deleted = await transport.deletedIDs
        #expect(deleted == ["sub_1"])
        #expect(ledger.loadOwned().isEmpty)
    }

    @Test func evictsLeastRecentlyUsedIdleSubscriptionsToHonorBudget() async throws {
        let clock = FakeClock()
        let ledger = InMemoryEventSubscriptionLedger()
        let transport = MockEventTransport()

        let pool = EventSubscriptionPool(
            transport: transport,
            ledger: ledger,
            policy: EventSubscriptionPolicy(maxRetained: 2, idleTTL: 300),
            now: { clock.now() },
            sleep: { _ in },
            jitter: { $0 }
        )

        let l1 = try await pool.acquire(for: ref(1))!
        await pool.release(l1)
        clock.advance(by: 10)

        let l2 = try await pool.acquire(for: ref(2))!
        await pool.release(l2)
        clock.advance(by: 10)

        // Acquiring PR 3 with maxRetained = 2 must evict oldest idle (PR 1) first.
        let l3 = try await pool.acquire(for: ref(3))!
        let deleted = await transport.deletedIDs
        #expect(deleted == ["sub_1_1"])
        #expect(await pool.snapshot().retainedPulls == [ref(2), ref(3)])

        await pool.release(l3)
        await pool.shutdown()
    }

    @Test func reapsLiveOrphansAndPrunesExpiredOnesWithoutAPICall() async throws {
        let clock = FakeClock()
        let ledger = InMemoryEventSubscriptionLedger(initial: [
            "orphan_live": clock.now().addingTimeInterval(3600),
            "orphan_expired": clock.now().addingTimeInterval(-60),
        ])
        let transport = MockEventTransport()

        let pool = EventSubscriptionPool(
            transport: transport,
            ledger: ledger,
            now: { clock.now() },
            sleep: { _ in },
            jitter: { $0 }
        )

        await pool.reapOrphansIfNeeded()

        let deleted = await transport.deletedIDs
        #expect(deleted == ["orphan_live"])
        #expect(ledger.loadOwned().isEmpty)
    }

    @Test func disablesStickilyOn403AndNonGitHubHost() async throws {
        let unsupported = EventSubscriptionPool(transport: MockEventTransport(supportsEventStreams: false))
        #expect(try await unsupported.acquire(for: ref(1)) == nil)
        #expect(await unsupported.snapshot().availability == .unavailable)

        let transport = MockEventTransport()
        await transport.setCreateHandler { _, _ in
            throw GitHubError("Event subscriptions are not enabled for this account", status: 403)
        }
        let pool = EventSubscriptionPool(transport: transport, sleep: { _ in }, jitter: { $0 })

        #expect(try await pool.acquire(for: ref(1)) == nil)
        #expect(await pool.snapshot().availability == .unavailable)
        // Second acquire should not even hit the transport again.
        #expect(try await pool.acquire(for: ref(2)) == nil)
        #expect(await transport.createdRefs.count == 1)
    }

    @Test func reclaimsIdleOwnedSubscriptionToRecoverFrom422Quota() async throws {
        let clock = FakeClock()
        let transport = MockEventTransport()
        await transport.setCreateHandler { ref, attempt in
            if ref.number == 2 && attempt == 2 {
                throw GitHubError("Subscription limit exceeded", status: 422)
            }
            return EventSubscription(
                id: "sub_\(ref.number)_\(attempt)",
                resourceURL: URL(string: "https://github.com/acme/app/pull/\(ref.number)")!,
                eventTypes: PullEventType.pullDefaults.map(\.rawValue),
                expiresAt: clock.now().addingTimeInterval(86_400),
                eventsURL: URL(string: "https://api.github.com/event-subscriptions/sub_\(ref.number)_\(attempt)/events")!,
                createdByClient: true
            )
        }

        let pool = EventSubscriptionPool(
            transport: transport,
            policy: EventSubscriptionPolicy(maxRetained: 4, idleTTL: 300),
            now: { clock.now() },
            sleep: { _ in },
            jitter: { $0 }
        )

        let l1 = try await pool.acquire(for: ref(1))!
        await pool.release(l1)

        // PR 2 hits 422 on attempt 2 -> pool evicts idle PR 1 -> retries attempt 3 and succeeds!
        let l2 = try await pool.acquire(for: ref(2))
        #expect(l2 != nil)
        #expect(await transport.deletedIDs == ["sub_1_1"])
        if let l2 { await pool.release(l2) }
        await pool.shutdown()
    }

    @Test func shutdownClosesActiveStreamBeforeDeletingSubscription() async throws {
        let clock = FakeClock()
        let transport = MockEventTransport()
        let pool = EventSubscriptionPool(
            transport: transport,
            now: { clock.now() },
            sleep: { _ in },
            jitter: { $0 }
        )

        let stream = pool.watch(ref(42))
        var iterator = stream.makeAsyncIterator()
        let first = await iterator.next()
        guard case .connected = first else {
            Issue.record("Expected .connected update first")
            return
        }

        await pool.shutdown()

        let log = await transport.eventsLog
        let closeIndex = log.firstIndex { $0.hasPrefix("stream-close:") }
        let deleteIndex = log.firstIndex { $0.hasPrefix("delete:") }
        #expect(closeIndex != nil)
        #expect(deleteIndex != nil)
        if let closeIndex, let deleteIndex {
            #expect(closeIndex < deleteIndex)
        }
    }

    @Test func idleSweepDeletesExpiredIdleEntries() async throws {
        let clock = FakeClock()
        let transport = MockEventTransport()
        let pool = EventSubscriptionPool(
            transport: transport,
            policy: EventSubscriptionPolicy(maxRetained: 4, idleTTL: 60),
            now: { clock.now() },
            sleep: { _ in },
            jitter: { $0 }
        )

        let lease = try await pool.acquire(for: ref(7))!
        await pool.release(lease)

        clock.advance(by: 30)
        await pool.sweepIdle()
        #expect(await transport.deletedIDs.isEmpty)

        clock.advance(by: 31)
        await pool.sweepIdle()
        #expect(await transport.deletedIDs == ["sub_7_1"])
    }
}
