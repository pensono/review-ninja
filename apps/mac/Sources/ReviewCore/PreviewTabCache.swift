import Foundation

/// Retains live preview tab groups in memory across pull request switches until they go unused for a few days
/// or memory usage exceeds a cap, evicting least-recently-used background entries first.
public final class PreviewTabCache<Key: Hashable, Value> {
    public static var defaultMaxAge: TimeInterval { 3 * 24 * 60 * 60 }
    public static var estimatedBytesPerLoadedTab: UInt64 { 80 * 1024 * 1024 }

    /// Caps preview retention at 1/16 of physical RAM, clamped between 512 MiB and 1 GiB.
    public static func defaultMemoryCap(physicalMemory: UInt64) -> UInt64 {
        let minCap: UInt64 = 512 * 1024 * 1024
        let maxCap: UInt64 = 1024 * 1024 * 1024
        return min(max(physicalMemory / 16, minCap), maxCap)
    }

    private struct Entry {
        var value: Value
        var lastAccessedAt: Date
        var accessTick: UInt64
    }

    public let maxAge: TimeInterval
    public let memoryCapBytes: UInt64

    private let now: () -> Date
    private let baselineBytes: () -> UInt64
    private let costBytes: (Value) -> UInt64
    private let onEvict: (Key, Value) -> Void

    private var entries: [Key: Entry] = [:]
    private var tick: UInt64 = 0

    public init(
        maxAge: TimeInterval = defaultMaxAge,
        memoryCapBytes: UInt64 = defaultMemoryCap(physicalMemory: ProcessInfo.processInfo.physicalMemory),
        now: @escaping () -> Date = Date.init,
        baselineBytes: @escaping () -> UInt64 = { 0 },
        costBytes: @escaping (Value) -> UInt64,
        onEvict: @escaping (Key, Value) -> Void = { _, _ in }
    ) {
        self.maxAge = maxAge
        self.memoryCapBytes = memoryCapBytes
        self.now = now
        self.baselineBytes = baselineBytes
        self.costBytes = costBytes
        self.onEvict = onEvict
    }

    public var count: Int { entries.count }

    public var values: [Value] { entries.values.map(\.value) }

    public var estimatedStoredBytes: UInt64 {
        entries.values.reduce(0) { $0 &+ costBytes($1.value) }
    }

    public func contains(_ key: Key) -> Bool {
        entries[key] != nil
    }

    /// Returns the cached value without refreshing its access time, or nil if absent or expired.
    public func peek(_ key: Key) -> Value? {
        guard let entry = entries[key] else { return nil }
        if isExpired(entry, at: now()) {
            evict(key)
            return nil
        }
        return entry.value
    }

    /// Returns the cached value if still fresh, marks it as recently used, and enforces age and memory limits.
    public func get(_ key: Key, activeKey: Key? = nil) -> Value? {
        let currentTime = now()
        if let existing = entries[key], isExpired(existing, at: currentTime) {
            evict(key)
            prune(excluding: activeKey)
            return nil
        }
        guard var entry = entries[key] else {
            prune(excluding: activeKey)
            return nil
        }
        tick &+= 1
        entry.lastAccessedAt = currentTime
        entry.accessTick = tick
        entries[key] = entry
        prune(excluding: activeKey ?? key)
        return entry.value
    }

    /// Stores a value under `key`, replacing any prior value, and enforces age and memory limits.
    public func set(_ value: Value, for key: Key, activeKey: Key? = nil) {
        if let previous = entries.removeValue(forKey: key) {
            onEvict(key, previous.value)
        }
        tick &+= 1
        entries[key] = Entry(value: value, lastAccessedAt: now(), accessTick: tick)
        prune(excluding: activeKey ?? key)
    }

    /// Refreshes `key`'s recency if cached and enforces age and memory limits.
    public func touch(_ key: Key, activeKey: Key? = nil) {
        if var entry = entries[key] {
            tick &+= 1
            entry.lastAccessedAt = now()
            entry.accessTick = tick
            entries[key] = entry
        }
        prune(excluding: activeKey)
    }

    /// Evicts entries older than `maxAge`, then evicts least-recently-used entries until total memory fits
    /// under the cap. `protectedKey` is never evicted while in active use.
    public func prune(excluding protectedKey: Key? = nil, memoryCapOverride: UInt64? = nil) {
        let currentTime = now()
        let expiredKeys = entries.compactMap { key, entry in
            key != protectedKey && isExpired(entry, at: currentTime) ? key : nil
        }
        for key in expiredKeys {
            evict(key)
        }

        let cap = memoryCapOverride ?? memoryCapBytes
        var total = baselineBytes() &+ estimatedStoredBytes
        while total > cap {
            guard
                let victim = entries
                    .filter({ $0.key != protectedKey })
                    .min(by: { lhs, rhs in
                        if lhs.value.lastAccessedAt != rhs.value.lastAccessedAt {
                            return lhs.value.lastAccessedAt < rhs.value.lastAccessedAt
                        }
                        return lhs.value.accessTick < rhs.value.accessTick
                    })
            else { break }

            let victimCost = costBytes(victim.value.value)
            evict(victim.key)
            total = total > victimCost ? total - victimCost : baselineBytes() &+ estimatedStoredBytes
        }
    }

    public func remove(_ key: Key) {
        evict(key)
    }

    public func removeAll() {
        let snapshot = entries
        entries.removeAll()
        for (key, entry) in snapshot {
            onEvict(key, entry.value)
        }
    }

    private func isExpired(_ entry: Entry, at currentTime: Date) -> Bool {
        currentTime.timeIntervalSince(entry.lastAccessedAt) >= maxAge
    }

    private func evict(_ key: Key) {
        guard let removed = entries.removeValue(forKey: key) else { return }
        onEvict(key, removed.value)
    }
}
