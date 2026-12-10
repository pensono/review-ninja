import { describe, expect, it } from "vitest";

import type { ReviewThread } from "@/lib/github/types";

import { buildLayout, type DisplayItem, type LayoutInput } from "./layout";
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
});
