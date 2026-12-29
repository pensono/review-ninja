import { describe, expect, it } from "vitest";

import type { ReviewThread } from "@/lib/github/types";

import { buildLayout, findChangeJump, scrollOffsetForBlock, type DisplayItem, type LayoutInput } from "./layout";
import { buildFileDiff } from "./model";

/** A 30-line file where line 10 is replaced and two lines are added after line 20. */
function sampleDiff() {
  const base = Array.from({ length: 30 }, (_, i) => `line ${i + 1}`);
  const head = [...base];
  head[9] = "TEN";
  head.splice(20, 0, "new a", "new b");
  const diff = buildFileDiff({
    status: "modified",
    patch: null,
    headText: head.join("\n"),
    baseText: base.join("\n"),
  });
  return diff!;
}

function thread(overrides: Partial<ReviewThread>): ReviewThread {
  return {
    id: "t1",
    path: "file.ts",
    line: 1,
    startLine: null,
    side: "RIGHT",
    startSide: null,
    subjectType: "LINE",
    isResolved: false,
    isOutdated: false,
    viewerCanReply: true,
    viewerCanResolve: true,
    viewerCanUnresolve: false,
    comments: [],
    ...overrides,
  };
}

function layout(overrides: Partial<LayoutInput> = {}) {
  return buildLayout({
    diff: sampleDiff(),
    mode: "unified",
    collapseUnchanged: false,
    expandedFolds: new Set(),
    threads: [],
    composer: null,
    ...overrides,
  });
}

function describeItem(item: DisplayItem): string {
  switch (item.type) {
    case "line":
      return `${item.cell.row.kind}:${item.cell.row.text}`;
    case "pair":
      return `${item.left?.row.text ?? "∅"} | ${item.right?.row.text ?? "∅"}`;
    case "fold":
      return `fold(${item.count})`;
    case "gap":
      return `gap(${item.count})`;
    case "thread":
      return `thread:${item.thread.id}`;
    case "composer":
      return "composer";
  }
}

describe("buildLayout", () => {
  it("shows every row of the file in unified mode", () => {
    const { items, changeItems } = layout();
    // 30 base lines + 1 extra row for the replaced line + 2 added lines.
    expect(items).toHaveLength(33);
    expect(changeItems.map((i) => describeItem(items[i]))).toEqual(["del:line 10", "add:new a"]);
  });

  it("pairs deletions with additions in split mode", () => {
    const { items, changeItems, rowToItem } = layout({ mode: "split" });
    expect(items).toHaveLength(32);
    expect(describeItem(items[9])).toBe("line 10 | TEN");
    expect(describeItem(items[20])).toBe("∅ | new a");
    expect(describeItem(items[0])).toBe("line 1 | line 1");
    expect(changeItems).toEqual([9, 20]);
    // Both halves of a pair resolve to the same item.
    expect(rowToItem[9]).toBe(9);
    expect(rowToItem[10]).toBe(9);
  });

  it("folds unchanged runs, keeping context around changes", () => {
    const { items } = layout({ collapseUnchanged: true });
    expect(items.map(describeItem)).toEqual([
      "fold(6)",
      "context:line 7",
      "context:line 8",
      "context:line 9",
      "del:line 10",
      "add:TEN",
      "context:line 11",
      "context:line 12",
      "context:line 13",
      "fold(4)",
      "context:line 18",
      "context:line 19",
      "context:line 20",
      "add:new a",
      "add:new b",
      "context:line 21",
      "context:line 22",
      "context:line 23",
      "fold(7)",
    ]);
  });

  it("expands a fold completely, not one line at a time", () => {
    const collapsed = layout({ collapseUnchanged: true });
    const first = collapsed.items[0];
    if (first.type !== "fold") throw new Error("expected a fold");
    const { items } = layout({ collapseUnchanged: true, expandedFolds: new Set([first.foldId]) });
    expect(items.slice(0, 7).map(describeItem)).toEqual([
      "context:line 1",
      "context:line 2",
      "context:line 3",
      "context:line 4",
      "context:line 5",
      "context:line 6",
      "context:line 7",
    ]);
    expect(items.filter((i) => i.type === "fold")).toHaveLength(2);
  });

  it("leaves short unchanged runs unfolded", () => {
    const diff = buildFileDiff({
      status: "modified",
      patch: null,
      headText: ["A", "2", "3", "4", "5", "6", "7", "8", "9", "J"].join("\n"),
      baseText: ["1", "2", "3", "4", "5", "6", "7", "8", "9", "10"].join("\n"),
    })!;
    // Lines 2-9 minus three lines of context on each side leaves 2: too few to fold.
    const { items } = layout({ diff, collapseUnchanged: true });
    expect(items.some((i) => i.type === "fold")).toBe(false);
  });

  it("places threads after their line and keeps that line out of folds", () => {
    const threads = [
      thread({ id: "right", line: 28, side: "RIGHT" }),
      thread({ id: "left", line: 10, side: "LEFT" }),
      thread({ id: "outdated", line: null, isOutdated: true }),
      thread({ id: "file", line: null, subjectType: "FILE" }),
    ];
    const { items, unanchored } = layout({ threads, collapseUnchanged: true });
    const described = items.map(describeItem);

    expect(described.slice(described.indexOf("del:line 10"), described.indexOf("add:TEN") + 1)).toEqual(
      ["del:line 10", "thread:left", "add:TEN"],
    );
    // New line 28 is base line 26.
    expect(described.slice(described.indexOf("context:line 26"))).toEqual([
      "context:line 26",
      "thread:right",
      "context:line 27",
      "context:line 28",
      "context:line 29",
      // A single leftover line is too short a run to fold.
      "context:line 30",
    ]);
    expect(unanchored.map((t) => t.id)).toEqual(["outdated", "file"]);
    // Threads without a line lead the list, ahead of any code.
    expect(described.slice(0, 2)).toEqual(["thread:outdated", "thread:file"]);
  });

  it("marks collapsed threads on their line and keeps that line out of folds", () => {
    const threads = [
      thread({ id: "resolved", line: 28, side: "RIGHT", isResolved: true }),
      thread({ id: "open", line: 10, side: "LEFT" }),
    ];
    const { items, collapsedThreads } = layout({
      threads,
      collapseUnchanged: true,
      collapsedThreads: new Set(["resolved"]),
    });
    const described = items.map(describeItem);
    expect(described).not.toContain("thread:resolved");
    expect(described).toContain("thread:open");
    // New line 28 is base line 26.
    expect(described).toContain("context:line 26");
    const [[row, marked]] = [...collapsedThreads];
    expect(sampleDiff().rows[row].newLine).toBe(28);
    expect(marked.map((t) => t.id)).toEqual(["resolved"]);
  });

  it("puts a whole-file composer first", () => {
    const { items, changeItems } = layout({ composer: "file" });
    expect(describeItem(items[0])).toBe("composer");
    expect(describeItem(items[changeItems[0]])).toBe("del:line 10");
  });

  it("places the composer under the last line of its range", () => {
    const { items } = layout({
      composer: { rowIndex: 10, startRowIndex: 9, side: "RIGHT" },
    });
    expect(describeItem(items[10])).toBe("add:TEN");
    expect(describeItem(items[11])).toBe("composer");
  });

  it("marks unknown stretches when only hunks are available", () => {
    const diff = buildFileDiff({
      status: "modified",
      patch: "@@ -10,7 +10,7 @@\n a\n b\n c\n-d\n+D\n e\n f\n g",
      headText: null,
      baseText: null,
    })!;
    const { items } = layout({ diff });
    expect(describeItem(items[0])).toBe("gap(9)");
    expect(describeItem(items[items.length - 1])).toBe("gap(null)");
  });

  it("keeps code contiguous and collects floating threads & composer in floating mode", () => {
    const threads = [
      thread({ id: "open", line: 28, startLine: 26, side: "RIGHT" }),
      thread({ id: "resolved", line: 10, side: "LEFT", isResolved: true }),
      thread({ id: "outdated", line: null, isOutdated: true }),
      thread({ id: "file-collapsed", line: null, subjectType: "FILE", isResolved: true }),
    ];
    const result = layout({
      threads,
      collapseUnchanged: true,
      collapsedThreads: new Set(["resolved", "file-collapsed"]),
      composer: { rowIndex: 10, startRowIndex: 9, side: "RIGHT" },
      floatingComments: true,
    });
    const described = result.items.map(describeItem);

    expect(described).not.toContain("thread:open");
    expect(described).not.toContain("thread:outdated");
    expect(described).not.toContain("composer");
    expect(described[0]).toBe("thread:file-collapsed");
    expect(described).toContain("context:line 26");
    expect([...result.openRowThreads.values()].flat().map((t) => t.id)).toEqual(["open"]);
    expect([...result.collapsedThreads.values()].flat().map((t) => t.id)).toEqual(["resolved"]);
    expect(result.floatingThreads.map((entry) => entry.thread.id)).toEqual(["open", "outdated"]);
    expect(result.floatingThreads[0].rowIndex).not.toBeNull();
    expect(result.floatingThreads[0].startRowIndex).not.toBeNull();
    expect(result.floatingThreads[1].rowIndex).toBeNull();
    expect(result.floatingComposer).toEqual({ rowIndex: 10, startRowIndex: 9, side: "RIGHT" });
  });

  it("records inclusive item ranges for each change block", () => {
    const unified = layout({ mode: "unified", collapseUnchanged: false });
    expect(unified.changeBlocks).toHaveLength(2);
    expect(unified.changeBlocks[0].first).toBe(unified.changeItems[0]);
    // Replaced line 10 is 1 del + 1 add in unified mode -> 2 items.
    expect(unified.changeBlocks[0].last - unified.changeBlocks[0].first + 1).toBe(2);
    // Two added lines -> 2 items.
    expect(unified.changeBlocks[1].last - unified.changeBlocks[1].first + 1).toBe(2);

    const split = layout({ mode: "split", collapseUnchanged: false });
    expect(split.changeBlocks).toHaveLength(2);
    // Replaced line 10 pairs into a single split row.
    expect(split.changeBlocks[0].last - split.changeBlocks[0].first + 1).toBe(1);
    expect(split.changeBlocks[1].last - split.changeBlocks[1].first + 1).toBe(2);
  });

  it("anchors threads approximately by excerpt and nearest line when the diff shifted", () => {
    const base = ["alpha", "beta", "gamma", "delta", "epsilon", "zeta", "eta"];
    const head = ["added-1", "added-2", "added-3", "alpha", "beta", "gamma", "DELTA_REWRITTEN", "epsilon", "zeta"];
    const diff = buildFileDiff({
      status: "modified",
      patch: null,
      headText: head.join("\n"),
      baseText: base.join("\n"),
    })!;

    const threads = [
      // Shifted down 3 lines: was line 5 ("epsilon"), now line 8.
      thread({
        id: "shifted",
        line: 5,
        excerpt: [
          { kind: "context", number: 4, text: "delta", commented: false },
          { kind: "context", number: 5, text: "epsilon", commented: true },
        ],
      }),
      // Rewritten line 4 ("delta" -> "DELTA_REWRITTEN"): context lines above ("beta", "gamma") still match.
      thread({
        id: "rewritten",
        line: 4,
        excerpt: [
          { kind: "context", number: 2, text: "beta", commented: false },
          { kind: "context", number: 3, text: "gamma", commented: false },
          { kind: "context", number: 4, text: "delta", commented: true },
        ],
      }),
      // Past end of file with no excerpt: falls back to closest line (last line "zeta").
      thread({ id: "past-end", line: 99 }),
      // File-level thread remains unanchored.
      thread({ id: "whole-file", line: null, subjectType: "FILE" }),
    ];

    const result = buildLayout({
      diff,
      mode: "unified",
      collapseUnchanged: false,
      expandedFolds: new Set(),
      threads,
      composer: null,
      approximateThreads: true,
    });
    const described = result.items.map(describeItem);

    expect(described[described.indexOf("thread:shifted") - 1]).toBe("context:epsilon");
    expect(described[described.indexOf("thread:rewritten") - 1]).toBe("add:DELTA_REWRITTEN");
    expect(described[described.indexOf("thread:past-end") - 1]).toBe("context:zeta");
    expect(result.unanchored.map((t) => t.id)).toEqual(["whole-file"]);
  });
});

describe("findChangeJump", () => {
  it("skips blocks fully inside the middle half and centers the next one", () => {
    // Viewport height 800 -> middle half is [scrollY + 200, scrollY + 600].
    const blocks = [
      { top: 300, bottom: 340 }, // inside [200, 600]
      { top: 420, bottom: 480 }, // also inside [200, 600]
      { top: 580, bottom: 640 }, // straddles q3 = 600 -> next target
      { top: 1200, bottom: 1260 },
    ];

    expect(findChangeJump(blocks, 0, 800, 2000, 1)).toEqual({ index: 2, scrollY: 210 });
    expect(findChangeJump(blocks, 210, 800, 2000, 1)).toEqual({ index: 3, scrollY: 830 });
  });

  it("aligns blocks taller than the middle half with their top a quarter down and advances cleanly", () => {
    const blocks = [
      { top: 300, bottom: 340 },
      { top: 900, bottom: 1500 }, // height 600 > 400
      { top: 1700, bottom: 1740 },
    ];

    expect(scrollOffsetForBlock(blocks[1], 800, 3000)).toBe(700);
    expect(findChangeJump(blocks, 0, 800, 3000, 1)).toEqual({ index: 1, scrollY: 700 });
    expect(findChangeJump(blocks, 700, 800, 3000, 1)).toEqual({ index: 2, scrollY: 1320 });
    expect(findChangeJump(blocks, 1320, 800, 3000, -1)).toEqual({ index: 1, scrollY: 700 });
    expect(findChangeJump(blocks, 700, 800, 3000, -1)).toEqual({ index: 0, scrollY: 0 });
    expect(findChangeJump(blocks, 0, 800, 3000, -1)).toBeNull();
  });

  it("clamps at maxScrollY and returns null once at the end of the file", () => {
    const blocks = [
      { top: 100, bottom: 140 },
      { top: 1700, bottom: 1740 },
    ];
    expect(findChangeJump(blocks, 0, 800, 1200, 1)).toEqual({ index: 1, scrollY: 1200 });
    expect(findChangeJump(blocks, 1200, 800, 1200, 1)).toBeNull();
  });
});
