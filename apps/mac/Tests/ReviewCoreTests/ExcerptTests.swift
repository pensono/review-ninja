import Foundation
import Testing

@testable import ReviewCore

private let hunk = """
    @@ -10,7 +10,8 @@ function f() {
     one
     two
     three
     four
    -five
    +FIVE
    +six
     seven
    """

private func shown(_ lines: [ExcerptLine]) -> [String] {
    lines.map { "\($0.commented ? ">" : " ")\($0.number.map(String.init) ?? "") \($0.text)" }
}

@Suite struct ExcerptTests {
    @Test func endsAtTheCommentedLineWithAFewLinesBeforeIt() {
        let lines = threadExcerpt(hunk: hunk, side: .right, startSide: nil, line: 15, startLine: nil)
        #expect(shown(lines) == [" 13 four", " 14 five", " 14 FIVE", ">15 six"])
    }

    @Test func marksEveryLineOfARangeFromItsStartOnItsStartsSide() {
        let lines = threadExcerpt(hunk: hunk, side: .right, startSide: .right, line: 16, startLine: 14)
        #expect(shown(lines) == [" 12 three", " 13 four", " 14 five", ">14 FIVE", ">15 six", ">16 seven"])
    }

    @Test func countsRemovedLinesOnTheBase() {
        let lines = threadExcerpt(hunk: hunk, side: .left, startSide: nil, line: 14, startLine: nil)
        #expect(shown(lines) == [" 11 two", " 12 three", " 13 four", ">14 five"])
    }

    @Test func keepsTheHunksEndWhenTheLineIsNotFoundAndOnlyTheLastLinesOfALongRange() {
        let end = threadExcerpt(hunk: hunk, side: .right, startSide: nil, line: nil, startLine: nil)
        #expect(shown(end).last == ">16 seven")
        let long = (["@@ -1,20 +1,20 @@"] + (1...20).map { " line \($0)" }).joined(separator: "\n")
        let lines = threadExcerpt(hunk: long, side: .right, startSide: .right, line: 20, startLine: 1)
        #expect(lines.count == 12)
        #expect(lines.allSatisfy { $0.commented })
        #expect(lines.first?.number == 9)
    }

    @Test func skipsTheNoteAboutAMissingNewlineAndReadsNothingFromAMalformedHunk() {
        let hunk = "@@ -1 +1 @@\n-a\n\\ No newline at end of file\n+b\n\\ No newline at end of file"
        let lines = threadExcerpt(hunk: hunk, side: .right, startSide: nil, line: 1, startLine: nil)
        #expect(shown(lines) == [" 1 a", ">1 b"])
        #expect(threadExcerpt(hunk: "not a hunk", side: .right, startSide: nil, line: 1, startLine: nil).isEmpty)
    }
}
