import { describe, expect, it } from "vitest";

import { localCommits } from "@/lib/sessions";

import {
  narrowed,
  parseRange,
  pendingCommits,
  pendingRun,
  rangeLabel,
  rangeOf,
  rangeParam,
  rangeRevision,
  rangeSince,
} from "./commits";
import type { PullCommit } from "./github/types";

const commit = (oid: string, parentOid: string | null): PullCommit => ({
  oid,
  shortOid: oid.slice(0, 7),
  headline: `Commit ${oid.slice(0, 3)}`,
  url: "",
  at: "2026-01-01T00:00:00Z",
  author: null,
  parentOid,
});

const commits = [
  commit("aaa1111aaaa", "base000base"),
  commit("bbb2222bbbb", "aaa1111aaaa"),
  commit("ccc3333cccc", "bbb2222bbbb"),
];

describe("commit ranges", () => {
  it("round-trips through the URL parameter", () => {
    expect(rangeParam(commits, { from: 1, to: 1 })).toBe("bbb2222");
    expect(rangeParam(commits, { from: 0, to: 2 })).toBe("aaa1111..ccc3333");
    expect(parseRange("bbb2222", commits)).toEqual({ from: 1, to: 1 });
    expect(parseRange("ccc3333..aaa1111", commits)).toEqual({ from: 0, to: 2 });
  });

  it("ignores parameters that name no commit of the pull request", () => {
    expect(parseRange("fff9999", commits)).toBeNull();
    expect(parseRange("aaa1111..zzz", commits)).toBeNull();
    expect(parseRange("", commits)).toBeNull();
  });

  it("spans every commit given, skipping unknown ones", () => {
    expect(rangeOf(commits, ["ccc3333cccc", "bbb2222bbbb", "elsewhere"])).toEqual({ from: 1, to: 2 });
    expect(rangeOf(commits, ["elsewhere"])).toBeNull();
  });

  it("diffs from the parent of the first commit to the last", () => {
    expect(rangeRevision(commits, { from: 1, to: 2 })).toEqual({ base: "aaa1111aaaa", head: "ccc3333cccc" });
    expect(rangeRevision([commit("root", null)], { from: 0, to: 0 })).toBeNull();
  });

  it("names one commit by its headline and a run by its size", () => {
    expect(rangeLabel(commits, { from: 2, to: 2 })).toBe("Commit ccc");
    expect(rangeLabel(commits, { from: 0, to: 1 })).toBe("2 commits");
  });

  it("lists a session's changes pending on top of the pull request's", () => {
    const local = localCommits([...commits, commit("ddd4444dddd", "ccc3333cccc")], "ddd4444dddd", "empty");
    expect(pendingCommits("ccc3333cccc", local)?.map((pending) => pending.oid)).toEqual([
      "ddd4444dddd",
      "index",
      "worktree",
    ]);
    expect(pendingCommits("ddd4444dddd", local)?.map((pending) => pending.oid)).toEqual(["index", "worktree"]);
    expect(pendingCommits("fff9999ffff", local)).toBeNull();
  });

  it("reads a run reaching into pending changes, which GitHub can't show", () => {
    expect(pendingRun("bbb2222..worktree", commits)).toEqual({ from: "bbb2222bbbb", to: "worktree" });
    expect(pendingRun("index", commits)).toEqual({ from: "index", to: "index" });
    expect(pendingRun("aaa1111..ddd4444", commits)).toEqual({ from: "aaa1111aaaa", to: "ddd4444" });
    expect(pendingRun("aaa1111..ccc3333", commits)).toBeNull();
    expect(pendingRun("--output..worktree", commits)).toBeNull();
    expect(parseRange("bbb2222..worktree", localCommits(commits, "ccc3333cccc", "empty"))).toEqual({
      from: 1,
      to: 4,
    });
  });

  it("names what is staged and what is not in a session's run", () => {
    const local = localCommits(commits, "ccc3333cccc", "empty");
    expect(rangeLabel(local, { from: 2, to: 4 })).toBe("1 commit, staged and unstaged changes");
    expect(rangeLabel(local, { from: 3, to: 4 })).toBe("Staged and unstaged changes");
    expect(rangeLabel(local, { from: 4, to: 4 })).toBe("Unstaged changes");
  });

  it("treats every commit as the whole pull request, unless some aren't listed", () => {
    expect(narrowed({ from: 0, to: 2 }, commits, 3)).toBeNull();
    expect(narrowed({ from: 0, to: 2 }, commits, 150)).toEqual({ from: 0, to: 2 });
    expect(narrowed({ from: 1, to: 2 }, commits, 3)).toEqual({ from: 1, to: 2 });
  });

  it("finds what was pushed after a review", () => {
    expect(rangeSince(commits, "aaa1111aaaa")).toEqual({ from: 1, to: 2 });
    expect(rangeSince(commits, "ccc3333cccc")).toBe("current");
    expect(rangeSince(commits, "force-pushed-away")).toBeNull();
  });
});
