import Foundation
import os

/// Policy governing how Review Ninja creates, retains, and cleans up GitHub Event Streams subscriptions.
///
/// GitHub enforces a 100-subscription cap per user token across all tools (CLI, agents, editors) and expires each
/// subscription after 24 hours. Keeping a small bounded pool with idle eviction guarantees Review Ninja stays a
/// polite citizen within that shared budget.
public struct EventSubscriptionPolicy: Equatable, Sendable {
    /// Maximum number of pull request subscriptions kept alive at once (active + warm idle).
    public var maxRetained: Int
    /// How long an unleased (idle) owned subscription is kept warm for quick PR switching before deletion.
    public var idleTTL: TimeInterval
    /// Re-create a subscription rather than reusing it once it is within this many seconds of its 24 h expiry.
    public var refreshMargin: TimeInterval
    /// How long to fall back to ETag polling after hitting an unrecoverable `422` quota error.
    public var quotaBackoff: TimeInterval
    /// Base delay (seconds) for exponential stream reconnect backoff.
    public var reconnectBaseDelay: TimeInterval
    /// Maximum delay (seconds) for exponential stream reconnect backoff.
    public var reconnectMaxDelay: TimeInterval
    /// Pull request event types subscribed to on each pull request.
    public var eventTypes: [PullEventType]

    public init(
        maxRetained: Int = 4,
        idleTTL: TimeInterval = 5 * 60,
        refreshMargin: TimeInterval = 5 * 60,
        quotaBackoff: TimeInterval = 5 * 60,
        reconnectBaseDelay: TimeInterval = 1,
        reconnectMaxDelay: TimeInterval = 30,
        eventTypes: [PullEventType] = PullEventType.pullDefaults
    ) {
        self.maxRetained = max(1, maxRetained)
        self.idleTTL = max(0, idleTTL)
        self.refreshMargin = max(0, refreshMargin)
        self.quotaBackoff = max(0, quotaBackoff)
        self.reconnectBaseDelay = max(0.05, reconnectBaseDelay)
        self.reconnectMaxDelay = max(reconnectBaseDelay, reconnectMaxDelay)
        self.eventTypes = eventTypes
    }
}

/// Transport operations used by `EventSubscriptionPool`, implemented by `GitHubClient` and mockable in tests.
public protocol EventSubscriptionTransport: Sendable {
    var supportsEventStreams: Bool { get }
    func createEventSubscription(
        for ref: PullRef,
        eventTypes: [PullEventType]
    ) async throws -> EventSubscription
    func deleteEventSubscription(id: String) async throws
    func streamEvents(from eventsURL: URL) -> AsyncThrowingStream<GitHubStreamEvent, Error>
}

extension GitHubClient: EventSubscriptionTransport {}

/// Persistent ledger of subscription IDs created and owned by Review Ninja, used to reap orphaned subscriptions
/// after a crash or force-quit without ever touching subscriptions created by other tools.
public protocol EventSubscriptionLedger: Sendable {
    func loadOwned() -> [String: Date]
    func saveOwned(_ owned: [String: Date])
}

/// In-memory ownership ledger, suitable for tests and ephemeral runtimes.
public final class InMemoryEventSubscriptionLedger: EventSubscriptionLedger, @unchecked Sendable {
    private let lock = NSLock()
    private var owned: [String: Date]

    public init(initial: [String: Date] = [:]) {
        self.owned = initial
    }

    public func loadOwned() -> [String: Date] {
        lock.withLock { owned }
    }

    public func saveOwned(_ owned: [String: Date]) {
        lock.withLock { self.owned = owned }
    }
}

/// `UserDefaults`-backed ownership ledger scoped to a non-reversible token/host fingerprint so switching accounts
/// never mixes owned subscription IDs.
public final class UserDefaultsEventSubscriptionLedger: EventSubscriptionLedger, @unchecked Sendable {
    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard, scopeKey: String) {
        self.defaults = defaults
        self.key = "githubEventSubscriptions.owned.\(scopeKey)"
    }

    public func loadOwned() -> [String: Date] {
        guard let raw = defaults.dictionary(forKey: key) as? [String: Double] else { return [:] }
        var result: [String: Date] = [:]
        result.reserveCapacity(raw.count)
        for (id, timestamp) in raw {
            result[id] = Date(timeIntervalSince1970: timestamp)
        }
        return result
    }

    public func saveOwned(_ owned: [String: Date]) {
        if owned.isEmpty {
            defaults.removeObject(forKey: key)
            return
        }
        let encoded = owned.mapValues { $0.timeIntervalSince1970 }
        defaults.set(encoded, forKey: key)
    }
}

/// A reference-counted lease on a pull request's Event Streams subscription.
public struct EventSubscriptionLease: Equatable, Sendable {
    public let id: UUID
    public let ref: PullRef
    public let subscription: EventSubscription
    /// True iff Review Ninja owns this subscription (created via HTTP `201` or present in our ownership ledger).
    public let owned: Bool
}

/// Lifecycle updates emitted by `EventSubscriptionPool.watch(_:)` to the sync layer.
public enum PullStreamUpdate: Sendable {
    /// The SSE stream is live. Perform one catch-up check to cover the no-replay gap and relax ETag polling.
    case connected
    /// GitHub pushed a pull request change event.
    case event(PullStreamEvent)
    /// The stream dropped transiently and is reconnecting with backoff. Resume full-frequency ETag polling.
    case disconnected
    /// Event Streams is unsupported on this host, disabled for this account (`403`), or quota-exhausted (`422`).
    /// Stay on ETag polling silently.
    case unavailable
    /// GitHub rejected the token (`401`). Stop retrying and surface to session auth handling.
    case authFailed(Error)
}

/// Availability state of GitHub Event Streams for the pool's token and API host.
public enum EventStreamAvailability: Equatable, Sendable {
    case unknown
    case available
    case unavailable
    case quotaExhausted(until: Date)
}

/// Read-only diagnostic snapshot of `EventSubscriptionPool` hygiene state.
public struct EventSubscriptionPoolSnapshot: Equatable, Sendable {
    public let availability: EventStreamAvailability
    public let activeLeaseCount: Int
    public let retainedPulls: Set<PullRef>
    public let ownedSubscriptionIDs: Set<String>
    public let isShutDown: Bool
}

/// Manages the lifecycle and hygiene of GitHub Event Streams subscriptions for one authenticated client.
///
/// Enforces five hygiene invariants by construction:
/// 1. **Strict ownership**: only subscriptions created by Review Ninja (`HTTP 201`) or tracked in its persisted
///    ledger are marked owned and ever deleted; `HTTP 200` reused subscriptions from other tools are never deleted.
/// 2. **Close-stream-before-delete**: every active SSE stream is cancelled and awaited before its subscription can
///    be deleted, including during PR switches, eviction, and `shutdown()`.
/// 3. **Bounded pool + LRU + idle TTL**: at most `policy.maxRetained` subscriptions are kept warm, excess idle
///    owned subscriptions are evicted LRU, and idle owned subscriptions expire after `policy.idleTTL`.
/// 4. **Crash orphan reaping**: leftover owned IDs from a previous run are reaped on startup (dropping already
///    expired entries locally without making unnecessary API calls).
/// 5. **Graceful degradation**: non-`github.com` hosts and `403` responses disable Event Streams cleanly for the
///    session; `422` quota errors reclaim idle owned subscriptions first before falling back to ETag polling.
public actor EventSubscriptionPool {
    private struct Entry {
        var subscription: EventSubscription
        var owned: Bool
        var activeLeases: Set<UUID>
        var lastUsedAt: Date
    }

    private let transport: any EventSubscriptionTransport
    private let ledger: any EventSubscriptionLedger
    public let policy: EventSubscriptionPolicy
    private let now: @Sendable () -> Date
    private let sleep: @Sendable (Duration) async throws -> Void
    private let jitter: @Sendable (Double) -> Double

    private var entries: [PullRef: Entry] = [:]
    private var ownedLedger: [String: Date]
    private var availability: EventStreamAvailability
    private var reapedOrphans = false
    private var isShutDown = false
    private var sweeperTask: Task<Void, Never>?
    private var activeWatchers: [UUID: Task<Void, Never>] = [:]
    private var finishedWatchers: Set<UUID> = []

    public init(
        transport: any EventSubscriptionTransport,
        ledger: any EventSubscriptionLedger = InMemoryEventSubscriptionLedger(),
        policy: EventSubscriptionPolicy = EventSubscriptionPolicy(),
        now: @escaping @Sendable () -> Date = Date.init,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        jitter: @escaping @Sendable (Double) -> Double = { base in
            // ±25% jitter to spread reconnects cleanly.
            base * Double.random(in: 0.75...1.25)
        }
    ) {
        self.transport = transport
        self.ledger = ledger
        self.policy = policy
        self.now = now
        self.sleep = sleep
        self.jitter = jitter
        self.ownedLedger = ledger.loadOwned()
        self.availability = transport.supportsEventStreams ? .unknown : .unavailable
    }

    public func snapshot() -> EventSubscriptionPoolSnapshot {
        EventSubscriptionPoolSnapshot(
            availability: availability,
            activeLeaseCount: entries.values.reduce(0) { $0 + $1.activeLeases.count },
            retainedPulls: Set(entries.keys),
            ownedSubscriptionIDs: Set(ownedLedger.keys),
            isShutDown: isShutDown
        )
    }

    // MARK: - Crash / Orphan Reaping

    /// Deletes any subscriptions recorded in our persisted ownership ledger from a previous run that are not
    /// currently tracked in memory. Already-expired entries are pruned locally with zero API calls.
    public func reapOrphansIfNeeded() async {
        guard !reapedOrphans, !isShutDown, transport.supportsEventStreams else { return }
        reapedOrphans = true

        let trackedIDs = Set(entries.values.map(\.subscription.id))
        let candidates = ownedLedger.filter { !trackedIDs.contains($0.key) }
        guard !candidates.isEmpty else { return }

        let currentTime = now()
        var changed = false
        for (id, expiresAt) in candidates {
            if expiresAt <= currentTime {
                ownedLedger.removeValue(forKey: id)
                changed = true
                continue
            }
            if availability == .unavailable || isShutDown { break }
            do {
                try await transport.deleteEventSubscription(id: id)
                ownedLedger.removeValue(forKey: id)
                changed = true
                Logger.network.info("Reaped orphaned event subscription \(id, privacy: .public)")
            } catch let error as GitHubError where error.status == 403 {
                availability = .unavailable
                break
            } catch let error as GitHubError where error.status == 401 {
                break
            } catch {
                Logger.network.debug("Could not reap orphaned event subscription \(id, privacy: .public): \(error)")
            }
        }
        if changed {
            ledger.saveOwned(ownedLedger)
        }
    }

    // MARK: - Lease Acquisition & Release

    /// Acquires a reference-counted lease on a pull request's subscription.
    ///
    /// Returns `nil` when Event Streams is unavailable for this host/account, quota-exhausted, or the pool has
    /// been shut down. Throws `GitHubError` for auth (`401`) or transient transport failures.
    public func acquire(for ref: PullRef) async throws -> EventSubscriptionLease? {
        guard !isShutDown else { return nil }
        guard canAttemptCreate() else { return nil }

        await reapOrphansIfNeeded()
        guard !isShutDown, canAttemptCreate() else { return nil }

        let currentTime = now()

        // Reuse an existing fresh subscription if we already hold one for this PR.
        if var existing = entries[ref] {
            if existing.subscription.expiresAt > currentTime.addingTimeInterval(policy.refreshMargin) {
                let leaseID = UUID()
                existing.activeLeases.insert(leaseID)
                existing.lastUsedAt = currentTime
                entries[ref] = existing
                return EventSubscriptionLease(
                    id: leaseID,
                    ref: ref,
                    subscription: existing.subscription,
                    owned: existing.owned
                )
            }
            // Expiring soon: if no other stream holds it, retire it before creating a fresh one.
            if existing.activeLeases.isEmpty {
                entries.removeValue(forKey: ref)
                await deleteIfOwned(existing.subscription.id, owned: existing.owned)
            }
        }

        // Stay within our self-imposed subscription budget before creating a new one.
        await evictIdleEntries(keepingAtMost: max(0, policy.maxRetained - 1))

        let subscription: EventSubscription
        do {
            subscription = try await createWithQuotaRecovery(for: ref)
        } catch let error as GitHubError where error.status == 403 {
            availability = .unavailable
            Logger.network.info("GitHub Event Streams is not enabled for this account; using ETag polling")
            return nil
        } catch let error as GitHubError where error.status == 422 {
            let backoffUntil = now().addingTimeInterval(policy.quotaBackoff)
            availability = .quotaExhausted(until: backoffUntil)
            Logger.network.notice(
                "GitHub Event Streams returned 422 (\(error.message, privacy: .public)); falling back to ETag polling"
            )
            return nil
        }

        guard !isShutDown else {
            // Pool shut down while POST was in flight; clean up immediately if we created it.
            if subscription.createdByClient {
                try? await transport.deleteEventSubscription(id: subscription.id)
            }
            return nil
        }

        availability = .available
        let owned = subscription.createdByClient || ownedLedger[subscription.id] != nil
        if owned {
            ownedLedger[subscription.id] = subscription.expiresAt
            ledger.saveOwned(ownedLedger)
        }

        // Merge with any concurrent acquire for the same ref so we never lose an active lease.
        let leaseID = UUID()
        if var existing = entries[ref], existing.subscription.id == subscription.id {
            existing.activeLeases.insert(leaseID)
            existing.owned = existing.owned || owned
            existing.lastUsedAt = now()
            entries[ref] = existing
            return EventSubscriptionLease(id: leaseID, ref: ref, subscription: existing.subscription, owned: existing.owned)
        }

        entries[ref] = Entry(
            subscription: subscription,
            owned: owned,
            activeLeases: [leaseID],
            lastUsedAt: now()
        )
        return EventSubscriptionLease(id: leaseID, ref: ref, subscription: subscription, owned: owned)
    }

    /// Releases a previously acquired lease. Callers MUST close their SSE stream before calling `release`.
    ///
    /// - Parameter invalidated: Pass `true` when GitHub reported the subscription is gone (`404` or
    ///   `subscription_ended`) so the dead entry is dropped immediately without sending a redundant `DELETE`.
    public func release(_ lease: EventSubscriptionLease, invalidated: Bool = false) async {
        guard var entry = entries[lease.ref], entry.subscription.id == lease.subscription.id else {
            return
        }
        entry.activeLeases.remove(lease.id)
        entry.lastUsedAt = now()

        if invalidated {
            if entry.activeLeases.isEmpty {
                entries.removeValue(forKey: lease.ref)
                if entry.owned {
                    ownedLedger.removeValue(forKey: entry.subscription.id)
                    ledger.saveOwned(ownedLedger)
                }
            } else {
                entries[lease.ref] = entry
            }
            return
        }

        entries[lease.ref] = entry
        if isShutDown {
            if entry.activeLeases.isEmpty {
                entries.removeValue(forKey: lease.ref)
                await deleteIfOwned(entry.subscription.id, owned: entry.owned)
            }
            return
        }

        await evictIdleEntries(keepingAtMost: policy.maxRetained)
        scheduleSweeperIfNeeded()
    }

    /// Sweeps idle unleased entries whose age exceeded `policy.idleTTL` or that are near/past expiry.
    public func sweepIdle() async {
        let currentTime = now()
        var toDelete: [(PullRef, Entry)] = []
        for (ref, entry) in entries where entry.activeLeases.isEmpty {
            let idleTooLong = currentTime.timeIntervalSince(entry.lastUsedAt) >= policy.idleTTL
            let nearExpiry = entry.subscription.expiresAt <= currentTime.addingTimeInterval(policy.refreshMargin)
            if idleTooLong || nearExpiry {
                toDelete.append((ref, entry))
            }
        }
        for (ref, entry) in toDelete {
            // Re-verify still idle after any await point.
            guard let current = entries[ref],
                current.subscription.id == entry.subscription.id,
                current.activeLeases.isEmpty
            else { continue }
            entries.removeValue(forKey: ref)
            await deleteIfOwned(current.subscription.id, owned: current.owned)
        }
    }

    /// Cancels and awaits every active SSE stream FIRST, then deletes every Review Ninja-owned subscription.
    ///
    /// Safe to call multiple times (e.g. on sign-out and again on app termination).
    public func shutdown() async {
        isShutDown = true
        sweeperTask?.cancel()
        sweeperTask = nil

        // 1. Close every active SSE stream BEFORE issuing any DELETE (per GitHub Event Streams contract).
        let watchers = Array(activeWatchers.values)
        activeWatchers.removeAll()
        for watcher in watchers {
            watcher.cancel()
        }
        for watcher in watchers {
            await watcher.value
        }

        // 2. Delete every remaining tracked owned subscription.
        let tracked = Array(entries.values)
        entries.removeAll()
        var deletedIDs: Set<String> = []
        for entry in tracked where entry.owned {
            deletedIDs.insert(entry.subscription.id)
            await deleteIfOwned(entry.subscription.id, owned: true)
        }

        // 3. Also clean up any remaining live IDs recorded in our ownership ledger.
        let currentTime = now()
        let remaining = ownedLedger.filter { !deletedIDs.contains($0.key) }
        var ledgerChanged = false
        for (id, expiresAt) in remaining {
            if expiresAt <= currentTime {
                ownedLedger.removeValue(forKey: id)
                ledgerChanged = true
                continue
            }
            if transport.supportsEventStreams && availability != .unavailable {
                do {
                    try await transport.deleteEventSubscription(id: id)
                    ownedLedger.removeValue(forKey: id)
                    ledgerChanged = true
                } catch {
                    Logger.network.debug("Could not delete owned subscription \(id, privacy: .public) on shutdown: \(error)")
                }
            }
        }
        if ledgerChanged {
            ledger.saveOwned(ownedLedger)
        }
    }

    // MARK: - Managed Streaming (`watch`)

    /// Watches a pull request via GitHub Event Streams with automatic lease management, stream-before-delete
    /// cleanup, exponential backoff with jitter, and `github.stream.end` handling.
    public nonisolated func watch(_ ref: PullRef) -> AsyncStream<PullStreamUpdate> {
        AsyncStream { continuation in
            let watcherID = UUID()
            let task = Task { [weak self] in
                guard let self else {
                    continuation.finish()
                    return
                }
                await self.runWatchLoop(ref: ref, watcherID: watcherID, continuation: continuation)
                continuation.finish()
            }
            Task { [weak self] in
                await self?.registerWatcher(id: watcherID, task: task)
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    private func registerWatcher(id: UUID, task: Task<Void, Never>) {
        if finishedWatchers.remove(id) != nil { return }
        if isShutDown {
            task.cancel()
            return
        }
        activeWatchers[id] = task
    }

    private func unregisterWatcher(id: UUID) {
        if activeWatchers.removeValue(forKey: id) == nil {
            finishedWatchers.insert(id)
        }
    }

    private func runWatchLoop(
        ref: PullRef,
        watcherID: UUID,
        continuation: AsyncStream<PullStreamUpdate>.Continuation
    ) async {
        defer { unregisterWatcher(id: watcherID) }

        var attempt = 0
        var activeLease: EventSubscriptionLease?

        while !Task.isCancelled && !isShutDown {
            // Acquire or reuse a fresh lease.
            if let current = activeLease,
                current.subscription.expiresAt <= now().addingTimeInterval(policy.refreshMargin)
            {
                activeLease = nil
                await release(current, invalidated: false)
            }

            if activeLease == nil {
                do {
                    guard let lease = try await acquire(for: ref) else {
                        continuation.yield(.unavailable)
                        return
                    }
                    activeLease = lease
                } catch is CancellationError {
                    break
                } catch let error as GitHubError where error.status == 401 {
                    continuation.yield(.authFailed(error))
                    return
                } catch {
                    continuation.yield(.disconnected)
                    let delay = reconnectDelay(attempt: attempt, retryAfter: (error as? GitHubError)?.retryAfter)
                    attempt += 1
                    guard await sleepForReconnect(delay) else { break }
                    continue
                }
            }

            guard let lease = activeLease else { break }

            // Run the SSE stream in a dedicated child task so cancellation ALWAYS closes the stream before we
            // release (or potentially delete) the subscription.
            struct StreamAttemptResult: Sendable {
                var wasConnected = false
                var endOutcome: StreamEndOutcome?
                var error: (any Error)?
            }

            let transport = self.transport
            let eventsURL = lease.subscription.eventsURL

            let streamTask = Task<StreamAttemptResult, Never> {
                var result = StreamAttemptResult()
                let stream = transport.streamEvents(from: eventsURL)
                do {
                    for try await item in stream {
                        if Task.isCancelled { break }
                        switch item {
                        case .opened:
                            result.wasConnected = true
                            continuation.yield(.connected)
                        case .change(let event):
                            continuation.yield(.event(event))
                        case .ended(let outcome):
                            result.endOutcome = outcome
                        }
                        if result.endOutcome != nil { break }
                    }
                } catch is CancellationError {
                    // Normal cancellation.
                } catch {
                    result.error = error
                }
                return result
            }

            let result = await withTaskCancellationHandler {
                await streamTask.value
            } onCancel: {
                streamTask.cancel()
            }

            if result.wasConnected {
                attempt = 0
            }

            if Task.isCancelled || isShutDown {
                break
            }

            // Interpret why the stream ended.
            if let outcome = result.endOutcome {
                switch outcome {
                case .subscriptionEnded:
                    if let current = activeLease {
                        activeLease = nil
                        await release(current, invalidated: true)
                    }
                case .reconnect, .other:
                    break
                }
            } else if let ghError = result.error as? GitHubError {
                switch ghError.status {
                case 401:
                    if let current = activeLease {
                        activeLease = nil
                        await release(current, invalidated: false)
                    }
                    continuation.yield(.authFailed(ghError))
                    return
                case 403:
                    availability = .unavailable
                    if let current = activeLease {
                        activeLease = nil
                        await release(current, invalidated: false)
                    }
                    continuation.yield(.unavailable)
                    return
                case 404:
                    if let current = activeLease {
                        activeLease = nil
                        await release(current, invalidated: true)
                    }
                default:
                    break
                }
            }

            if result.wasConnected {
                continuation.yield(.disconnected)
            }

            let delay = reconnectDelay(attempt: attempt, retryAfter: (result.error as? GitHubError)?.retryAfter)
            attempt += 1
            guard await sleepForReconnect(delay) else { break }
        }

        if let current = activeLease {
            activeLease = nil
            await release(current, invalidated: false)
        }
    }

    // MARK: - Internal Hygiene Helpers

    private func canAttemptCreate() -> Bool {
        switch availability {
        case .unknown, .available:
            return true
        case .unavailable:
            return false
        case .quotaExhausted(let until):
            if now() >= until {
                availability = .unknown
                return true
            }
            return false
        }
    }

    private func createWithQuotaRecovery(for ref: PullRef) async throws -> EventSubscription {
        do {
            return try await transport.createEventSubscription(for: ref, eventTypes: policy.eventTypes)
        } catch let error as GitHubError where error.status == 422 {
            // Reclaim any idle owned subscriptions we hold and retry once before giving up to polling.
            let reclaimed = await evictAllIdleOwnedEntries()
            guard reclaimed > 0, !isShutDown else { throw error }
            return try await transport.createEventSubscription(for: ref, eventTypes: policy.eventTypes)
        }
    }

    private func evictIdleEntries(keepingAtMost limit: Int) async {
        while entries.count > limit {
            let idleCandidate = entries
                .filter { $0.value.activeLeases.isEmpty }
                .min { lhs, rhs in lhs.value.lastUsedAt < rhs.value.lastUsedAt }
            guard let (ref, entry) = idleCandidate else { break }
            entries.removeValue(forKey: ref)
            await deleteIfOwned(entry.subscription.id, owned: entry.owned)
        }
    }

    private func evictAllIdleOwnedEntries() async -> Int {
        let idleOwned = entries
            .filter { $0.value.activeLeases.isEmpty && $0.value.owned }
            .sorted { $0.value.lastUsedAt < $1.value.lastUsedAt }
        var deleted = 0
        for (ref, entry) in idleOwned {
            guard let current = entries[ref],
                current.subscription.id == entry.subscription.id,
                current.activeLeases.isEmpty,
                current.owned
            else { continue }
            entries.removeValue(forKey: ref)
            await deleteIfOwned(current.subscription.id, owned: true)
            deleted += 1
        }
        return deleted
    }

    private func deleteIfOwned(_ id: String, owned: Bool) async {
        guard owned else { return }
        do {
            try await transport.deleteEventSubscription(id: id)
            ownedLedger.removeValue(forKey: id)
            ledger.saveOwned(ownedLedger)
        } catch {
            // Leave in ownedLedger if transient so startup reaping or shutdown can clean it up.
            Logger.network.debug("Could not delete owned event subscription \(id, privacy: .public): \(error)")
        }
    }

    private func scheduleSweeperIfNeeded() {
        guard !isShutDown, policy.idleTTL > 0 else { return }
        guard sweeperTask == nil else { return }
        guard entries.values.contains(where: { $0.activeLeases.isEmpty }) else { return }

        let interval = max(1.0, min(60.0, policy.idleTTL / 2))
        sweeperTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                do {
                    try await self.sleep(.seconds(interval))
                } catch {
                    return
                }
                await self.sweepIdle()
                if await !self.hasIdleEntries() {
                    await self.clearSweeper()
                    return
                }
            }
        }
    }

    private func hasIdleEntries() -> Bool {
        entries.values.contains { $0.activeLeases.isEmpty }
    }

    private func clearSweeper() {
        sweeperTask = nil
    }

    private func reconnectDelay(attempt: Int, retryAfter: TimeInterval?) -> TimeInterval {
        if let retryAfter, retryAfter > 0 {
            return min(retryAfter, max(policy.reconnectMaxDelay, retryAfter))
        }
        let exponent = min(attempt, 6)
        let raw = min(policy.reconnectBaseDelay * pow(2.0, Double(exponent)), policy.reconnectMaxDelay)
        return max(0.05, jitter(raw))
    }

    private func sleepForReconnect(_ seconds: TimeInterval) async -> Bool {
        do {
            try await sleep(.milliseconds(Int64(seconds * 1000)))
            return !Task.isCancelled && !isShutDown
        } catch {
            return false
        }
    }
}
