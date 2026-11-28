import { describe, expect, it } from "vitest";

import { affects, isOnIn, toggleKey, turned, withToggle, type PullToggle } from "./changes";
import type { PullDetail } from "./types";

const pull = {
  state: "OPEN",
  isDraft: false,
  files: [{ path: "a.ts", viewed: "UNVIEWED" }],
  threads: [{ id: "t", isResolved: false, viewerCanResolve: true, viewerCanUnresolve: false }],
} as PullDetail;

const toggles: PullToggle[] = [
  { type: "viewed", path: "a.ts", viewed: true },
  { type: "resolve", threadId: "t", resolved: true },
  { type: "closed", closed: true },
  { type: "draft", draft: true },
];

describe("toggles", () => {
  it("share a key with their opposite, and differ from each other", () => {
    for (const toggle of toggles) expect(toggleKey(turned(toggle, false))).toBe(toggleKey(toggle));
    expect(new Set(toggles.map(toggleKey)).size).toBe(toggles.length);
  });

  it("show on the pull request as made, either way", () => {
    for (const toggle of toggles) {
      expect(isOnIn(pull, toggle)).toBe(false);
      const made = withToggle(pull, toggle);
      expect(isOnIn(made, toggle)).toBe(true);
      expect(isOnIn(withToggle(made, turned(toggle, false)), toggle)).toBe(false);
    }
  });
});

describe("affects", () => {
  it("leaves the inbox alone for changes that don't show in it", () => {
    expect(affects({ type: "viewed", path: "a.ts", viewed: true })).toEqual([]);
    expect(affects({ type: "resolve", threadId: "t", resolved: true })).toEqual(["merge-options"]);
    expect(affects({ type: "comment", body: "hi" })).toEqual(["pull"]);
    expect(affects({ type: "submit-review", event: "APPROVE", body: "" })).toContain("inbox");
    expect(affects({ type: "merge", method: "SQUASH", headOid: "abc" })).toContain("inbox");
    expect(affects({ type: "enable-auto-merge", method: "SQUASH", headOid: "abc" })).toEqual(["merge-options"]);
    expect(affects({ type: "disable-auto-merge" })).toEqual(["merge-options"]);
  });
});
