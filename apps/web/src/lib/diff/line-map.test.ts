import { describe, expect, it } from "vitest";

import type { ChangedFile, ReviewThread } from "@/lib/github/types";

import { commentableHeadLines, LineMap, RunLines, runLines, withRunComments } from "./line-map";
import type { FileDiff } from "./model";

/** Lines 1–10 become: 1, 2, THREE, three-b, 4, 5–8, x, y, 9, 10. */
const PATCH = ["@@ -2,3 +2,4 @@", " two", "-three", "+THREE", "+three-b", " four", "@@ -8,0 +10,2 @@", "+x", "+y"].join(
  "\n",
);

function file(path: string, patch: string | null, extra: Partial<ChangedFile> = {}): ChangedFile {
  return { path, previousPath: null, status: "modified", additions: 1, deletions: 1, patch, viewed: "UNVIEWED", ...extra };
}

function thread(line: number | null, extra: Partial<ReviewThread> = {}): ReviewThread {
  return {
    id: "t",
    path: "a.ts",
    line,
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
    ...extra,
  };
}

describe("LineMap", () => {
  it("follows unchanged lines forward", () => {
    const map = LineMap.of(PATCH)!;
    expect([1, 2, 4, 8, 9, 10].map((line) => map.forward(line))).toEqual([1, 2, 5, 9, 12, 13]);
    expect(map.forward(3)).toBeNull();
  });

  it("follows unchanged lines back", () => {
    const map = LineMap.of(PATCH)!;
    expect([1, 2, 5, 9, 12, 13].map((line) => map.backward(line))).toEqual([1, 2, 4, 8, 9, 10]);
    expect([3, 4, 10, 11].map((line) => map.backward(line))).toEqual([null, null, null, null]);
  });

  it("maps edited or added lines back to the nearest pre-patch line", () => {
    const map = LineMap.of(PATCH)!;
    expect([1, 2, 3, 4, 5, 9, 10, 11, 12, 13].map((line) => map.backwardNearest(line))).toEqual([
      1, 2, 4, 4, 4, 8, 9, 9, 9, 10,
    ]);
  });
});

describe("commentableHeadLines", () => {
  it("takes comments on the head lines of hunks", () => {
    expect(commentableHeadLines(PATCH)).toEqual(new Set([2, 3, 4, 5, 10, 11]));
    expect(commentableHeadLines("not a patch")).toBeNull();
  });
});

describe("runLines", () => {
  it("leaves a run ending at the head alone", () => {
    const lines = runLines("a.ts", [file("a.ts", PATCH)], null, true);
    expect(lines?.headPath).toBe("a.ts");
    expect(lines?.headLine(3)).toBe(3);
    expect(lines?.headLine(7)).toBeNull();
  });

  it("follows a run to the head through later commits", () => {
    const everyLine = ["@@ -1,13 +1,13 @@", ...Array.from({ length: 13 }, (_, i) => ` ${i + 1}`)].join("\n");
    const later = [file("b.ts", PATCH, { previousPath: "a.ts", status: "renamed" })];
    const lines = runLines("a.ts", [file("b.ts", everyLine)], later, true);
    expect(lines?.headPath).toBe("b.ts");
    expect(lines?.headLine(9)).toBe(12);
    expect(lines?.headLine(3)).toBeNull();
  });

  it("cannot follow files it cannot see", () => {
    const pull = [file("a.ts", PATCH)];
    expect(runLines("a.ts", pull, [file("a.ts", "@@ -1 +0,0 @@\n-a", { status: "removed" })], true)).toBeNull();
    expect(runLines("a.ts", pull, [], false)).toBeNull();
    expect(runLines("a.ts", pull, [], true)?.headLine(2)).toBe(2);
    expect(runLines("c.ts", pull, null, true)).toBeNull();
  });
});

describe("RunLines", () => {
  const lines = new RunLines("a.ts", LineMap.of(PATCH)!, new Set([2, 5]));

  it("places conversations on the run's lines", () => {
    expect(lines.place(thread(12, { startLine: 5, startSide: "RIGHT" }))).toMatchObject({ line: 9, startLine: 4 });
    expect(lines.place(thread(11))).toBeNull();
    expect(lines.place(thread(1, { side: "LEFT" }))).toBeNull();
    expect(lines.place(thread(null, { subjectType: "FILE" }))).not.toBeNull();
  });

  it("places conversations approximately when lines were edited in later commits", () => {
    expect(lines.placeApproximate(thread(12, { startLine: 5, startSide: "RIGHT" }))).toMatchObject({
      line: 9,
      startLine: 4,
    });
    expect(lines.placeApproximate(thread(11))).toMatchObject({ line: 9 });
    expect(lines.placeApproximate(thread(1, { side: "LEFT" }))).toMatchObject({ line: 1, side: "LEFT" });
    expect(lines.placeApproximate(thread(null, { subjectType: "FILE" }))).toMatchObject({ subjectType: "FILE" });
  });

  it("takes comments only on lines that carry over", () => {
    const row = (newLine: number | null) => ({
      kind: newLine === null ? ("del" as const) : ("context" as const),
      oldLine: 1,
      newLine,
      text: "",
      commentable: true,
      changed: [],
    });
    const diff = { rows: [row(2), row(3), row(null)] } as unknown as FileDiff;
    expect(withRunComments(diff, lines).rows.map((r) => r.commentable)).toEqual([true, false, false]);
    expect(withRunComments(diff, null).rows.map((r) => r.commentable)).toEqual([false, false, false]);
  });
});
