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
        #expect(PullChange.resolved(threadID: "T1", true).affects == [.mergeOptions])
        #expect(PullChange.reply(threadID: "T1", body: "Hi", publish: false).affects == [.pull])
        #expect(PullChange.submitReview(.approve, body: "").affects == Set(Record.allCases))
        #expect(PullChange.requestReviewer(login: "ann").affects == Set(Record.allCases))
        #expect(PullChange.removeReviewer(login: "ann").affects == Set(Record.allCases))
        #expect(PullChange.merge(.squash, headOid: "abc").affects == Set(Record.allCases))
        #expect(PullChange.enableAutoMerge(.squash, headOid: "abc").affects == [.mergeOptions])
        #expect(PullChange.disableAutoMerge.affects == [.mergeOptions])
    }
}
