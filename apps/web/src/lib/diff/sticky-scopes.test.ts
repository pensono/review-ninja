import { describe, expect, it } from "vitest";

import type { DiffRow, FileDiff } from "./model";
import { activeStickyHeader, computeStickyScopes, type StickyRowRect } from "./sticky-scopes";

function fileDiff(lines: string[], path = "src/example.ts"): { diff: FileDiff; path: string } {
  const rows: DiffRow[] = lines.map((text, i) => ({
    kind: "context",
    oldLine: i + 1,
    newLine: i + 1,
    text,
    commentable: false,
  }));
  return {
    diff: { rows, changes: [], gaps: [], source: "content" },
    path,
  };
}

describe("computeStickyScopes (VS Code models)", () => {
  it("outline model matches VS Code TS/JS symbols: classes, methods, hooks, named objects, properties, callbacks, skipping control flow", () => {
    const lines = [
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
    ];
    const { diff, path } = fileDiff(lines, "src/widget.tsx");
    const scopes = computeStickyScopes(diff, path, "outline").new;

    expect(scopes).toEqual([
      { headerRow: 0, endRow: 12, depth: 0 },
      { headerRow: 1, endRow: 11, depth: 1 },
      { headerRow: 14, endRow: 33, depth: 0 },
      { headerRow: 17, endRow: 21, depth: 1 },
      { headerRow: 24, endRow: 26, depth: 1 },
      { headerRow: 27, endRow: 31, depth: 1 },
      { headerRow: 28, endRow: 30, depth: 2 },
    ]);
  });

  it("outline model tracks Swift structs, computed properties, @Test funcs, and ignores SwiftUI trailing closures", () => {
    const lines = [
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
    ];
    const { diff, path } = fileDiff(lines, "apps/mac/FilePane.swift");
    const scopes = computeStickyScopes(diff, path, "outline").new;

    expect(scopes).toEqual([
      { headerRow: 1, endRow: 18, depth: 0 },
      { headerRow: 2, endRow: 8, depth: 1 },
      { headerRow: 10, endRow: 17, depth: 1 },
    ]);
  });

  it("supports folding model (control flow + #region markers) and indentation model + unknown-extension fallback", () => {
    const code = fileDiff(
      [
        "// #region Helpers", // 0
        "function work(items: number[]) {", // 1
        "  if (items.length > 0) {", // 2
        "    return items[0];", // 3
        "  }", // 4
        "}", // 5
        "// #endregion", // 6
      ],
      "src/helpers.ts",
    );

    // Outline skips `if` and `#region`
    expect(computeStickyScopes(code.diff, code.path, "outline").new).toEqual([
      { headerRow: 1, endRow: 5, depth: 0 },
    ]);

    // Folding includes `#region`, `function`, AND `if`
    expect(computeStickyScopes(code.diff, code.path, "folding").new).toEqual([
      { headerRow: 0, endRow: 6, depth: 0 },
      { headerRow: 1, endRow: 5, depth: 1 },
      { headerRow: 2, endRow: 4, depth: 2 },
    ]);

    // Indentation sticks indented blocks without needing language knowledge
    const plain = fileDiff(
      [
        "section A", // 0
        "  subsection 1", // 1
        "    item x", // 2
        "    item y", // 3
        "section B", // 4
        "  item z", // 5
      ],
      "notes.txt",
    );
    // Outline falls back to indentation for unknown file types (matching VS Code cascade)
    expect(computeStickyScopes(plain.diff, plain.path, "outline").new).toEqual([
      { headerRow: 0, endRow: 3, depth: 0 },
      { headerRow: 1, endRow: 3, depth: 1 },
      { headerRow: 4, endRow: 5, depth: 0 },
    ]);
    expect(computeStickyScopes(plain.diff, plain.path, "indentation").new).toEqual([
      { headerRow: 0, endRow: 3, depth: 0 },
      { headerRow: 1, endRow: 3, depth: 1 },
      { headerRow: 4, endRow: 5, depth: 0 },
    ]);
  });

  it("folding model includes both the top signature line and the opening brace line for multiline headers", () => {
    const ts = fileDiff(
      [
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
      ],
      "src/search.ts",
    );
    expect(computeStickyScopes(ts.diff, ts.path, "folding").new).toEqual([
      { headerRow: 0, endRow: 10, depth: 0 },
      { headerRow: 3, endRow: 10, depth: 1 },
      { headerRow: 4, endRow: 9, depth: 2 },
      { headerRow: 7, endRow: 9, depth: 3 },
    ]);

    const py = fileDiff(
      [
        "async def run(", // 0
        "    self,", // 1
        "    x: int,", // 2
        ") -> int:", // 3
        "    if x > 0:", // 4
        "        return x", // 5
      ],
      "worker.py",
    );
    expect(computeStickyScopes(py.diff, py.path, "folding").new).toEqual([
      { headerRow: 0, endRow: 5, depth: 0 },
      { headerRow: 3, endRow: 5, depth: 1 },
      { headerRow: 4, endRow: 5, depth: 2 },
    ]);
  });

  it("handles Rust lifetimes, where clauses, and Python/Markdown scopes", () => {
    const rust = fileDiff(
      [
        "impl<'a, T> Parser<'a, T>", // 0
        "where", // 1
        "    T: Clone,", // 2
        "{", // 3
        "    pub fn parse(&mut self, input: &'a str) -> Option<char> {", // 4
        "        let brace = '{';", // 5
        "        Some(brace)", // 6
        "    }", // 7
        "}", // 8
      ],
      "src/parser.rs",
    );
    expect(computeStickyScopes(rust.diff, rust.path).new).toEqual([
      { headerRow: 0, endRow: 8, depth: 0 },
      { headerRow: 4, endRow: 7, depth: 1 },
    ]);

    const py = fileDiff(
      [
        "class Worker:", // 0
        "    async def run(", // 1
        "        self,", // 2
        "    ):", // 3
        '        """', // 4
        "        def fake():", // 5
        '        """', // 6
        "        return 1", // 7
        "", // 8
        "def helper():", // 9
        "    a = 1", // 10
        "    return a", // 11
      ],
      "worker.py",
    );
    expect(computeStickyScopes(py.diff, py.path).new).toEqual([
      { headerRow: 0, endRow: 7, depth: 0 },
      { headerRow: 1, endRow: 7, depth: 1 },
      { headerRow: 9, endRow: 11, depth: 0 },
    ]);

    const md = fileDiff(
      [
        "# Guide", // 0
        "Intro", // 1
        "## Setup", // 2
        "```sh", // 3
        "# not a heading", // 4
        "```", // 5
        "Done", // 6
      ],
      "README.md",
    );
    expect(computeStickyScopes(md.diff, md.path).new).toEqual([
      { headerRow: 0, endRow: 6, depth: 0 },
      { headerRow: 2, endRow: 6, depth: 1 },
    ]);
  });

  it("tracks old and new sides separately across edits and resets at partial-diff gaps", () => {
    const rows: DiffRow[] = [
      { kind: "del", oldLine: 1, newLine: null, text: "function oldName() {", commentable: true }, // 0
      { kind: "add", oldLine: null, newLine: 1, text: "function newName() {", commentable: true }, // 1
      { kind: "context", oldLine: 2, newLine: 2, text: "  const a = 1;", commentable: true }, // 2
      { kind: "context", oldLine: 3, newLine: 3, text: "  return a;", commentable: true }, // 3
      { kind: "context", oldLine: 4, newLine: 4, text: "}", commentable: true }, // 4
      { kind: "context", oldLine: 50, newLine: 50, text: "function second() {", commentable: true }, // 5
      { kind: "context", oldLine: 51, newLine: 51, text: "  return 2;", commentable: true }, // 6
      { kind: "context", oldLine: 52, newLine: 52, text: "}", commentable: true }, // 7
    ];
    const diff: FileDiff = {
      rows,
      changes: [0],
      gaps: [{ beforeRow: 5, count: 45 }],
      source: "hunks",
    };
    const scopes = computeStickyScopes(diff, "src/foo.ts");
    expect(scopes.old).toEqual([
      { headerRow: 0, endRow: 4, depth: 0 },
      { headerRow: 5, endRow: 7, depth: 0 },
    ]);
    expect(scopes.new).toEqual([
      { headerRow: 1, endRow: 4, depth: 0 },
      { headerRow: 5, endRow: 7, depth: 0 },
    ]);
  });
});

describe("activeStickyHeader", () => {
  const rowRect =
    (rowHeight = 20) =>
    (rowIndex: number): StickyRowRect => ({
      top: rowIndex * rowHeight,
      bottom: (rowIndex + 1) * rowHeight,
      itemIndex: rowIndex,
      folded: false,
    });

  it("sticks nested scopes, respects maxLines, avoids mixing siblings, and smoothly pushes out", () => {
    const scopes = [
      { headerRow: 0, endRow: 10, depth: 0 },
      { headerRow: 2, endRow: 6, depth: 1 },
      { headerRow: 12, endRow: 20, depth: 0 },
    ];

    expect(activeStickyHeader(scopes, 0, 20, rowRect())).toEqual({ scopes: [], lastLineOffset: 0 });
    expect(activeStickyHeader(scopes, 50, 20, rowRect())).toEqual({
      scopes: [scopes[0], scopes[1]],
      lastLineOffset: 0,
    });
    expect(activeStickyHeader(scopes, 50, 20, rowRect(), 1)).toEqual({
      scopes: [scopes[0]],
      lastLineOffset: 0,
    });
    expect(activeStickyHeader(scopes, 108, 20, rowRect())).toEqual({
      scopes: [scopes[0], scopes[1]],
      lastLineOffset: -8,
    });

    const tightSiblings = [
      { headerRow: 0, endRow: 10, depth: 0 },
      { headerRow: 11, endRow: 20, depth: 0 },
    ];
    expect(activeStickyHeader(tightSiblings, 210, 20, rowRect())).toEqual({
      scopes: [tightSiblings[0]],
      lastLineOffset: -10,
    });
  });

  it("skips scopes completely hidden inside a single collapsed fold", () => {
    const scopes = [
      { headerRow: 0, endRow: 30, depth: 0 },
      { headerRow: 5, endRow: 15, depth: 1 },
    ];
    const rectForRow = (row: number): StickyRowRect =>
      row < 20
        ? { top: 0, bottom: 28, itemIndex: 0, folded: true }
        : { top: 28 + (row - 20) * 20, bottom: 48 + (row - 20) * 20, itemIndex: row - 19, folded: false };

    expect(activeStickyHeader(scopes, 10, 20, rectForRow)).toEqual({
      scopes: [scopes[0]],
      lastLineOffset: 0,
    });
  });
});
