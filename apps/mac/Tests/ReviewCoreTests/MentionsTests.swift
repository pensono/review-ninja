import Foundation
import Testing

@testable import ReviewCore

struct MentionsTests {
    @Test func detectsActiveMentionAtBoundariesAndIgnoresEmails() {
        #expect(activeMention(in: "@", cursor: 1) == MentionRange(start: 0, end: 1, query: ""))
        #expect(activeMention(in: "cc @ali", cursor: 7) == MentionRange(start: 3, end: 7, query: "ali"))
        #expect(activeMention(in: "(@acme/front", cursor: 12) == MentionRange(start: 1, end: 12, query: "acme/front"))
        #expect(activeMention(in: "line1\n@bob", cursor: 10) == MentionRange(start: 6, end: 10, query: "bob"))

        // Emails and code spans should not trigger mentions.
        #expect(activeMention(in: "foo@bar", cursor: 7) == nil)
        #expect(activeMention(in: "`@alice", cursor: 7) == nil)
        #expect(activeMention(in: "@alice ", cursor: 7) == nil)
        #expect(activeMention(in: "@a/b/c", cursor: 6) == nil)
    }

    @Test func appliesMentionAndAvoidsDuplicateTrailingSpace() {
        let range = MentionRange(start: 3, end: 6, query: "al")
        let inserted = applyingMention(range, handle: "alice", in: "hi @al")
        #expect(inserted.text == "hi @alice ")
        #expect(inserted.cursor == 10)

        let mid = applyingMention(range, handle: "alice", in: "hi @al there")
        #expect(mid.text == "hi @alice there")
        #expect(mid.cursor == 10)
    }

    @Test func mergesAndRanksParticipantsAheadOfOtherMatches() {
        let participants = [
            MentionCandidate(login: "alice", isParticipant: true),
            MentionCandidate(login: "bob", isParticipant: true),
        ]
        let remote = [
            ReviewerCandidate(login: "alex", name: "Alex Mercer", group: .org),
            ReviewerCandidate(login: "alice", name: "Alice Chen", group: .org),
            ReviewerCandidate(login: "frontend", name: "Frontend Team", isTeam: true, group: .org),
            ReviewerCandidate(login: "dependabot[bot]", group: .participant),
        ]

        let merged = mergeMentionCandidates(participants: participants, remote: remote)
        #expect(merged.map(\.login) == ["alice", "bob", "alex", "frontend"])
        #expect(merged[0].name == "Alice Chen")
        #expect(merged[0].isParticipant)

        // Empty query keeps participants first.
        #expect(rankMentionCandidates(merged, query: "", owner: "acme").map(\.login) == ["alice", "bob", "alex", "frontend"])

        // Prefix match prefers participant when scores tie, and matches teams by org/slug or name.
        #expect(rankMentionCandidates(merged, query: "al", owner: "acme").first?.login == "alice")
        let teamMatches = rankMentionCandidates(merged, query: "acme/fr", owner: "acme")
        #expect(teamMatches.first?.login == "frontend")
        #expect(teamMatches.first?.handle(owner: "acme") == "acme/frontend")
    }
}
