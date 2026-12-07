import { describe, expect, it } from "vitest";

import { intralineHunkRanges, intralineRanges } from "./intraline";
import { buildFileDiff, type DiffRow } from "./model";
import { parsePatch, splitLines } from "./patch";

/** Compact rendering of rows: `old|new marker text`, with `*` for commentable. */
function render(rows: DiffRow[]): string[] {
  return rows.map((r) => {
    const marker = r.kind === "add" ? "+" : r.kind === "del" ? "-" : " ";
    return `${r.oldLine ?? "."}|${r.newLine ?? "."} ${marker}${r.text}${r.commentable ? "" : " (locked)"}`;
  });
}

const lines = (n: number, prefix = "line") =>
  Array.from({ length: n }, (_, i) => `${prefix} ${i + 1}`);

describe("splitLines", () => {
  it("treats a final newline as a terminator, not an empty line", () => {
    expect(splitLines("a\nb\n")).toEqual(["a", "b"]);
    expect(splitLines("a\nb")).toEqual(["a", "b"]);
    expect(splitLines("")).toEqual([]);
    expect(splitLines("\n")).toEqual([""]);
  });

  it("drops carriage returns", () => {
    expect(splitLines("a\r\nb\r\n")).toEqual(["a", "b"]);
  });
});

describe("parsePatch", () => {
  it("parses counts, including the implicit count of one", () => {
    const hunks = parsePatch("@@ -1 +1 @@\n-a\n+b");
    expect(hunks).toEqual([
      {
        oldStart: 1,
        oldCount: 1,
        newStart: 1,
        newCount: 1,
        lines: [
          { kind: "del", text: "a" },
          { kind: "add", text: "b" },
        ],
      },
    ]);
  });

  it("does not mistake a changed line beginning with @@ for a hunk header", () => {
    const hunks = parsePatch("@@ -1,2 +1,2 @@ section\n ctx\n-@@ -9,9 +9,9 @@\n+@@ fixed");
    expect(hunks).toHaveLength(1);
    expect(hunks![0].lines.map((l) => l.text)).toEqual(["ctx", "@@ -9,9 +9,9 @@", "@@ fixed"]);
  });

  it("records missing final newlines on the correct line", () => {
    const hunks = parsePatch(
      "@@ -1,2 +1,2 @@\n a\n-b\n\\ No newline at end of file\n+c\n\\ No newline at end of file",
    );
    expect(hunks![0].lines).toEqual([
      { kind: "context", text: "a" },
      { kind: "del", text: "b", noEol: true },
      { kind: "add", text: "c", noEol: true },
    ]);
  });

  it("rejects text that is not a patch, and truncated hunks", () => {
    expect(parsePatch("not a patch")).toBeNull();
    expect(parsePatch("@@ -1,3 +1,3 @@\n a\n-b")).toBeNull();
  });
});

describe("buildFileDiff", () => {
  it("overlays hunks onto the whole head file", () => {
    const head = lines(12);
    head[5] = "CHANGED 6";
    const patch = [
      "@@ -3,7 +3,7 @@ header",
      " line 3",
      " line 4",
      " line 5",
      "-line 6",
      "+CHANGED 6",
      " line 7",
      " line 8",
      " line 9",
    ].join("\n");

    const diff = buildFileDiff({
      status: "modified",
      patch,
      headText: head.join("\n") + "\n",
      baseText: null,
    })!;

    expect(diff.source).toBe("patch");
    expect(render(diff.rows)).toEqual([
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
    ]);
    expect(diff.changes).toEqual([5]);
    expect(diff.gaps).toEqual([]);
  });

  it("keeps old and new line numbers in step across hunks that change the length", () => {
    // Base: a b c d e f g h i j ; head removes c, adds X Y after h.
    const head = ["a", "b", "d", "e", "f", "g", "h", "X", "Y", "i", "j"];
    const patch = [
      "@@ -1,6 +1,5 @@",
      " a",
      " b",
      "-c",
      " d",
      " e",
      " f",
      "@@ -6,5 +5,7 @@",
      " f",
      " g",
      " h",
      "+X",
      "+Y",
      " i",
      " j",
    ].join("\n");
    // The second hunk overlaps the first's context, which git never emits.
    expect(
      buildFileDiff({ status: "modified", patch, headText: head.join("\n"), baseText: null })!.source,
    ).toBe("hunks");

    const valid = [
      "@@ -1,5 +1,4 @@",
      " a",
      " b",
      "-c",
      " d",
      " e",
      "@@ -7,4 +6,6 @@",
      " g",
      " h",
      "+X",
      "+Y",
      " i",
      " j",
    ].join("\n");
    const diff = buildFileDiff({
      status: "modified",
      patch: valid,
      headText: head.join("\n"),
      baseText: null,
    })!;
    expect(diff.source).toBe("patch");
    expect(render(diff.rows)).toEqual([
      "1|1  a",
      "2|2  b",
      "3|. -c",
      "4|3  d",
      "5|4  e",
      "6|5  f (locked)",
      "7|6  g",
      "8|7  h",
      ".|8 +X",
      ".|9 +Y",
      "9|10  i",
      "10|11  j",
    ]);
    expect(diff.changes).toEqual([2, 8]);
  });

  it("handles hunks with an empty side, which git numbers by the preceding line", () => {
    const patch = "@@ -2,2 +1,0 @@\n-b\n-c";
    const diff = buildFileDiff({ status: "modified", patch, headText: "a\nd\n", baseText: null })!;
    expect(diff.source).toBe("patch");
    expect(render(diff.rows)).toEqual(["1|1  a (locked)", "2|. -b", "3|. -c", "4|2  d (locked)"]);
  });

  it("shows an added file as all additions", () => {
    const diff = buildFileDiff({
      status: "added",
      patch: "@@ -0,0 +1,2 @@\n+a\n+b",
      headText: "a\nb\n",
      baseText: null,
    })!;
    expect(render(diff.rows)).toEqual([".|1 +a", ".|2 +b"]);
    expect(diff.source).toBe("patch");
  });

  it("shows an added file without a patch as all additions", () => {
    const diff = buildFileDiff({ status: "added", patch: null, headText: "a\nb\n", baseText: null })!;
    expect(render(diff.rows)).toEqual([".|1 +a", ".|2 +b"]);
    expect(diff.source).toBe("computed");
  });

  it("shows a deleted file from its patch alone", () => {
    const diff = buildFileDiff({
      status: "removed",
      patch: "@@ -1,2 +0,0 @@\n-a\n-b",
      headText: null,
      baseText: null,
    })!;
    expect(render(diff.rows)).toEqual(["1|. -a", "2|. -b"]);
    expect(diff.source).toBe("patch");
    expect(diff.gaps).toEqual([]);
  });

  it("falls back to a local diff when the patch does not match the file", () => {
    const diff = buildFileDiff({
      status: "modified",
      patch: "@@ -1,2 +1,2 @@\n a\n-b\n+WRONG",
      headText: "a\nc\n",
      baseText: "a\nb\n",
    })!;
    expect(diff.source).toBe("computed");
    expect(render(diff.rows)).toEqual(["1|1  a", "2|. -b", ".|2 +c"]);
  });

  it("diffs locally when GitHub omits the patch, limiting comments to lines near changes", () => {
    const base = lines(10);
    const head = [...base];
    head[0] = "first";
    const diff = buildFileDiff({
      status: "modified",
      patch: null,
      headText: head.join("\n"),
      baseText: base.join("\n"),
    })!;
    expect(diff.source).toBe("computed");
    expect(diff.rows.map((r) => r.commentable)).toEqual([
      true, true, true, true, true, false, false, false, false, false, false,
    ]);
  });

  it("shows hunks with gaps when the file content is unavailable", () => {
    const patch = [
      "@@ -10,7 +10,7 @@",
      " line 10",
      " line 11",
      " line 12",
      "-line 13",
      "+changed",
      " line 14",
      " line 15",
      " line 16",
    ].join("\n");
    const diff = buildFileDiff({ status: "modified", patch, headText: null, baseText: null })!;
    expect(diff.source).toBe("hunks");
    expect(diff.gaps).toEqual([
      { beforeRow: 0, count: 9 },
      { beforeRow: 8, count: null },
    ]);
  });

  it("omits the trailing gap when the patch reaches the end of the file", () => {
    const diff = buildFileDiff({
      status: "modified",
      patch: "@@ -1,2 +1,2 @@\n a\n-b\n+c",
      headText: null,
      baseText: null,
    })!;
    expect(diff.gaps).toEqual([]);
  });

  it("carries the missing-newline marker onto rows", () => {
    const diff = buildFileDiff({
      status: "modified",
      patch: "@@ -1 +1 @@\n-a\n\\ No newline at end of file\n+a",
      headText: "a\n",
      baseText: null,
    })!;
    expect(diff.rows.map((r) => r.noEol ?? false)).toEqual([true, false]);
  });

  it("matches patches against files with CRLF line endings", () => {
    const diff = buildFileDiff({
      status: "modified",
      patch: "@@ -1,2 +1,2 @@\n a\r\n-b\r\n+c\r",
      headText: "a\r\nc\r\n",
      baseText: null,
    })!;
    expect(diff.source).toBe("patch");
    expect(render(diff.rows)).toEqual(["1|1  a", "2|. -b", ".|2 +c"]);
  });

  it("returns null when there is nothing to show", () => {
    expect(
      buildFileDiff({ status: "modified", patch: null, headText: null, baseText: null }),
    ).toBeNull();
  });

  it("marks the words that changed within a replaced line", () => {
    const diff = buildFileDiff({
      status: "modified",
      patch: "@@ -1 +1 @@\n-const total = count + 1;\n+const total = count + 2;",
      headText: "const total = count + 2;\n",
      baseText: null,
    })!;
    expect(diff.rows[0].changed).toEqual([[22, 23]]);
    expect(diff.rows[1].changed).toEqual([[22, 23]]);
  });
});

describe("intralineRanges", () => {
  it("highlights only the indentation when a line is re-indented", () => {
    expect(intralineRanges("  return x;", "    return x;")).toEqual({
      old: [[0, 2]],
      new: [[0, 4]],
    });
  });

  it("gives up on lines that share almost nothing", () => {
    expect(intralineRanges("import a from 'a';", "export default function main() {}")).toBeNull();
  });

  it("merges adjacent changed words into one range", () => {
    const ranges = intralineRanges("call(alpha, beta)", "call(gamma)");
    expect(ranges?.new).toEqual([[5, 10]]);
  });

  it("suppresses punctuation-only overlap noise", () => {
    expect(intralineRanges("foo(bar);", "baz(qux);")).toBeNull();
  });

  it("highlights newly added lines without highlighting shifted unchanged lines in a hunk", () => {
    const oldLines = ["  const result = compute(alpha, beta);", "  return format(result);"];
    const newLines = [
      "  const normalized = normalize(input);",
      "  const result = compute(alpha, beta);",
      "  return format(result, options);",
    ];
    const ranges = intralineHunkRanges(oldLines, newLines);
    expect(ranges.old).toEqual([[], []]);
    expect(ranges.new[0]).toEqual([[2, newLines[0].length]]);
    expect(ranges.new[1]).toEqual([]);
    expect(ranges.new[2]).toHaveLength(1);
    expect(newLines[2].slice(ranges.new[2][0][0], ranges.new[2][0][1])).toBe(", options");
  });

  it("highlights a newly added property line when a statement wraps across multiple lines", () => {
    const oldLines = ["  return { akn: await converter.convert({ ...source, work: input.work }) };"];
    const newLines = [
      "  return {",
      "    akn: await converter.convert({",
      "      ...source,",
      "      work: input.work,",
      "      url: input.url,",
      "    }),",
      "  };",
    ];
    const ranges = intralineHunkRanges(oldLines, newLines);
    expect(ranges.old).toEqual([[]]);
    expect(ranges.new[0]).toEqual([]);
    expect(ranges.new[1]).toEqual([]);
    expect(ranges.new[2]).toEqual([]);
    expect(ranges.new[4]).toEqual([[6, newLines[4].length]]);
    expect(newLines[4].slice(ranges.new[4][0][0], ranges.new[4][0][1])).toBe("url: input.url,");
    expect(ranges.new[6]).toEqual([]);
  });

  it("coalesces connector punctuation flanked by changes without merging structural delimiters", () => {
    const member = intralineRanges("const x = a.b + c;", "const x = d.e + c;");
    expect(member).toEqual({ old: [[10, 13]], new: [[10, 13]] });

    const args = intralineRanges("call(alpha, beta)", "call(gamma, delta)");
    expect(args?.old).toHaveLength(2);
    expect(args?.new).toHaveLength(2);
  });

  it("suppresses broad unrelated multi-line rewrites", () => {
    const oldLines = ["function alpha() {", "  return 1;", "}"];
    const newLines = ["const beta = [2, 3, 4];", "console.log(beta.length);", "export default beta;"];
    const ranges = intralineHunkRanges(oldLines, newLines);
    expect(ranges.old).toEqual([[], [], []]);
    expect(ranges.new).toEqual([[], [], []]);
  });

  it("refines camelCase and snake_case sub-words while expanding mid-word edits to whole words", () => {
    const camel = intralineRanges("cachedSource(input)", "cachedHtmlSource(input)");
    expect(camel).toEqual({ old: [], new: [[6, 10]] });

    const acronym = intralineRanges("const x = getURL(id);", "const x = getURI(id);");
    expect(acronym).toEqual({ old: [[13, 16]], new: [[13, 16]] });

    const snakeNew = "const x = user_account_id;";
    const snake = intralineRanges("const x = user_id;", snakeNew);
    expect(snake?.old).toEqual([]);
    expect(["account_", "_account"]).toContain(snakeNew.slice(snake!.new[0][0], snake!.new[0][1]));

    const midWord = intralineRanges("return value;", "refine value;");
    expect(midWord).toEqual({ old: [[0, 6]], new: [[0, 6]] });

    const typo = intralineRanges("const pet = cat;", "const pet = cart;");
    expect(typo).toEqual({ old: [[12, 15]], new: [[12, 16]] });
  });

  it("aligns similar lines before character refinement in multi-line hunks", () => {
    const oldLines = [
      "  const first = fetchUser(accountId);",
      "  const second = fetchProfile(accountId);",
      "  return merge(first, second);",
    ];
    const newLines = [
      "  const first = fetchAdminUser(accountId);",
      "  const second = fetchProfile(accountId);",
      "  const third = fetchSettings(accountId);",
      "  return merge(first, second, third);",
    ];
    const ranges = intralineHunkRanges(oldLines, newLines);
    expect(ranges.old[0]).toEqual([]);
    expect(newLines[0].slice(ranges.new[0][0][0], ranges.new[0][0][1])).toBe("Admin");
    expect(ranges.old[1]).toEqual([]);
    expect(ranges.new[1]).toEqual([]);
    expect(ranges.new[2]).toEqual([[2, newLines[2].length]]);
    expect(newLines[3].slice(ranges.new[3][0][0], ranges.new[3][0][1])).toBe(", third");
  });

  it("does not highlight unchanged words when a line wraps across multiple lines", () => {
    const oldLines = ["call(alpha, beta, gamma);"];
    const newLines = ["call(", "  alpha,", "  beta,", "  gamma,", ");"];
    const ranges = intralineHunkRanges(oldLines, newLines);
    expect(ranges.old).toEqual([[]]);
    expect(ranges.new).toEqual([[], [], [], [[7, 8]], []]);
  });
});
