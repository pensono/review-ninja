import { describe, expect, it } from "vitest";

import {
  DEFAULT_PRIORITY,
  hasPriorityRules,
  mergeSearches,
  parseLabels,
  parsePeople,
  parseRepos,
  priorityFromParams,
  priorityParams,
  priorityQueries,
  type PriorityRules,
} from "./priority";

const rules = (options: Partial<PriorityRules>): PriorityRules => ({ ...DEFAULT_PRIORITY, ...options });

describe("priorityQueries", () => {
  it("has no rules by default", () => {
    expect(hasPriorityRules(DEFAULT_PRIORITY)).toBe(false);
  });

  it("asks for reviews requested by name, not through a team", () => {
    expect(priorityQueries(rules({ requestedByName: true }))).toEqual([
      "is:pr is:open archived:false user-review-requested:@me sort:updated-desc",
    ]);
  });

  it("searches each person alone, and the repos and labels as one search each", () => {
    expect(priorityQueries(rules({ people: ["ann", "bob"], repos: ["a/x", "a/y"], labels: ["p0", "needs review"] }))).toEqual([
      "is:pr is:open archived:false author:ann sort:updated-desc",
      "is:pr is:open archived:false author:bob sort:updated-desc",
      "is:pr is:open archived:false review-requested:@me repo:a/x repo:a/y sort:updated-desc",
      'is:pr is:open archived:false review-requested:@me label:"p0","needs review" sort:updated-desc',
    ]);
  });

  it("runs a custom search as written, sorted unless it says otherwise", () => {
    expect(priorityQueries(rules({ query: " org:acme label:urgent " }))).toEqual([
      "is:pr is:open archived:false org:acme label:urgent sort:updated-desc",
    ]);
    expect(priorityQueries(rules({ query: "org:acme sort:created-asc" }))).toEqual([
      "is:pr is:open archived:false org:acme sort:created-asc",
    ]);
  });

  it("has nothing to search with every rule off", () => {
    expect(hasPriorityRules(rules({}))).toBe(false);
    expect(priorityQueries(rules({}))).toEqual([]);
    expect(hasPriorityRules(rules({ query: "  " }))).toBe(false);
  });
});

describe("mergeSearches", () => {
  const pull = (id: string, updatedAt: string) => ({ id, updatedAt });

  it("lists each pull request once, most recently updated first, up to the limit", () => {
    const merged = mergeSearches(
      [
        { total: 2, pulls: [pull("a", "2026-01-03"), pull("b", "2026-01-01")] },
        { total: 2, pulls: [pull("b", "2026-01-01"), pull("c", "2026-01-02")] },
      ],
      2,
    );
    expect(merged.pulls.map((p) => p.id)).toEqual(["a", "c"]);
    expect(merged.total).toBe(3);
  });

  it("counts at least as many as the largest search found", () => {
    expect(mergeSearches([{ total: 120, pulls: [pull("a", "2026-01-01")] }], 50).total).toBe(120);
  });
});

describe("parsing", () => {
  it("keeps valid logins, repositories, and labels, once each", () => {
    expect(parsePeople("@ann, bob  bob dependabot[bot] -bad- a/b")).toEqual(["ann", "bob", "dependabot[bot]"]);
    expect(parseRepos("acme/web, acme/web nope acme/api.v2")).toEqual(["acme/web", "acme/api.v2"]);
    expect(parseLabels('p0, needs review, "quoted", , p0')).toEqual(["p0", "needs review", "quoted"]);
  });

  it("round-trips the rules through URL parameters", () => {
    const original = rules({ requestedByName: true, people: ["ann"], repos: ["a/x"], labels: ["needs review"], query: "org:acme" });
    expect(priorityFromParams(new URLSearchParams(priorityParams(original).toString()))).toEqual(original);
  });
});
