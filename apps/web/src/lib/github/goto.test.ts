import { describe, expect, it } from "vitest";

import { gotoQueries, gotoRepos, matchKnownPulls, repoAtPath, sortGotoResults } from "./goto";
import type { PullSummary } from "./types";

const pull = (id: string, repo: string, updatedAt: string, number = 1) => {
  const [owner, name] = repo.split("/");
  return { id, owner, repo: name, number, updatedAt } as PullSummary;
};

describe("gotoRepos", () => {
  it("lists each repository once, the open pull request's first", () => {
    const pulls = [pull("a", "acme/web", ""), pull("b", "Acme/API", ""), pull("c", "acme/api", "")];
    expect(gotoRepos("acme/api", pulls)).toEqual(["acme/api", "acme/web"]);
    expect(gotoRepos(null, pulls)).toEqual(["acme/web", "Acme/API"]);
  });
});

describe("gotoQueries", () => {
  it("searches the repositories for a number or words, newest first", () => {
    expect(gotoQueries(" #1417 ", ["acme/web", "acme/api"])).toEqual([
      "is:pr 1417 sort:updated-desc repo:acme/web repo:acme/api",
    ]);
    expect(gotoQueries("fix login", ["acme/web"])).toEqual(["is:pr fix login sort:updated-desc repo:acme/web"]);
  });

  it("searches nothing without text or repositories", () => {
    expect(gotoQueries("  ", ["acme/web"])).toEqual([]);
    expect(gotoQueries("1417", [])).toEqual([]);
  });

  it("splits many repositories across queries GitHub accepts", () => {
    const repos = Array.from({ length: 20 }, (_, i) => `some-organization/repository-${i}`);
    const queries = gotoQueries("1417", repos);
    expect(queries.length).toBeGreaterThan(1);
    expect(queries.every((query) => query.length <= 256)).toBe(true);
    expect(queries.join(" ").match(/repo:/g)).toHaveLength(20);
  });
});

describe("sortGotoResults", () => {
  it("puts the open pull request's repository first, then the most recently updated", () => {
    const pulls = [
      pull("old-here", "acme/api", "2026-01-01T00:00:00Z"),
      pull("new-there", "acme/web", "2026-03-01T00:00:00Z"),
      pull("new-here", "acme/api", "2026-02-01T00:00:00Z"),
      pull("new-here", "acme/api", "2026-02-01T00:00:00Z"),
    ];
    expect(sortGotoResults(pulls, "Acme/API").map((p) => p.id)).toEqual(["new-here", "old-here", "new-there"]);
    expect(sortGotoResults(pulls, null).map((p) => p.id)).toEqual(["new-there", "new-here", "old-here"]);
  });

  it("puts pull requests with the number searched for ahead of those that mention it", () => {
    const pulls = [
      pull("mentions-here", "acme/api", "2026-03-01T00:00:00Z", 20),
      pull("numbered-there", "acme/web", "2026-01-01T00:00:00Z", 12),
      pull("numbered-here", "acme/api", "2026-01-01T00:00:00Z", 12),
    ];
    expect(sortGotoResults(pulls, "acme/api", "#12").map((p) => p.id)).toEqual([
      "numbered-here",
      "numbered-there",
      "mentions-here",
    ]);
    expect(sortGotoResults(pulls, "acme/api", "fix").map((p) => p.id)[0]).toBe("mentions-here");
  });
});

describe("matchKnownPulls", () => {
  const titled = (id: string, number: number, title: string, updatedAt = "2026-01-01T00:00:00Z") => ({
    ...pull(id, "acme/api", updatedAt, number),
    title,
  });
  const pulls = [
    titled("near", 132, "Fix the login page", "2026-03-01T00:00:00Z"),
    titled("exact", 1322, "Run tests in CI"),
    titled("other", 1332, "Fix the 1322 regression"),
  ];

  it("matches a number against the start of pull request numbers, the exact one first", () => {
    expect(matchKnownPulls("1322", pulls, null).map((p) => p.id)).toEqual(["exact"]);
    expect(matchKnownPulls("#132", pulls, null).map((p) => p.id)).toEqual(["near", "exact"]);
  });

  it("matches words anywhere in the repository, number and title", () => {
    expect(matchKnownPulls("fix LOGIN", pulls, null).map((p) => p.id)).toEqual(["near"]);
    expect(matchKnownPulls("acme fix", pulls, null).map((p) => p.id)).toEqual(["near", "other"]);
    expect(matchKnownPulls(" ", pulls, null)).toEqual([]);
  });
});

describe("repoAtPath", () => {
  it("reads the repository from a pull request page", () => {
    expect(repoAtPath("/acme/api/pull/12/changes")).toBe("acme/api");
    expect(repoAtPath("/")).toBeNull();
  });
});
