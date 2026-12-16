import Testing

@testable import ReviewCore

@Suite struct ChangesTests {
    @Test func onOffChangesShareAKeyWhicheverWayTheyTurn() {
        let key = { (path: String, on: Bool) in PullChange.viewed(path: path, on).toggle?.key }
        #expect(key("a.swift", true) == key("a.swift", false))
        #expect(key("a.swift", true) != key("b.swift", true))
        #expect(PullChange.resolved(threadID: "T1", false).turned(true) == .resolved(threadID: "T1", true))
        #expect(PullChange.closed(true).toggle?.on == true)
    }

    @Test func oneOffChangesHaveNoKey() {
        #expect(PullChange.comment(body: "Hi").toggle == nil)
        #expect(PullChange.discardReview.turned(true) == .discardReview)
    }

    @Test func changesLoadAgainWhatTheyMakeOutOfDate() {
        #expect(PullChange.viewed(path: "a.swift", true).affects.isEmpty)
        #expect(PullChange.react(subjectID: "PR_1", content: .thumbsUp, true).affects.isEmpty)
        #expect(PullChange.resolved(threadID: "T1", true).affects == [.mergeOptions])
        #expect(PullChange.reply(threadID: "T1", body: "Hi", publish: false).affects == [.pull])
        #expect(PullChange.updateComment(id: "C1", kind: .reviewComment, body: "Updated").affects == [.pull])
        #expect(PullChange.updateComment(id: "C2", kind: .issueComment, body: "Updated").toggle == nil)
        #expect(PullChange.deleteComment(id: "C1").affects == [.pull])
        #expect(PullChange.deleteComment(id: "C2", kind: .issueComment).affects == [.pull])
        #expect(PullChange.rename(title: "New title").affects == [.pull, .inbox, .saved])
        #expect(PullChange.rename(title: "New title").toggle == nil)
        #expect(PullChange.submitReview(.approve, body: "").affects == Set(Record.allCases))
        #expect(PullChange.requestReviewer(login: "ann").affects == Set(Record.allCases))
        #expect(PullChange.removeReviewer(login: "ann").affects == Set(Record.allCases))
        #expect(PullChange.merge(.squash, headOid: "abc").affects == Set(Record.allCases))
        #expect(PullChange.enableAutoMerge(.squash, headOid: "abc").affects == [.mergeOptions])
        #expect(PullChange.disableAutoMerge.affects == [.mergeOptions])
    }

    @Test func togglingReactionsKeepsCanonicalOrderAndIdempotence() {
        let reactToggle = PullChange.react(subjectID: "PR_1", content: .rocket, false)
        #expect(reactToggle.toggle?.key == PullChange.react(subjectID: "PR_1", content: .rocket, true).toggle?.key)
        #expect(reactToggle.turned(true) == .react(subjectID: "PR_1", content: .rocket, true))

        let start = [ReactionGroup(content: .heart, count: 1, viewerHasReacted: false)]
        let added = togglingReaction(.thumbsUp, on: true, in: start)
        #expect(
            added == [
                ReactionGroup(content: .thumbsUp, count: 1, viewerHasReacted: true),
                ReactionGroup(content: .heart, count: 1, viewerHasReacted: false),
            ])
        #expect(togglingReaction(.thumbsUp, on: true, in: added) == added)

        let hearted = togglingReaction(.heart, on: true, in: added)
        #expect(hearted[1] == ReactionGroup(content: .heart, count: 2, viewerHasReacted: true))
        #expect(togglingReaction(.heart, on: false, in: hearted)[1] == ReactionGroup(content: .heart, count: 1, viewerHasReacted: false))
        #expect(togglingReaction(.thumbsUp, on: false, in: added) == start)
    }
}
