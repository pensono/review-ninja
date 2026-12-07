import Testing

@testable import ReviewCore

/// Compact rendering of rows: `old|new marker text`, with `(locked)` for lines that cannot take comments.
private func render(_ rows: [DiffRow]) -> [String] {
    rows.map { row in
        let marker = row.kind == .add ? "+" : row.kind == .del ? "-" : " "
        let old = row.oldLine.map(String.init) ?? "."
        let new = row.newLine.map(String.init) ?? "."
        return "\(old)|\(new) \(marker)\(row.text)\(row.commentable ? "" : " (locked)")"
    }
}

private func lines(_ count: Int) -> [String] {
    (1...count).map { "line \($0)" }
}

private func patch(_ lines: String...) -> String {
    lines.joined(separator: "\n")
}

@Suite struct SplitLinesTests {
    @Test func finalNewlineTerminatesRatherThanStartsALine() {
        #expect(splitLines("a\nb\n") == ["a", "b"])
        #expect(splitLines("a\nb") == ["a", "b"])
        #expect(splitLines("") == [])
        #expect(splitLines("\n") == [""])
    }

    @Test func dropsCarriageReturns() {
        #expect(splitLines("a\r\nb\r\n") == ["a", "b"])
    }
}

@Suite struct ParsePatchTests {
    @Test func parsesCountsIncludingTheImplicitCountOfOne() {
        let hunks = parsePatch("@@ -1 +1 @@\n-a\n+b")
        #expect(
            hunks == [
                Hunk(
                    oldStart: 1, oldCount: 1, newStart: 1, newCount: 1,
                    lines: [HunkLine(kind: .del, text: "a"), HunkLine(kind: .add, text: "b")])
            ])
    }

    @Test func changedLineBeginningWithAtSignsIsNotAHeader() {
        let hunks = parsePatch("@@ -1,2 +1,2 @@ section\n ctx\n-@@ -9,9 +9,9 @@\n+@@ fixed")
        #expect(hunks?.count == 1)
        #expect(hunks?[0].lines.map(\.text) == ["ctx", "@@ -9,9 +9,9 @@", "@@ fixed"])
    }

    @Test func recordsMissingFinalNewlinesOnTheCorrectLine() {
        let hunks = parsePatch(
            "@@ -1,2 +1,2 @@\n a\n-b\n\\ No newline at end of file\n+c\n\\ No newline at end of file")
        #expect(
            hunks?[0].lines == [
                HunkLine(kind: .context, text: "a"),
                HunkLine(kind: .del, text: "b", noEol: true),
                HunkLine(kind: .add, text: "c", noEol: true),
            ])
    }

    @Test func rejectsTextThatIsNotAPatchAndTruncatedHunks() {
        #expect(parsePatch("not a patch") == nil)
        #expect(parsePatch("@@ -1,3 +1,3 @@\n a\n-b") == nil)
    }
}

@Suite struct MyersTests {
    @Test func producesAShortestScript() {
        let edits = diff(Array("ABCABBA"), Array("CBABAC"))!
        var distance = 0
        var old = 0
        var new = 0
        for edit in edits {
            switch edit {
            case .equal(let count):
                old += count
                new += count
            case .change(let deleted, let inserted):
                distance += deleted + inserted
                old += deleted
                new += inserted
            }
        }
        #expect(distance == 5)
        #expect(old == 7)
        #expect(new == 6)
    }

    @Test func reconstructsTheNewSequence() {
        let old = ["a", "b", "c", "d", "e", "f", "g"]
        let new = ["a", "x", "c", "d", "y", "z", "g", "h"]
        var rebuilt: [String] = []
        var o = 0
        var n = 0
        for edit in diff(old, new)! {
            switch edit {
            case .equal(let count):
                #expect(Array(old[o..<(o + count)]) == Array(new[n..<(n + count)]))
                rebuilt += new[n..<(n + count)]
                o += count
                n += count
            case .change(let deleted, let inserted):
                rebuilt += new[n..<(n + inserted)]
                o += deleted
                n += inserted
            }
        }
        #expect(rebuilt == new)
        #expect(o == old.count)
    }

    @Test func handlesEmptyAndIdenticalInputs() {
        #expect(diff([Int](), [Int]()) == [])
        #expect(diff([1, 2], [1, 2]) == [.equal(2)])
        #expect(diff([Int](), [1, 2]) == [.change(deleted: 0, inserted: 2)])
        #expect(diff([1, 2], [Int]()) == [.change(deleted: 2, inserted: 0)])
    }

    @Test func givesUpOnSequencesThatShareNothing() {
        let old = (0..<4000).map { "old \($0)" }
        let new = (0..<4000).map { "new \($0)" }
        #expect(diff(old, new) == nil)
    }
}

@Suite struct BuildFileDiffTests {
    @Test func overlaysHunksOntoTheWholeHeadFile() throws {
        var head = lines(12)
        head[5] = "CHANGED 6"
        let diff = try #require(
            buildFileDiff(
                status: "modified",
                patch: patch(
                    "@@ -3,7 +3,7 @@ header", " line 3", " line 4", " line 5", "-line 6", "+CHANGED 6", " line 7",
                    " line 8", " line 9"),
                headText: head.joined(separator: "\n") + "\n",
                baseText: nil))

        #expect(diff.source == .patch)
        #expect(
            render(diff.rows) == [
                "1|1  line 1 (locked)",
                "2|2  line 2 (locked)",
                "3|3  line 3",
                "4|4  line 4",
                "5|5  line 5",
                "6|. -line 6",
                ".|6 +CHANGED 6",
                "7|7  line 7",
                "8|8  line 8",
                "9|9  line 9",
                "10|10  line 10 (locked)",
                "11|11  line 11 (locked)",
                "12|12  line 12 (locked)",
            ])
        #expect(diff.changes == [5])
        #expect(diff.gaps == [])
    }

    @Test func keepsLineNumbersInStepAcrossHunksThatChangeTheLength() throws {
        let head = ["a", "b", "d", "e", "f", "g", "h", "X", "Y", "i", "j"].joined(separator: "\n")
        // The second hunk overlaps the first's context, which git never emits.
        let overlapping = patch(
            "@@ -1,6 +1,5 @@", " a", " b", "-c", " d", " e", " f", "@@ -6,5 +5,7 @@", " f", " g", " h", "+X", "+Y",
            " i", " j")
        #expect(buildFileDiff(status: "modified", patch: overlapping, headText: head, baseText: nil)?.source == .hunks)

        let valid = patch(
            "@@ -1,5 +1,4 @@", " a", " b", "-c", " d", " e", "@@ -7,4 +6,6 @@", " g", " h", "+X", "+Y", " i", " j")
        let diff = try #require(buildFileDiff(status: "modified", patch: valid, headText: head, baseText: nil))
        #expect(diff.source == .patch)
        #expect(
            render(diff.rows) == [
                "1|1  a", "2|2  b", "3|. -c", "4|3  d", "5|4  e", "6|5  f (locked)", "7|6  g", "8|7  h", ".|8 +X",
                ".|9 +Y", "9|10  i", "10|11  j",
            ])
        #expect(diff.changes == [2, 8])
    }

    @Test func handlesHunksWithAnEmptySide() throws {
        let diff = try #require(
            buildFileDiff(status: "modified", patch: "@@ -2,2 +1,0 @@\n-b\n-c", headText: "a\nd\n", baseText: nil))
        #expect(diff.source == .patch)
        #expect(render(diff.rows) == ["1|1  a (locked)", "2|. -b", "3|. -c", "4|2  d (locked)"])
    }

    @Test func showsAnAddedFileAsAllAdditions() throws {
        let withPatch = try #require(
            buildFileDiff(status: "added", patch: "@@ -0,0 +1,2 @@\n+a\n+b", headText: "a\nb\n", baseText: nil))
        #expect(render(withPatch.rows) == [".|1 +a", ".|2 +b"])
        #expect(withPatch.source == .patch)

        let withoutPatch = try #require(buildFileDiff(status: "added", patch: nil, headText: "a\nb\n", baseText: nil))
        #expect(render(withoutPatch.rows) == [".|1 +a", ".|2 +b"])
        #expect(withoutPatch.source == .computed)
    }

    @Test func showsADeletedFileFromItsPatchAlone() throws {
        let diff = try #require(
            buildFileDiff(status: "removed", patch: "@@ -1,2 +0,0 @@\n-a\n-b", headText: nil, baseText: nil))
        #expect(render(diff.rows) == ["1|. -a", "2|. -b"])
        #expect(diff.source == .patch)
        #expect(diff.gaps == [])
    }

    @Test func fallsBackToALocalDiffWhenThePatchDoesNotMatchTheFile() throws {
        let diff = try #require(
            buildFileDiff(
                status: "modified", patch: "@@ -1,2 +1,2 @@\n a\n-b\n+WRONG", headText: "a\nc\n", baseText: "a\nb\n"))
        #expect(diff.source == .computed)
        #expect(render(diff.rows) == ["1|1  a", "2|. -b", ".|2 +c"])
    }

    @Test func diffsLocallyWhenGitHubOmitsThePatch() throws {
        let base = lines(10)
        var head = base
        head[0] = "first"
        let diff = try #require(
            buildFileDiff(
                status: "modified", patch: nil, headText: head.joined(separator: "\n"),
                baseText: base.joined(separator: "\n")))
        #expect(diff.source == .computed)
        // Only lines near the change can take comments.
        #expect(
            diff.rows.map(\.commentable) == [true, true, true, true, true, false, false, false, false, false, false])
    }

    @Test func showsHunksWithGapsWhenTheFileContentIsUnavailable() throws {
        let diff = try #require(
            buildFileDiff(
                status: "modified",
                patch: patch(
                    "@@ -10,7 +10,7 @@", " line 10", " line 11", " line 12", "-line 13", "+changed", " line 14",
                    " line 15", " line 16"),
                headText: nil, baseText: nil))
        #expect(diff.source == .hunks)
        #expect(diff.gaps == [DiffGap(beforeRow: 0, count: 9), DiffGap(beforeRow: 8, count: nil)])
    }

    @Test func omitsTheTrailingGapWhenThePatchReachesTheEndOfTheFile() throws {
        let diff = try #require(
            buildFileDiff(status: "modified", patch: "@@ -1,2 +1,2 @@\n a\n-b\n+c", headText: nil, baseText: nil))
        #expect(diff.gaps == [])
    }

    @Test func carriesTheMissingNewlineMarkerOntoRows() throws {
        let diff = try #require(
            buildFileDiff(
                status: "modified", patch: "@@ -1 +1 @@\n-a\n\\ No newline at end of file\n+a", headText: "a\n",
                baseText: nil))
        #expect(diff.rows.map(\.noEol) == [true, false])
    }

    @Test func matchesPatchesAgainstFilesWithCRLFLineEndings() throws {
        let diff = try #require(
            buildFileDiff(
                status: "modified", patch: "@@ -1,2 +1,2 @@\n a\r\n-b\r\n+c\r", headText: "a\r\nc\r\n", baseText: nil))
        #expect(diff.source == .patch)
        #expect(render(diff.rows) == ["1|1  a", "2|. -b", ".|2 +c"])
    }

    @Test func returnsNilWhenThereIsNothingToShow() {
        #expect(buildFileDiff(status: "modified", patch: nil, headText: nil, baseText: nil) == nil)
    }

    @Test func marksTheWordsThatChangedWithinAReplacedLine() throws {
        let diff = try #require(
            buildFileDiff(
                status: "modified", patch: "@@ -1 +1 @@\n-const total = count + 1;\n+const total = count + 2;",
                headText: "const total = count + 2;\n", baseText: nil))
        #expect(diff.rows[0].changed == [22..<23])
        #expect(diff.rows[1].changed == [22..<23])
    }
}

@Suite struct IntralineTests {
    @Test func highlightsOnlyTheIndentationWhenALineIsReindented() throws {
        let ranges = try #require(intralineRanges("  return x;", "    return x;"))
        #expect(ranges.old == [0..<2])
        #expect(ranges.new == [0..<4])
    }

    @Test func givesUpOnLinesThatShareAlmostNothing() {
        #expect(intralineRanges("import a from 'a';", "export default function main() {}") == nil)
    }

    @Test func mergesAdjacentChangedWordsIntoOneRange() throws {
        let ranges = try #require(intralineRanges("call(alpha, beta)", "call(gamma)"))
        #expect(ranges.new == [5..<10])
    }

    @Test func countsInUTF16SoRangesLineUpWithAppKitText() throws {
        // The emoji is two UTF-16 code units but one character.
        let ranges = try #require(intralineRanges("let 😀 = one + two", "let 😀 = one + three"))
        #expect(ranges.new == [15..<20])
    }

    @Test func highlightsAddedLineAndEditsWithoutHighlightingShiftedUnchangedLines() {
        let old = [
            "  const result = compute(alpha, beta);",
            "  return format(result);",
        ]
        let new = [
            "  const normalized = normalize(input);",
            "  const result = compute(alpha, beta);",
            "  return format(result, options);",
        ]
        let ranges = intralineHunkRanges(old, new)
        #expect(ranges.old == [[], []])
        // Newly added line is highlighted across its non-whitespace body.
        #expect(ranges.new[0] == [2..<new[0].utf16.count])
        // Shifted unchanged line stays unhighlighted.
        #expect(ranges.new[1] == [])
        // Only ", options" on the third line changed.
        let added = String(new[2].utf16.dropFirst(ranges.new[2][0].lowerBound).prefix(ranges.new[2][0].count))
        #expect(added == ", options")
    }

    @Test func highlightsNewPropertyWhenLineWrapsAcrossMultipleLines() {
        let old = ["  return { akn: await converter.convert({ ...source, work: input.work }) };"]
        let new = [
            "  return {",
            "    akn: await converter.convert({",
            "      ...source,",
            "      work: input.work,",
            "      url: input.url,",
            "    }),",
            "  };",
        ]
        let ranges = intralineHunkRanges(old, new)
        #expect(ranges.old == [[]])
        #expect(ranges.new[0] == [])
        #expect(ranges.new[1] == [])
        #expect(ranges.new[2] == [])
        #expect(ranges.new[4] == [6..<new[4].utf16.count])
        let urlPart = String(new[4].utf16.dropFirst(ranges.new[4][0].lowerBound).prefix(ranges.new[4][0].count))
        #expect(urlPart == "url: input.url,")
        #expect(ranges.new[6] == [])
    }

    @Test func coalescesConnectorPunctuationFlankedByChangesWithoutMergingDelimiters() throws {
        let member = try #require(intralineRanges("const x = a.b + c;", "const x = d.e + c;"))
        #expect(member.old == [10..<13])
        #expect(member.new == [10..<13])

        let args = try #require(intralineRanges("call(alpha, beta)", "call(gamma, delta)"))
        #expect(args.old.count == 2)
        #expect(args.new.count == 2)
    }

    @Test func suppressesBroadUnrelatedMultiLineRewrite() {
        let old = [
            "function alpha() {",
            "  return 1;",
            "}",
        ]
        let new = [
            "const beta = [2, 3, 4];",
            "console.log(beta.length);",
            "export default beta;",
        ]
        let ranges = intralineHunkRanges(old, new)
        #expect(ranges.old == [[], [], []])
        #expect(ranges.new == [[], [], []])
    }

    @Test func refinesCamelCaseAndSnakeCaseSubWordsWhileExpandingMidWordEdits() throws {
        // CamelCase sub-word insertion
        let camel = try #require(intralineRanges("cachedSource(input)", "cachedHtmlSource(input)"))
        #expect(camel.old == [])
        #expect(camel.new == [6..<10])  // "Html"

        // Acronym sub-word replacement inside camelCase identifier
        let acronym = try #require(intralineRanges("const x = getURL(id);", "const x = getURI(id);"))
        #expect(acronym.old == [13..<16])  // "URL"
        #expect(acronym.new == [13..<16])  // "URI"

        // snake_case sub-word insertion
        let snake = try #require(intralineRanges("const x = user_id;", "const x = user_account_id;"))
        #expect(snake.old == [])
        let snakeAdded = String(
            "const x = user_account_id;".utf16.dropFirst(snake.new[0].lowerBound).prefix(snake.new[0].count))
        #expect(snakeAdded == "account_" || snakeAdded == "_account")

        // Mid-word prefix overlap expands to the whole word
        let midWord = try #require(intralineRanges("return value;", "refine value;"))
        #expect(midWord.old == [0..<6])  // "return"
        #expect(midWord.new == [0..<6])  // "refine"

        // Single-letter insertion mid-word expands to the whole word
        let typo = try #require(intralineRanges("const pet = cat;", "const pet = cart;"))
        #expect(typo.old == [12..<15])  // "cat"
        #expect(typo.new == [12..<16])  // "cart"
    }

    @Test func alignsSimilarLinesBeforeCharacterRefinementInMultiLineHunks() {
        let old = [
            "  const first = fetchUser(accountId);",
            "  const second = fetchProfile(accountId);",
            "  return merge(first, second);",
        ]
        let new = [
            "  const first = fetchAdminUser(accountId);",
            "  const second = fetchProfile(accountId);",
            "  const third = fetchSettings(accountId);",
            "  return merge(first, second, third);",
        ]
        let ranges = intralineHunkRanges(old, new)
        // Line 0: only "Admin" inserted inside camelCase "fetchUser" -> "fetchAdminUser"
        #expect(ranges.old[0] == [])
        let firstAdded = String(new[0].utf16.dropFirst(ranges.new[0][0].lowerBound).prefix(ranges.new[0][0].count))
        #expect(firstAdded == "Admin")
        // Line 1: exact anchored match stays quiet
        #expect(ranges.old[1] == [])
        #expect(ranges.new[1] == [])
        // Line 2 (new): brand-new line highlighted across non-whitespace body
        #expect(ranges.new[2] == [2..<new[2].utf16.count])
        // Line 3 (new): only ", third" highlighted
        let lastAdded = String(new[3].utf16.dropFirst(ranges.new[3][0].lowerBound).prefix(ranges.new[3][0].count))
        #expect(lastAdded == ", third")
    }

    @Test func doesNotHighlightUnchangedWordsWhenLineWrapsAcrossLines() {
        let old = ["call(alpha, beta, gamma);"]
        let new = [
            "call(",
            "  alpha,",
            "  beta,",
            "  gamma,",
            ");",
        ]
        let ranges = intralineHunkRanges(old, new)
        #expect(ranges.old == [[]])
        #expect(ranges.new[0] == [])
        #expect(ranges.new[1] == [])
        #expect(ranges.new[2] == [])
        // Only the added trailing comma on "  gamma," changed.
        #expect(ranges.new[3] == [7..<8])
        #expect(ranges.new[4] == [])
    }

    @Test func suppressesPunctuationOnlyOverlapNoise() {
        #expect(intralineRanges("foo(bar);", "baz(qux);") == nil)
    }
}
