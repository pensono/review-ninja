import Testing

@testable import ReviewCore

/// Lines 1–10 become: 1, 2, THREE, three-b, 4, 5–8, x, y, 9, 10.
private let patch = """
    @@ -2,3 +2,4 @@
     two
    -three
    +THREE
    +three-b
     four
    @@ -8,0 +10,2 @@
    +x
    +y
    """

@Suite struct LineMapTests {
    @Test func followsUnchangedLinesForward() {
        let map = LineMap(patch: patch)!
        #expect([1, 2, 4, 8, 9, 10].map(map.forward) == [1, 2, 5, 9, 12, 13])
        #expect(map.forward(3) == nil)
    }

    @Test func followsUnchangedLinesBack() {
        let map = LineMap(patch: patch)!
        #expect([1, 2, 5, 9, 12, 13].map(map.backward) == [1, 2, 4, 8, 9, 10])
        #expect([3, 4, 10, 11].map(map.backward) == [nil, nil, nil, nil])
    }

    @Test func mapsEditedLinesBackToNearestPrePatchLine() {
        let map = LineMap(patch: patch)!
        #expect([1, 2, 3, 4, 5, 9, 10, 11, 12, 13].map(map.backwardNearest) == [1, 2, 4, 4, 4, 8, 9, 9, 9, 10])
    }

    @Test func takesCommentsOnTheHeadLinesOfHunks() {
        #expect(commentableHeadLines(patch) == [2, 3, 4, 5, 10, 11])
        #expect(commentableHeadLines("not a patch") == nil)
    }

    @Test func leavesARunEndingAtTheHeadAlone() {
        let pull = [ChangedFile(path: "a.swift", status: "modified", patch: patch)]
        let lines = runLines(path: "a.swift", pullFiles: pull, later: nil, laterComplete: true)
        #expect(lines?.headPath == "a.swift")
        #expect(lines?.headLine(3) == 3)
        #expect(lines?.headLine(7) == nil)
    }

    @Test func followsARunToTheHeadThroughLaterCommits() {
        let everyLine = "@@ -1,13 +1,13 @@\n" + (1...13).map { " \($0)" }.joined(separator: "\n")
        let pull = [ChangedFile(path: "b.swift", status: "modified", patch: everyLine)]
        let later = [ChangedFile(path: "b.swift", previousPath: "a.swift", status: "renamed", patch: patch)]
        let lines = runLines(path: "a.swift", pullFiles: pull, later: later, laterComplete: true)
        #expect(lines?.headPath == "b.swift")
        #expect(lines?.headLine(9) == 12)
        #expect(lines?.headLine(3) == nil)
    }

    @Test func cannotFollowFilesItCannotSee() {
        let pull = [ChangedFile(path: "a.swift", status: "modified", patch: patch)]
        let removed = [ChangedFile(path: "a.swift", status: "removed", patch: "@@ -1 +0,0 @@\n-a")]
        #expect(runLines(path: "a.swift", pullFiles: pull, later: removed, laterComplete: true) == nil)
        #expect(runLines(path: "a.swift", pullFiles: pull, later: [], laterComplete: false) == nil)
        #expect(runLines(path: "a.swift", pullFiles: pull, later: [], laterComplete: true)?.headLine(2) == 2)
        #expect(runLines(path: "c.swift", pullFiles: pull, later: nil, laterComplete: true) == nil)
    }

    @Test func placesConversationsOnTheRunsLines() {
        let lines = RunLines(headPath: "a.swift", toHead: LineMap(patch: patch)!, commentable: [])
        let thread = ReviewThread(id: "t", path: "a.swift", line: 12, startLine: 5, startSide: .right)
        #expect(lines.place(thread)?.line == 9)
        #expect(lines.place(thread)?.startLine == 4)
        #expect(lines.place(ReviewThread(id: "t", path: "a.swift", line: 11)) == nil)
        #expect(lines.place(ReviewThread(id: "t", path: "a.swift", line: 1, side: .left)) == nil)
        #expect(lines.place(ReviewThread(id: "t", path: "a.swift", line: nil, isFileLevel: true)) != nil)
    }

    @Test func placesConversationsApproximatelyWhenEditedInLaterCommits() {
        let lines = RunLines(headPath: "a.swift", toHead: LineMap(patch: patch)!, commentable: [])
        let thread = ReviewThread(id: "t", path: "a.swift", line: 12, startLine: 5, startSide: .right)
        #expect(lines.placeApproximate(thread).line == 9)
        #expect(lines.placeApproximate(thread).startLine == 4)
        #expect(lines.placeApproximate(ReviewThread(id: "t", path: "a.swift", line: 11)).line == 9)
        #expect(lines.placeApproximate(ReviewThread(id: "t", path: "a.swift", line: 1, side: .left)).line == 1)
        #expect(lines.placeApproximate(ReviewThread(id: "t", path: "a.swift", line: nil, isFileLevel: true)).isFileLevel)
    }
}
