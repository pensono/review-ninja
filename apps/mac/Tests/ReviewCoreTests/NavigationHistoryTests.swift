import Testing

@testable import ReviewCore

@Suite struct NavigationHistoryTests {
    @Test func visitsAndNavigatesBackAndForward() {
        var history = NavigationHistory<Int>()
        #expect(!history.canGoBack)
        #expect(!history.canGoForward)

        history.visit(1)
        #expect(history.current == 1)
        #expect(!history.canGoBack)

        history.visit(1) // duplicate current is a no-op
        #expect(!history.canGoBack)

        history.visit(2)
        history.visit(3)
        #expect(history.current == 3)
        #expect(history.previousItem == 2)
        #expect(history.canGoBack)
        #expect(!history.canGoForward)

        #expect(history.goBack() == 2)
        #expect(history.current == 2)
        #expect(history.previousItem == 1)
        #expect(history.nextItem == 3)

        #expect(history.goBack() == 1)
        #expect(!history.canGoBack)
        #expect(history.canGoForward)

        #expect(history.goForward() == 2)
        #expect(history.current == 2)

        // Visiting a new branch clears forward history.
        history.visit(4)
        #expect(history.current == 4)
        #expect(!history.canGoForward)
        #expect(history.back == [1, 2])
    }

    @Test func skipsUnreachableEntriesWithoutCorruptingCurrent() {
        var history = NavigationHistory<Int>()
        history.visit(1)
        history.visit(2)
        history.visit(3)

        #expect(history.goBack { $0 != 2 } == 1)
        #expect(history.current == 1)
        #expect(history.forward == [3])

        // If all forward entries are unreachable, current remains intact.
        #expect(history.goForward { _ in false } == nil)
        #expect(history.current == 1)
        #expect(!history.canGoForward)
    }

    @Test func enforcesBackStackLimit() {
        var history = NavigationHistory<Int>(limit: 3)
        for i in 1...6 {
            history.visit(i)
        }
        #expect(history.current == 6)
        #expect(history.back == [3, 4, 5])

        history.clear()
        #expect(history.current == nil)
        #expect(history.back.isEmpty)
        #expect(history.forward.isEmpty)
    }

    @Test func recordsTriageAlongsidePullRequests() {
        let pr1 = PullRef(owner: "acme", repo: "app", number: 1)
        let pr2 = PullRef(owner: "acme", repo: "app", number: 2)
        var history = NavigationHistory<NavigationLocation>()

        history.visit(.pull(pr1))
        history.visit(.triage)
        history.visit(.triage) // duplicate triage visit is a no-op
        history.visit(.pull(pr2))

        #expect(history.current == .pull(pr2))
        #expect(history.goBack() == .triage)
        #expect(history.goBack() == .pull(pr1))
        #expect(history.goForward() == .triage)
        #expect(history.goForward() == .pull(pr2))
    }
}
