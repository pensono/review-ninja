import Foundation

/// Pull requests the viewer pinned or opened lately, kept as the summaries last seen
/// so they show at once; GitHub's current state replaces them when it arrives.
public struct SavedPulls: Codable, Equatable, Sendable {
    /// In the order they were pinned.
    public var pinned: [PullSummary] = []
    /// Most recently opened first.
    public var recent: [PullSummary] = []

    /// Recents shown; more are kept so unpinning one can bring it back.
    public static let recentShown = 5
    static let recentKept = 15

    public init(pinned: [PullSummary] = [], recent: [PullSummary] = []) {
        self.pinned = pinned
        self.recent = recent
    }

    public func isPinned(_ id: String) -> Bool {
        pinned.contains { $0.id == id }
    }

    /// Recents to show: pinned ones are already listed above them.
    public var shownRecents: [PullSummary] {
        Array(recent.filter { !isPinned($0.id) }.prefix(Self.recentShown))
    }

    /// An inbox section without the pinned pull requests, which are already listed above it.
    public func withoutPinned(_ section: InboxSection) -> InboxSection {
        var shown = section
        shown.pulls = section.pulls.filter { !isPinned($0.id) }
        shown.total = max(0, section.total - (section.pulls.count - shown.pulls.count))
        return shown
    }

    /// Every remembered pull request's id, once each.
    public var ids: [String] {
        Array(Set((pinned + recent).map(\.id))).sorted()
    }

    public func visiting(_ pull: PullSummary) -> SavedPulls {
        SavedPulls(
            pinned: pinned.map { $0.id == pull.id ? pull : $0 },
            recent: Array(([pull] + recent.filter { $0.id != pull.id }).prefix(Self.recentKept)))
    }

    public func togglingPin(_ pull: PullSummary) -> SavedPulls {
        SavedPulls(pinned: isPinned(pull.id) ? pinned.filter { $0.id != pull.id } : pinned + [pull], recent: recent)
    }

    /// Places the pinned pull requests with these ids first, in this order, leaving any others after them.
    public func reorderingPins(_ order: [String]) -> SavedPulls {
        let byID = Dictionary(pinned.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        let placed = order.compactMap { byID[$0] }
        let seen = Set(placed.map(\.id))
        return SavedPulls(pinned: placed + pinned.filter { !seen.contains($0.id) }, recent: recent)
    }

    /// Replaces remembered summaries with fresher ones, leaving any GitHub did not return.
    public func refreshed(with fresh: [PullSummary]) -> SavedPulls {
        let byID = Dictionary(fresh.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        return SavedPulls(pinned: pinned.map { byID[$0.id] ?? $0 }, recent: recent.map { byID[$0.id] ?? $0 })
    }
}
