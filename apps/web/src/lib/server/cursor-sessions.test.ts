import { describe, expect, it } from "vitest";

import { bySessionUpdate, draftTitle, parsePins, projectOf, readSession, type HeaderRow } from "./cursor-sessions";

function row(header: object, extra: Partial<HeaderRow> = {}): HeaderRow {
  return { id: "s1", archived: false, updatedAt: Date.UTC(2026, 10, 25), value: JSON.stringify(header), ...extra };
}

describe("readSession", () => {
  const worktree = "/Users/me/.cursor/worktrees/regbase-research/jiu2";

  it("takes the folder and latest branch from where the agent works", () => {
    const session = readSession(
      "s1",
      row({
        name: "Global law tracking",
        workspaceIdentifier: { uri: { fsPath: worktree } },
        trackedGitRepos: [
          { repoPath: `${worktree}/.pr-1`, branches: [{ branchName: "elsewhere", lastInteractionAt: 9 }] },
          {
            repoPath: worktree,
            branches: [
              { branchName: "cursor/new", lastInteractionAt: 5 },
              { branchName: "cursor/old", lastInteractionAt: 2 },
            ],
          },
        ],
      }),
      null,
    );
    expect(session).toEqual({
      id: "s1",
      name: "Global law tracking",
      folder: worktree,
      project: "regbase-research",
      branch: "cursor/new",
      updatedAt: "2026-11-25T00:00:00.000Z",
    });
  });

  it("leaves out archived sessions", () => {
    expect(readSession("s1", row({ name: "Old" }, { archived: true }), null)).toBeNull();
  });

  it("names a draft by its prompt, and a cloud agent it knows nothing about as such", () => {
    expect(readSession("s1", row({}), "Let's combine the clients")?.name).toBe("Let's combine the clients");
    expect(readSession("bc-1", undefined, null)).toMatchObject({ name: "Cloud agent", folder: null, updatedAt: null });
  });
});

describe("draftTitle", () => {
  it("is the first line of the unsent prompt, shortened", () => {
    expect(draftTitle(JSON.stringify({ text: "\n  First line  \nSecond" }))).toBe("First line");
    expect(draftTitle(JSON.stringify({ text: "x".repeat(100) }))).toHaveLength(80);
    expect(draftTitle(JSON.stringify({ text: "" }))).toBeNull();
    expect(draftTitle("not json")).toBeNull();
  });
});

describe("parsePins", () => {
  it("keeps the ids, in order", () => {
    expect(parsePins('["a", 3, "bc-b"]')).toEqual(["a", "bc-b"]);
    expect(parsePins(null)).toEqual([]);
    expect(parsePins("{")).toEqual([]);
  });
});

describe("projectOf", () => {
  it("names a Cursor worktree for the repository it came from", () => {
    expect(projectOf("/Users/me/.cursor/worktrees/regbase-research/jiu2")).toBe("regbase-research");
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
