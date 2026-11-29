import Foundation
import Testing

@testable import ReviewCore

private final class DummyTabs {
    var cost: UInt64
    var tornDown = false

    init(cost: UInt64) {
        self.cost = cost
    }
}

@Suite struct PreviewTabCacheTests {
    @Test func retainsEntriesAcrossSwitchesUntilMaxAgePasses() {
        var clock = Date(timeIntervalSince1970: 1_000_000)
        var evicted: [String] = []
        let cache = PreviewTabCache<String, DummyTabs>(
            maxAge: 3 * 24 * 60 * 60,
            memoryCapBytes: 1_000,
            now: { clock },
            costBytes: \.cost,
            onEvict: { key, tabs in
                tabs.tornDown = true
                evicted.append(key)
            }
        )

        let pr1 = DummyTabs(cost: 100)
        let pr2 = DummyTabs(cost: 100)
        cache.set(pr1, for: "pr#1", activeKey: "pr#1")

        clock.addTimeInterval(2 * 24 * 60 * 60)
        cache.set(pr2, for: "pr#2", activeKey: "pr#2")
        #expect(cache.get("pr#1", activeKey: "pr#1") === pr1)
        #expect(evicted.isEmpty)

        // Advance past 3 days since pr#2 was last accessed (pr#1 was just refreshed above).
        clock.addTimeInterval(3 * 24 * 60 * 60 + 1)
        cache.prune(excluding: nil)
        #expect(evicted.sorted() == ["pr#1", "pr#2"])
        #expect(pr1.tornDown && pr2.tornDown)
        #expect(cache.count == 0)
    }

    @Test func expiredEntryIsNotReturnedEvenWhenRequestedDirectly() {
        var clock = Date(timeIntervalSince1970: 1_000_000)
        var evicted: [String] = []
        let cache = PreviewTabCache<String, DummyTabs>(
            maxAge: 3 * 24 * 60 * 60,
            memoryCapBytes: 1_000,
            now: { clock },
            costBytes: \.cost,
            onEvict: { key, _ in evicted.append(key) }
        )

        cache.set(DummyTabs(cost: 100), for: "pr#1", activeKey: "pr#1")
        clock.addTimeInterval(3 * 24 * 60 * 60)

        #expect(cache.get("pr#1", activeKey: "pr#1") == nil)
        #expect(evicted == ["pr#1"])
    }

    @Test func evictsLeastRecentlyUsedEntriesWhenMemoryCapIsExceeded() {
        var clock = Date(timeIntervalSince1970: 1_000_000)
        var evicted: [String] = []
        let cache = PreviewTabCache<String, DummyTabs>(
            maxAge: 3 * 24 * 60 * 60,
            memoryCapBytes: 250,
            now: { clock },
            costBytes: \.cost,
            onEvict: { key, tabs in
                tabs.tornDown = true
                evicted.append(key)
            }
        )

        let pr1 = DummyTabs(cost: 100)
        let pr2 = DummyTabs(cost: 100)
        let pr3 = DummyTabs(cost: 100)

        cache.set(pr1, for: "pr#1", activeKey: "pr#1")
        clock.addTimeInterval(10)
        cache.set(pr2, for: "pr#2", activeKey: "pr#2")
        clock.addTimeInterval(10)
        // Touch pr#1 so pr#2 becomes the least-recently-used entry.
        _ = cache.get("pr#1", activeKey: "pr#1")
        clock.addTimeInterval(10)
        cache.set(pr3, for: "pr#3", activeKey: "pr#3")

        #expect(evicted == ["pr#2"])
        #expect(pr2.tornDown)
        #expect(cache.contains("pr#1"))
        #expect(cache.contains("pr#3"))
        #expect(!cache.contains("pr#2"))
    }

    @Test func accountsForBaselineMemoryAndNeverEvictsActiveEntry() {
        var baseline: UInt64 = 100
        var evicted: [String] = []
        let cache = PreviewTabCache<String, DummyTabs>(
            maxAge: 3 * 24 * 60 * 60,
            memoryCapBytes: 250,
            baselineBytes: { baseline },
            costBytes: \.cost,
            onEvict: { key, _ in evicted.append(key) }
        )

        let pr1 = DummyTabs(cost: 80)
        let pr2 = DummyTabs(cost: 80)
        cache.set(pr1, for: "pr#1", activeKey: "pr#1")
        cache.set(pr2, for: "pr#2", activeKey: "pr#2")

        // 100 baseline + 80 + 80 = 260 > 250 -> evicts inactive pr#1.
        #expect(evicted == ["pr#1"])
        #expect(cache.contains("pr#2"))

        // Even when baseline exceeds cap alone, the active PR stays alive.
        baseline = 500
        cache.prune(excluding: "pr#2")
        #expect(cache.contains("pr#2"))

        // Under critical pressure (cap 0), background entries are cleared while active stays.
        let pr3 = DummyTabs(cost: 80)
        cache.set(pr3, for: "pr#3", activeKey: "pr#3")
        #expect(evicted == ["pr#1", "pr#2"])
        #expect(cache.contains("pr#3"))
    }

    @Test func enforcesMemoryCapWhenAnExistingEntryGrows() {
        var evicted: [String] = []
        let cache = PreviewTabCache<String, DummyTabs>(
            maxAge: 3 * 24 * 60 * 60,
            memoryCapBytes: 240,
            costBytes: \.cost,
            onEvict: { key, _ in evicted.append(key) }
        )

        let pr1 = DummyTabs(cost: 80)
        let pr2 = DummyTabs(cost: 80)
        cache.set(pr1, for: "pr#1", activeKey: "pr#1")
        cache.set(pr2, for: "pr#2", activeKey: "pr#2")
        #expect(evicted.isEmpty)

        // Opening two more tabs inside pr#2 pushes total to 320 > 240.
        pr2.cost = 240
        cache.touch("pr#2", activeKey: "pr#2")
        #expect(evicted == ["pr#1"])
        #expect(cache.contains("pr#2"))
    }

    @Test func defaultMemoryCapClampsToBounds() {
        let gib: UInt64 = 1024 * 1024 * 1024
        let mib: UInt64 = 1024 * 1024
        #expect(PreviewTabCache<String, DummyTabs>.defaultMemoryCap(physicalMemory: 4 * gib) == 512 * mib)
        #expect(PreviewTabCache<String, DummyTabs>.defaultMemoryCap(physicalMemory: 8 * gib) == 512 * mib)
        #expect(PreviewTabCache<String, DummyTabs>.defaultMemoryCap(physicalMemory: 16 * gib) == 1024 * mib)
        #expect(PreviewTabCache<String, DummyTabs>.defaultMemoryCap(physicalMemory: 64 * gib) == 1024 * mib)
    }
}
