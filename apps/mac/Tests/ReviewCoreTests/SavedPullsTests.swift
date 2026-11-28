import Foundation
import Testing

@testable import ReviewCore

private func pull(_ id: String, _ title: String? = nil) -> PullSummary {
    PullSummary(
        id: id, ref: PullRef(owner: "o", repo: "r", number: 1), title: title ?? id, url: nil, state: .open,
        isDraft: false, author: nil, createdAt: .distantPast, updatedAt: .distantPast, reviewDecision: nil,
        checkState: nil)
}

@Suite struct SavedPullsTests {
    @Test func putsAVisitFirstInRecentsOnceRefreshingAPinnedCopy() {
        let saved = SavedPulls(pinned: [pull("a", "old")])
            .visiting(pull("a")).visiting(pull("b")).visiting(pull("a", "new"))
        #expect(saved.recent.map(\.id) == ["a", "b"])
        #expect(saved.pinned.map(\.title) == ["new"])
    }

    @Test func pinsToTheEndAndUnpinsWhenPinnedAlready() {
        let saved = SavedPulls().togglingPin(pull("a")).togglingPin(pull("b"))
        #expect(saved.pinned.map(\.id) == ["a", "b"])
        #expect(saved.togglingPin(pull("a")).pinned.map(\.id) == ["b"])
    }

    @Test func reordersPinnedPullRequests() {
        let saved = SavedPulls(pinned: ["a", "b", "c", "d"].map { pull($0) })
        #expect(saved.reorderingPins(["c", "a", "b", "d"]).pinned.map(\.id) == ["c", "a", "b", "d"])
        // A collapsed list only drags among its shown prefix, leaving the rest in order behind it.
        #expect(saved.reorderingPins(["b", "a"]).pinned.map(\.id) == ["b", "a", "c", "d"])
        #expect(saved.reorderingPins(["missing", "d", "a"]).pinned.map(\.id) == ["d", "a", "b", "c"])
    }

    @Test func replacesSummariesGitHubReturnedAndKeepsTheRest() {
        let saved = SavedPulls(pinned: [pull("a", "old")], recent: [pull("b", "old"), pull("a", "old")])
            .refreshed(with: [pull("a", "new")])
        #expect(saved.pinned.map(\.title) == ["new"])
        #expect(saved.recent.map(\.title) == ["old", "new"])
    }

    @Test func showsAFewRecentsLeavingOutPinnedOnes() {
        let recent = ["a", "b", "c", "d", "e", "f", "g"].map { pull($0) }
        #expect(SavedPulls(pinned: [pull("b")], recent: recent).shownRecents.map(\.id) == ["a", "c", "d", "e", "f"])
        #expect(SavedPulls(pinned: [], recent: recent).shownRecents.count == SavedPulls.recentShown)
    }

    @Test func leavesPinnedOnesOutOfInboxSections() {
        let section = InboxSection(id: "reviewRequested", total: 10, pulls: ["a", "b", "c"].map { pull($0) })
        let shown = SavedPulls(pinned: [pull("b"), pull("z")]).withoutPinned(section)
        #expect(shown.pulls.map(\.id) == ["a", "c"])
        #expect(shown.total == 9)
    }

    @Test func pinsReordersVisitsAndRefreshesSessionsAlongsidePulls() throws {
        let session = CursorSession(id: "s1", name: "Old session", project: "app", branch: "feat")
        let updated = CursorSession(id: "s1", name: "New session", project: "app", branch: "feat")
        let saved = SavedPulls()
            .togglingPin(pull("a"))
            .togglingPin(session)
            .visiting(session)
        #expect(saved.isPinned(pull("a").id))
        #expect(saved.isSessionPinned("s1"))
        #expect(saved.ids == ["a"])
        #expect(saved.shownRecents.isEmpty)
        #expect(saved.withoutPinned([session, CursorSession(id: "s2", name: "Other")]).map(\.id) == ["s2"])

        let reordered = saved.reorderingPins([session.savedID, "a"])
        #expect(reordered.pinned.map(\.id) == [session.savedID, "a"])

        let refreshed = reordered.refreshed(withSessions: [updated])
        #expect(refreshed.pinned.first?.title == "New session")
        #expect(refreshed.recent.first?.title == "New session")

        let data = try JSONEncoder().encode(refreshed)
        #expect(try JSONDecoder().decode(SavedPulls.self, from: data) == refreshed)
    }

    @Test func survivesASaveAndLoad() throws {
        let saved = SavedPulls(pinned: [pull("a")], recent: [pull("b")])
        let data = try JSONEncoder().encode(saved)
        #expect(try JSONDecoder().decode(SavedPulls.self, from: data) == saved)
    }
}
