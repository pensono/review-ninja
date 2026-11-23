import Testing

@testable import ReviewCore

struct SuggestionsTests {
    let repos = ["acme/web", "acme/api", "other/acme-tools", "acme/webhooks"]

    @Test func takesTheEntryAfterTheLastComma() {
        #expect(typedEntry("alice, bo") == "bo")
        #expect(typedEntry("ali") == "ali")
        #expect(typedEntry("alice, ") == "")
    }

    @Test func completesTheEntryAndLeavesRoomForTheNext() {
        #expect(completeEntry("alice, bo", with: "bob") == "alice, bob, ")
        #expect(completeEntry("bo", with: "bob") == "bob, ")
        #expect(completeEntry("", with: "bob") == "bob, ")
    }

    @Test func putsCandidatesStartingWithTheEntryFirst() {
        #expect(matchSuggestions(repos, text: "web") == ["acme/web", "acme/webhooks"])
        #expect(matchSuggestions(repos, text: "tools") == ["other/acme-tools"])
        #expect(matchSuggestions(["acme/web", "x/y-acme"], text: "acme") == ["acme/web", "x/y-acme"])
    }

    @Test func leavesOutEntriesAlreadyListedAndTheExactEntryTyped() {
        #expect(matchSuggestions(repos, text: "acme/web, acme/") == ["acme/api", "acme/webhooks"])
        #expect(matchSuggestions(["bob", "bobby"], text: "bob") == ["bobby"])
    }

    @Test func ignoresCaseDuplicatesAndALeadingAt() {
        #expect(matchSuggestions(["Alice", "alice", "malice"], text: "@AL") == ["Alice", "malice"])
    }

    @Test func offersEverythingWhenNothingIsTypedUpToTheLimit() {
        #expect(matchSuggestions(repos, text: "", limit: 2) == ["acme/web", "acme/api"])
    }

    @Test func scopesToTheListedRepositoriesOrTheMostSeen() {
        #expect(suggestionRepos(["a/b"], seen: ["c/d", "c/d"]) == ["a/b"])
        #expect(suggestionRepos([], seen: ["a/b", "c/d", "c/d", "e/f"], limit: 2) == ["c/d", "a/b"])
    }
}
