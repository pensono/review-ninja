import Foundation

/// Either a GitHub pull request or a Cursor session remembered in Pinned or Recents.
public enum SavedItem: Equatable, Sendable, Identifiable, Codable {
    case pull(PullSummary)
    case session(CursorSession)

    public var id: String {
        switch self {
        case .pull(let pull): pull.id
        case .session(let session): session.savedID
        }
    }

    public var ref: PullRef {
        switch self {
        case .pull(let pull): pull.ref
        case .session(let session): .session(session.id)
        }
    }

    public var title: String {
        switch self {
        case .pull(let pull): pull.title
        case .session(let session): session.name
        }
    }

    public var pullSummary: PullSummary? {
        if case .pull(let pull) = self { pull } else { nil }
    }

    public var cursorSession: CursorSession? {
        if case .session(let session) = self { session } else { nil }
    }

    private enum CodingKeys: String, CodingKey {
        case kind, session
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if try container.decodeIfPresent(String.self, forKey: .kind) == "session" {
            self = .session(try container.decode(CursorSession.self, forKey: .session))
        } else {
            self = .pull(try PullSummary(from: decoder))
        }
    }

    public func encode(to encoder: Encoder) throws {
        switch self {
        case .pull(let pull):
            try pull.encode(to: encoder)
        case .session(let session):
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode("session", forKey: .kind)
            try container.encode(session, forKey: .session)
        }
    }
}

/// Pull requests and Cursor sessions the viewer pinned or opened lately, kept as last seen
/// so they show at once; fresh data replaces them when it arrives.
public struct SavedPulls: Codable, Equatable, Sendable {
    /// In the order they were pinned.
    public var pinned: [SavedItem] = []
    /// Most recently opened first.
    public var recent: [SavedItem] = []

    /// Recents shown; more are kept so unpinning one can bring it back.
    public static let recentShown = 5
    static let recentKept = 15

    public init(pinned: [SavedItem] = [], recent: [SavedItem] = []) {
        self.pinned = pinned
        self.recent = recent
    }

    public init(pinned: [PullSummary], recent: [PullSummary] = []) {
        self.pinned = pinned.map(SavedItem.pull)
        self.recent = recent.map(SavedItem.pull)
    }

    public func isPinned(_ id: String) -> Bool {
        pinned.contains { $0.id == id }
    }

    public func isSessionPinned(_ sessionID: String) -> Bool {
        isPinned(CursorSession.savedID(for: sessionID))
    }

    public var pinnedPulls: [PullSummary] { pinned.compactMap(\.pullSummary) }
    public var recentPulls: [PullSummary] { recent.compactMap(\.pullSummary) }

    /// A remembered session by its Cursor session id, when pinned or recent.
    public func session(for id: String) -> CursorSession? {
        (pinned + recent).compactMap(\.cursorSession).first { $0.id == id }
    }

    /// Recents to show: pinned ones are already listed above them.
    public var shownRecents: [SavedItem] {
        Array(recent.filter { !isPinned($0.id) }.prefix(Self.recentShown))
    }

    /// An inbox section without the pinned pull requests, which are already listed above it.
    public func withoutPinned(_ section: InboxSection) -> InboxSection {
        var shown = section
        shown.pulls = section.pulls.filter { !isPinned($0.id) }
        shown.total = max(0, section.total - (section.pulls.count - shown.pulls.count))
        return shown
    }

    /// Sessions without those pinned above them.
    public func withoutPinned(_ sessions: [CursorSession]) -> [CursorSession] {
        sessions.filter { !isSessionPinned($0.id) }
    }

    /// Every remembered GitHub pull request's id, once each (sessions are excluded).
    public var ids: [String] {
        Array(Set((pinnedPulls + recentPulls).map(\.id))).sorted()
    }

    public func visiting(_ item: SavedItem) -> SavedPulls {
        SavedPulls(
            pinned: pinned.map { $0.id == item.id ? item : $0 },
            recent: Array(([item] + recent.filter { $0.id != item.id }).prefix(Self.recentKept)))
    }

    public func visiting(_ pull: PullSummary) -> SavedPulls { visiting(.pull(pull)) }
    public func visiting(_ session: CursorSession) -> SavedPulls { visiting(.session(session)) }

    public func togglingPin(_ item: SavedItem) -> SavedPulls {
        SavedPulls(pinned: isPinned(item.id) ? pinned.filter { $0.id != item.id } : pinned + [item], recent: recent)
    }

    public func togglingPin(_ pull: PullSummary) -> SavedPulls { togglingPin(.pull(pull)) }
    public func togglingPin(_ session: CursorSession) -> SavedPulls { togglingPin(.session(session)) }

    /// Places the pinned items with these ids first, in this order, leaving any others after them.
    public func reorderingPins(_ order: [String]) -> SavedPulls {
        let byID = Dictionary(pinned.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        let placed = order.compactMap { byID[$0] }
        let seen = Set(placed.map(\.id))
        return SavedPulls(pinned: placed + pinned.filter { !seen.contains($0.id) }, recent: recent)
    }

    /// Replaces remembered pull request summaries with fresher ones, leaving sessions and any GitHub did not return.
    public func refreshed(with fresh: [PullSummary]) -> SavedPulls {
        let byID = Dictionary(fresh.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        let update: (SavedItem) -> SavedItem = { item in
            if case .pull(let pull) = item, let newer = byID[pull.id] { return .pull(newer) }
            return item
        }
        return SavedPulls(pinned: pinned.map(update), recent: recent.map(update))
    }

    /// Updates the remembered title of `ref` in both pinned and recent lists.
    public func renaming(_ ref: PullRef, to title: String) -> SavedPulls {
        let update: (SavedItem) -> SavedItem = { item in
            guard case .pull(var pull) = item, pull.ref == ref else { return item }
            pull.title = title
            return .pull(pull)
        }
        return SavedPulls(pinned: pinned.map(update), recent: recent.map(update))
    }

    /// Replaces remembered Cursor sessions with fresher ones, leaving pull requests and any Cursor did not return.
    public func refreshed(withSessions fresh: [CursorSession]) -> SavedPulls {
        let byID = Dictionary(fresh.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        let update: (SavedItem) -> SavedItem = { item in
            if case .session(let session) = item, let newer = byID[session.id] { return .session(newer) }
            return item
        }
        return SavedPulls(pinned: pinned.map(update), recent: recent.map(update))
    }

    /// Promotes any pinned or recent Cursor session whose branch now has an open pull request in `pulls`,
    /// keeping the session's position and dropping duplicates if that pull request is already listed.
    public func coalescingSessions(with pulls: [PullSummary]) -> SavedPulls {
        let open = pulls.filter { $0.state == .open && $0.headRefName != nil }
        guard !open.isEmpty else { return self }

        func coalesce(_ items: [SavedItem]) -> [SavedItem] {
            var seen: Set<String> = []
            var out: [SavedItem] = []
            out.reserveCapacity(items.count)
            for item in items {
                let resolved: SavedItem
                if case .session(let session) = item, let match = open.first(where: { session.matches($0) }) {
                    resolved = .pull(match)
                } else {
                    resolved = item
                }
                if seen.insert(resolved.id).inserted {
                    out.append(resolved)
                }
            }
            return out
        }

        return SavedPulls(pinned: coalesce(pinned), recent: coalesce(recent))
    }
}
