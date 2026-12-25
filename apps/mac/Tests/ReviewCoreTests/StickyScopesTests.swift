import ReviewCore
import Testing

@Suite
struct StickyScopesTests {
    private func makeDiff(_ lines: [String]) -> FileDiff {
        let content = lines.joined(separator: "\n")
        return buildFileDiff(status: "modified", patch: nil, headText: content, baseText: content)!
    }

    @Test func outlineModelMatchesTypeScriptSymbolsIncludingObjectsAndCallbacks() {
        let diff = makeDiff([
            "export class Coordinator {", // 0
            "  async fetchData(", // 1
            "    {", // 2
            "      id,", // 3
            "    }: FetchOptions,", // 4
            "  ): Promise<void> {", // 5
            "    if (id) {", // 6
            "      for (const x of list) {", // 7
            "        console.log(x);", // 8
            "      }", // 9
            "    }", // 10
            "  }", // 11
            "}", // 12
            "", // 13
            "export const Widget = memo(function Widget({", // 14
            "  title,", // 15
            "}: Props) {", // 16
            "  const onClick = useCallback(", // 17
            "    () => {", // 18
            "      doWork();", // 19
            "      done();", // 20
            "    },", // 21
            "    [],", // 22
            "  );", // 23
            "  useEffect(() => {", // 24
            "    subscribe();", // 25
            "  }, []);", // 26
            "  const styles = {", // 27
            "    header: {", // 28
            "      color: 'red',", // 29
            "    },", // 30
            "  };", // 31
            "  return <div />;", // 32
            "});", // 33
        ])

        #expect(
            computeStickyScopes(diff, path: "src/widget.tsx", model: .outline).new == [
                StickyScope(headerRow: 0, endRow: 12, depth: 0),
                StickyScope(headerRow: 1, endRow: 11, depth: 1),
                StickyScope(headerRow: 14, endRow: 33, depth: 0),
                StickyScope(headerRow: 17, endRow: 21, depth: 1),
                StickyScope(headerRow: 24, endRow: 26, depth: 1),
                StickyScope(headerRow: 27, endRow: 31, depth: 1),
                StickyScope(headerRow: 28, endRow: 30, depth: 2),
            ])
    }

    @Test func tracksSwiftStructsComputedPropertiesAndIgnoresTrailingClosures() {
        let diff = makeDiff([
            "@MainActor", // 0
            "struct FilePane: View {", // 1
            "    private var header: some View {", // 2
            "        HStack {", // 3
            "            Button(\"Save\") {", // 4
            "                save()", // 5
            "            }", // 6
            "        }", // 7
            "    }", // 8
            "", // 9
            "    @Test func checksLines(", // 10
            "        in file: String", // 11
            "    ) throws {", // 12
            "        let s = \"not a { brace\"", // 13
            "        guard !file.isEmpty else {", // 14
            "            return", // 15
            "        }", // 16
            "    }", // 17
            "}", // 18
        ])

        #expect(
            computeStickyScopes(diff, path: "apps/mac/FilePane.swift", model: .outline).new == [
                StickyScope(headerRow: 1, endRow: 18, depth: 0),
                StickyScope(headerRow: 2, endRow: 8, depth: 1),
                StickyScope(headerRow: 10, endRow: 17, depth: 1),
            ])
    }

    @Test func supportsFoldingIndentationAndUnknownExtensionFallback() {
        let code = makeDiff([
            "// #region Helpers", // 0
            "function work(items: number[]) {", // 1
            "  if (items.length > 0) {", // 2
            "    return items[0];", // 3
            "  }", // 4
            "}", // 5
            "// #endregion", // 6
        ])
        #expect(
            computeStickyScopes(code, path: "src/helpers.ts", model: .outline).new == [
                StickyScope(headerRow: 1, endRow: 5, depth: 0),
            ])
        #expect(
            computeStickyScopes(code, path: "src/helpers.ts", model: .folding).new == [
                StickyScope(headerRow: 0, endRow: 6, depth: 0),
                StickyScope(headerRow: 1, endRow: 5, depth: 1),
                StickyScope(headerRow: 2, endRow: 4, depth: 2),
            ])

        let plain = makeDiff([
            "section A", // 0
            "  subsection 1", // 1
            "    item x", // 2
            "    item y", // 3
            "section B", // 4
            "  item z", // 5
        ])
        let expectedPlain = [
            StickyScope(headerRow: 0, endRow: 3, depth: 0),
            StickyScope(headerRow: 1, endRow: 3, depth: 1),
            StickyScope(headerRow: 4, endRow: 5, depth: 0),
        ]
        #expect(computeStickyScopes(plain, path: "notes.txt", model: .outline).new == expectedPlain)
        #expect(computeStickyScopes(plain, path: "notes.txt", model: .indentation).new == expectedPlain)
    }

    @Test func foldingModelIncludesBothTopSignatureLineAndBraceLineForMultilineHeaders() {
        let ts = makeDiff([
            "export async function searchTariffs(", // 0
            "  query: string,", // 1
            "  options: SearchOptions,", // 2
            "): Promise<TariffSearchResult> {", // 3
            "  if (", // 4
            "    options.chapter &&", // 5
            "    options.section", // 6
            "  ) {", // 7
            "    return options.chapter;", // 8
            "  }", // 9
            "}", // 10
        ])

        #expect(
            computeStickyScopes(ts, path: "src/search.ts", model: .folding).new == [
                StickyScope(headerRow: 0, endRow: 10, depth: 0),
                StickyScope(headerRow: 3, endRow: 10, depth: 1),
                StickyScope(headerRow: 4, endRow: 9, depth: 2),
                StickyScope(headerRow: 7, endRow: 9, depth: 3),
            ])

        let py = makeDiff([
            "async def run(", // 0
            "    self,", // 1
            "    x: int,", // 2
            ") -> int:", // 3
            "    if x > 0:", // 4
            "        return x", // 5
        ])
        #expect(
            computeStickyScopes(py, path: "worker.py", model: .folding).new == [
                StickyScope(headerRow: 0, endRow: 5, depth: 0),
                StickyScope(headerRow: 3, endRow: 5, depth: 1),
                StickyScope(headerRow: 4, endRow: 5, depth: 2),
            ])
    }

    @Test func tracksRustPythonAndMarkdownScopes() {
        let rust = makeDiff([
            "impl<'a, T> Parser<'a, T>", // 0
            "where", // 1
            "    T: Clone,", // 2
            "{", // 3
            "    pub fn parse(&mut self, input: &'a str) -> Option<char> {", // 4
            "        let brace = '{';", // 5
            "        Some(brace)", // 6
            "    }", // 7
            "}", // 8
        ])
        #expect(
            computeStickyScopes(rust, path: "src/parser.rs").new == [
                StickyScope(headerRow: 0, endRow: 8, depth: 0),
                StickyScope(headerRow: 4, endRow: 7, depth: 1),
            ])

        let py = makeDiff([
            "class Worker:", // 0
            "    async def run(", // 1
            "        self,", // 2
            "    ):", // 3
            "        \"\"\"", // 4
            "        def fake():", // 5
            "        \"\"\"", // 6
            "        return 1", // 7
            "", // 8
            "def helper():", // 9
            "    a = 1", // 10
            "    return a", // 11
        ])
        #expect(
            computeStickyScopes(py, path: "worker.py").new == [
                StickyScope(headerRow: 0, endRow: 7, depth: 0),
                StickyScope(headerRow: 1, endRow: 7, depth: 1),
                StickyScope(headerRow: 9, endRow: 11, depth: 0),
            ])

        let md = makeDiff([
            "# Guide", // 0
            "Intro", // 1
            "## Setup", // 2
            "```sh", // 3
            "# not a heading", // 4
            "```", // 5
            "Done", // 6
        ])
        #expect(
            computeStickyScopes(md, path: "README.md").new == [
                StickyScope(headerRow: 0, endRow: 6, depth: 0),
                StickyScope(headerRow: 2, endRow: 6, depth: 1),
            ])
    }

    @Test func computesActiveStickyHeaderWithMaxLinesPushUpAndFoldSkipping() {
        let scopes = [
            StickyScope(headerRow: 0, endRow: 10, depth: 0),
            StickyScope(headerRow: 2, endRow: 6, depth: 1),
            StickyScope(headerRow: 11, endRow: 20, depth: 0),
        ]
        let rectForRow: (Int) -> StickyRowRect = { row in
            StickyRowRect(top: Double(row * 20), bottom: Double((row + 1) * 20), itemIndex: row, folded: false)
        }

        #expect(activeStickyHeader(scopes: scopes, scrollTop: 0, rowHeight: 20, rectForRow: rectForRow) == .empty)
        #expect(
            activeStickyHeader(scopes: scopes, scrollTop: 50, rowHeight: 20, rectForRow: rectForRow)
                == StickyHeaderState(scopes: [scopes[0], scopes[1]], lastLineOffset: 0))
        #expect(
            activeStickyHeader(scopes: scopes, scrollTop: 50, rowHeight: 20, rectForRow: rectForRow, maxLines: 1)
                == StickyHeaderState(scopes: [scopes[0]], lastLineOffset: 0))
        #expect(
            activeStickyHeader(scopes: scopes, scrollTop: 108, rowHeight: 20, rectForRow: rectForRow)
                == StickyHeaderState(scopes: [scopes[0], scopes[1]], lastLineOffset: -8))
        #expect(
            activeStickyHeader(scopes: scopes, scrollTop: 210, rowHeight: 20, rectForRow: rectForRow)
                == StickyHeaderState(scopes: [scopes[0]], lastLineOffset: -10))

        let foldScopes = [
            StickyScope(headerRow: 0, endRow: 30, depth: 0),
            StickyScope(headerRow: 5, endRow: 15, depth: 1),
        ]
        let foldedRect: (Int) -> StickyRowRect = { row in
            row < 20
                ? StickyRowRect(top: 0, bottom: 28, itemIndex: 0, folded: true)
                : StickyRowRect(
                    top: Double(28 + (row - 20) * 20), bottom: Double(48 + (row - 20) * 20), itemIndex: row - 19,
                    folded: false)
        }
        #expect(
            activeStickyHeader(scopes: foldScopes, scrollTop: 10, rowHeight: 20, rectForRow: foldedRect)
                == StickyHeaderState(scopes: [foldScopes[0]], lastLineOffset: 0))
    }
}
