import { describe, expect, it } from "vitest";

import { bySessionUpdate, projectOf, readSession, type SessionMeta } from "./cursor-sessions";

describe("readSession", () => {
  const grokWorktree = "/Users/me/.grok/build-desktop/worktrees/regbase-research-2/36a58e";

  it("reads a pinned non-archived Grok Build session meta", () => {
    const meta: SessionMeta = {
      sessionId: "s1",
      title: "Global law tracking",
      isArchived: false,
      pinnedAtMs: 1_796_675_073_413,
      updatedAtMs: Date.UTC(2026, 10, 25),
      workspacePaths: [grokWorktree],
    };
    expect(readSession("fallback", meta)).toEqual({
      id: "s1",
      name: "Global law tracking",
      folder: grokWorktree,
      project: "regbase-research-2",
      branch: null,
      updatedAt: "2026-11-25T00:00:00.000Z",
    });
  });

  it("leaves out archived and unpinned sessions", () => {
    expect(
      readSession("s1", { sessionId: "s1", title: "Old", isArchived: true, pinnedAtMs: 1000, updatedAtMs: 2000 }),
    ).toBeNull();
    expect(readSession("s2", { sessionId: "s2", title: "Unpinned", isArchived: false, updatedAtMs: 2000 })).toBeNull();
  });

  it("falls back to New Agent, fallback id, and createdAtMs when optional fields are missing", () => {
    expect(
      readSession("dir-id", {
        title: "   ",
        isArchived: false,
        pinnedAtMs: 1000,
        createdAtMs: Date.UTC(2026, 10, 25),
        workspacePaths: [],
      }),
    ).toEqual({
      id: "dir-id",
      name: "New Agent",
      folder: null,
      project: null,
      branch: null,
      updatedAt: "2026-11-25T00:00:00.000Z",
    });
  });
});

describe("projectOf", () => {
  it("names Grok Build and Cursor worktrees for the repository they came from", () => {
    expect(projectOf("/Users/me/.cursor/worktrees/regbase-research/jiu2")).toBe("regbase-research");
    expect(projectOf("/Users/me/.grok/build-desktop/worktrees/regbase-research-2/36a58e")).toBe("regbase-research-2");
    expect(projectOf("/Users/me/code/regbase-research")).toBe("regbase-research");
    expect(projectOf("/Users/me/.cursor/review-ninja-2")).toBe("review-ninja-2");
  });
});

describe("bySessionUpdate", () => {
  it("puts the most recent first and the unknown last", () => {
    const at = (id: string, updatedAt: string | null) => ({
      id,
      name: id,
      folder: null,
      project: null,
      branch: null,
      updatedAt,
    });
    const sorted = [at("old", "2026-01-01T00:00:00Z"), at("cloud", null), at("new", "2026-02-01T00:00:00Z")].sort(
      bySessionUpdate,
    );
    expect(sorted.map((session) => session.id)).toEqual(["new", "old", "cloud"]);
  });
});
