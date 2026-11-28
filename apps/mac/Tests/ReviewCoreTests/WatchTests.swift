import Testing

@testable import ReviewCore

@Suite struct WatchTests {
    let last = PullTags(head: "a", pull: "p1", checks: "c1", status: "s1")

    @Test func seesAChangeToThePullRequestOrItsChecks() {
        #expect(!PullTags(head: "a", pull: "p1", checks: "c1", status: "s1").differ(from: last))
        #expect(PullTags(head: "a", pull: "p2", checks: "c1", status: "s1").differ(from: last))
        #expect(PullTags(head: "a", pull: "p1", checks: "c2", status: "s1").differ(from: last))
        #expect(PullTags(head: "a", pull: "p1", checks: "c1", status: "s2").differ(from: last))
    }

    @Test func takesOtherChecksOnANewHeadForNoChangeOfTheirOwn() {
        #expect(!PullTags(head: "b", pull: "p1", checks: "c9", status: "s9").differ(from: last))
    }
}
