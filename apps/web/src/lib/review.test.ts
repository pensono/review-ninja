import { describe, expect, it } from "vitest";

import type { ReviewComment, ReviewThread } from "./github/types";
import { pendingComments, threadPlace } from "./review";

const comment = (id: string, options: Partial<ReviewComment> = {}): ReviewComment => ({
  id,
  author: { login: "me", avatarUrl: "" },
  bodyHTML: `<p>${id}</p>`,
  createdAt: "2026-01-01T00:00:00Z",
  isPending: true,
  viewerCanDelete: true,
  url: "",
  ...options,
});

const thread = (id: string, path: string, line: number | null, comments: ReviewComment[], options: Partial<ReviewThread> = {}): ReviewThread => ({
  id,
  path,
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
  comments,
  ...options,
});

describe("pendingComments", () => {
  it("keeps only pending comments, by file in tree order and then by line", () => {
    const items = pendingComments(
      [
        thread("t1", "b.ts", 20, [comment("b20")]),
        thread("t2", "a.ts", 5, [comment("published", { isPending: false })]),
        thread("t3", "b.ts", 3, [comment("b3")]),
        thread("t4", "b.ts", null, [comment("bfile")], { subjectType: "FILE" }),
        thread("t5", "z.ts", 1, [comment("z1")]),
        thread("t6", "c.ts", 1, [comment("c1")]),
      ],
      ["c.ts", "b.ts", "a.ts"],
    );
    expect(items.map((item) => item.comment.id)).toEqual(["c1", "bfile", "b3", "b20", "z1"]);
  });

  it("names who a reply answers", () => {
    const items = pendingComments(
      [
        thread("t1", "a.ts", 1, [
          comment("theirs", { isPending: false, author: { login: "alice", avatarUrl: "" } }),
          comment("mine"),
        ]),
        thread("t2", "a.ts", 2, [comment("new")]),
      ],
      ["a.ts"],
    );
    expect(items.map((item) => [item.comment.id, item.replyTo])).toEqual([
      ["mine", "alice"],
      ["new", null],
    ]);
  });
});

describe("threadPlace", () => {
  it("describes lines, ranges, files, and outdated threads", () => {
    expect(threadPlace(thread("t", "a", 4, []))).toBe("Line 4");
    expect(threadPlace(thread("t", "a", 9, [], { startLine: 4 }))).toBe("Lines 4–9");
    expect(threadPlace(thread("t", "a", null, [], { subjectType: "FILE" }))).toBe("File");
    expect(threadPlace(thread("t", "a", null, []))).toBe("Outdated");
  });
});
