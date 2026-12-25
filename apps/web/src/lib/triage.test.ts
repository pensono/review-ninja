import { describe, expect, it } from "vitest";

import { actorSearchLogin } from "./github/types";
import { parseRepos } from "./priority";
import {
  applyRawTriageQuery,
  createTriageList,
  filterTriagePulls,
  formatTriageTabLabel,
  horizontalTabOrigins,
  isTriageListConfigured,
  mergeTriageSearches,
  reorderHorizontalTabs,
  triageDisplayName,
  triageFromParams,
  triageMatchesTitle,
  triageParams,
  triageQueries,
  triageSeedRawQuery,
  triageTabLabel,
} from "./triage";

describe("triage", () => {
  it("treats an empty list as unconfigured and produces no queries", () => {
    const list = createTriageList({ name: "Empty" });
    expect(isTriageListConfigured(list)).toBe(false);
    expect(triageQueries(list)).toEqual([]);
  });

  it("builds a single multi-repo query with filters", () => {
    const list = createTriageList({
      name: "Core repos",
      repos: ["acme/web", "acme/api"],
      labels: ["bug", "high priority"],
      drafts: "readyOnly",
      authors: "excludeMe",
      sort: "created",
      query: "-author:dependabot[bot]",
    });
    expect(isTriageListConfigured(list)).toBe(true);
    expect(triageQueries(list)).toEqual([
      'is:pr is:open archived:false repo:acme/web repo:acme/api draft:false -author:@me label:"bug","high priority" -author:dependabot[bot] sort:created-desc',
    ]);
  });

  it("respects explicit sort in custom query", () => {
    const list = createTriageList({ repos: ["acme/web"], query: "sort:comments-desc" });
    expect(triageQueries(list)).toEqual([
      "is:pr is:open archived:false repo:acme/web sort:comments-desc",
    ]);
  });

  it("splits multiple people into separate queries", () => {
    const list = createTriageList({
      repos: ["acme/web"],
      people: ["alice", "bob"],
      drafts: "draftsOnly",
    });
    expect(triageQueries(list)).toEqual([
      "is:pr is:open archived:false repo:acme/web author:alice draft:true sort:updated-desc",
      "is:pr is:open archived:false repo:acme/web author:bob draft:true sort:updated-desc",
    ]);
  });

  it("excludes people and labels in a single query", () => {
    const list = createTriageList({
      repos: ["acme/web"],
      people: ["dependabot[bot]", "renovate[bot]"],
      peopleMode: "exclude",
      labels: ["wip", "do not merge"],
      labelsMode: "exclude",
      authors: "excludeMe",
    });
    expect(isTriageListConfigured(list)).toBe(true);
    expect(triageQueries(list)).toEqual([
      'is:pr is:open archived:false repo:acme/web -author:@me -author:dependabot[bot] -author:renovate[bot] -label:"wip" -label:"do not merge" sort:updated-desc',
    ]);
  });

  it("applies excluded labels across per-person queries", () => {
    const list = createTriageList({
      repos: ["acme/web"],
      people: ["alice", "bob"],
      peopleMode: "include",
      labels: ["wip"],
      labelsMode: "exclude",
    });
    expect(triageQueries(list)).toEqual([
      'is:pr is:open archived:false repo:acme/web author:alice -label:"wip" sort:updated-desc',
      'is:pr is:open archived:false repo:acme/web author:bob -label:"wip" sort:updated-desc',
    ]);
  });

  it("does not treat excluded people alone as configured", () => {
    const list = createTriageList({ people: ["dependabot[bot]"], peopleMode: "exclude" });
    expect(isTriageListConfigured(list)).toBe(false);
    expect(triageQueries(list)).toEqual([]);
    expect(triageDisplayName(list)).toBe("Untitled list");
  });

  it("does not treat excluded repositories alone as configured", () => {
    const list = createTriageList({ repos: ["acme/noisy"], reposMode: "exclude" });
    expect(isTriageListConfigured(list)).toBe(false);
    expect(triageQueries(list)).toEqual([]);
    expect(triageDisplayName(list)).toBe("Untitled list");
  });

  it("excludes repositories across all repos when scoped by authors or people", () => {
    const list = createTriageList({
      repos: ["acme/noisy", "acme/archive"],
      reposMode: "exclude",
      authors: "reviewRequested",
    });
    expect(isTriageListConfigured(list)).toBe(true);
    expect(triageDisplayName(list)).toBe("Review requested");
    expect(triageQueries(list)).toEqual([
      "is:pr is:open archived:false -repo:acme/noisy -repo:acme/archive review-requested:@me sort:updated-desc",
    ]);

    const perPerson = createTriageList({
      repos: ["acme/noisy"],
      reposMode: "exclude",
      people: ["alice", "bob"],
    });
    expect(triageDisplayName(perPerson)).toBe("alice, bob");
    expect(triageQueries(perPerson)).toEqual([
      "is:pr is:open archived:false -repo:acme/noisy author:alice sort:updated-desc",
      "is:pr is:open archived:false -repo:acme/noisy author:bob sort:updated-desc",
    ]);
  });

  it("supports organization entries (owner/*) in repos", () => {
    const included = createTriageList({ repos: ["acme/*", "other/web"] });
    expect(isTriageListConfigured(included)).toBe(true);
    expect(triageDisplayName(included)).toBe("acme, web");
    expect(triageQueries(included)).toEqual([
      "is:pr is:open archived:false org:acme repo:other/web sort:updated-desc",
    ]);

    const excluded = createTriageList({
      repos: ["legacy/*"],
      reposMode: "exclude",
      authors: "reviewRequested",
    });
    expect(isTriageListConfigured(excluded)).toBe(true);
    expect(triageDisplayName(excluded)).toBe("Review requested");
    expect(triageQueries(excluded)).toEqual([
      "is:pr is:open archived:false -org:legacy review-requested:@me sort:updated-desc",
    ]);

    expect(parseRepos("org:acme, foo/*, bar/baz")).toEqual(["acme/*", "foo/*", "bar/baz"]);
    expect(triageFromParams(triageParams(included)).repos).toEqual(["acme/*", "other/web"]);
  });

  it("derives readable fallback display names", () => {
    expect(triageDisplayName(createTriageList({ name: "My Board", repos: ["acme/web"] }))).toBe("My Board");
    expect(triageDisplayName(createTriageList({ repos: ["acme/web"] }))).toBe("web");
    expect(triageDisplayName(createTriageList({ repos: ["acme/web", "acme/api", "acme/docs"] }))).toBe("web, api, docs");
    expect(
      triageDisplayName(
        createTriageList({ repos: ["acme/a", "acme/b", "acme/c", "acme/d", "acme/e", "acme/f"] }),
      ),
    ).toBe("a, b, c, d, e + 1 more");
    expect(triageDisplayName(createTriageList({ authors: "reviewRequested" }))).toBe("Review requested");
  });

  it("merges searches without duplicates and sorts by updated or created", () => {
    const older = { id: "1", createdAt: "2026-01-01T00:00:00Z", updatedAt: "2026-01-05T00:00:00Z" };
    const newer = { id: "2", createdAt: "2026-01-03T00:00:00Z", updatedAt: "2026-01-02T00:00:00Z" };

    const byUpdated = mergeTriageSearches(
      [
        { total: 2, pulls: [older, newer] },
        { total: 1, pulls: [older] },
      ],
      "updated",
    );
    expect(byUpdated.pulls.map((p) => p.id)).toEqual(["1", "2"]);

    const byCreated = mergeTriageSearches([{ total: 2, pulls: [older, newer] }], "created");
    expect(byCreated.pulls.map((p) => p.id)).toEqual(["2", "1"]);
  });

  it("round-trips query params cleanly", () => {
    const list = createTriageList({
      repos: ["acme/web", "acme/api"],
      reposMode: "exclude",
      people: ["alice"],
      peopleMode: "exclude",
      labels: ["urgent"],
      labelsMode: "exclude",
      drafts: "readyOnly",
      authors: "reviewRequested",
      sort: "created",
      query: "base:main",
    });
    const parsed = triageFromParams(triageParams(list));
    expect({
      repos: parsed.repos,
      reposMode: parsed.reposMode,
      people: parsed.people,
      peopleMode: parsed.peopleMode,
      labels: parsed.labels,
      labelsMode: parsed.labelsMode,
      drafts: parsed.drafts,
      authors: parsed.authors,
      sort: parsed.sort,
      query: parsed.query,
    }).toEqual({
      repos: ["acme/web", "acme/api"],
      reposMode: "exclude",
      people: ["alice"],
      peopleMode: "exclude",
      labels: ["urgent"],
      labelsMode: "exclude",
      drafts: "readyOnly",
      authors: "reviewRequested",
      sort: "created",
      query: "base:main",
    });
  });

  it("runs raw GitHub queries verbatim and round-trips raw query params", () => {
    const list = createTriageList({
      repos: ["acme/web"],
      authors: "excludeMe",
      useRawQuery: true,
      rawQuery: "is:pr is:merged repo:acme/web sort:created-desc",
    });
    expect(isTriageListConfigured(list)).toBe(true);
    expect(triageQueries(list)).toEqual(["is:pr is:merged repo:acme/web sort:created-desc"]);
    expect(triageSeedRawQuery(list)).toBe(
      "is:pr is:open archived:false repo:acme/web -author:@me sort:updated-desc",
    );

    const parsed = triageFromParams(triageParams(list));
    expect(parsed.useRawQuery).toBe(true);
    expect(parsed.rawQuery).toBe("is:pr is:merged repo:acme/web sort:created-desc");

    const emptyRaw = createTriageList({ repos: ["acme/web"], useRawQuery: true, rawQuery: "  " });
    expect(isTriageListConfigured(emptyRaw)).toBe(false);
    expect(triageQueries(emptyRaw)).toEqual([]);
  });

  it("seeds raw query from all visual filters and parses back best-effort", () => {
    const visual = createTriageList({
      name: "Deps",
      repos: ["acme/web", "acme/*"],
      people: ["dependabot[bot]"],
      peopleMode: "exclude",
      labels: ["bug", "high priority"],
      labelsMode: "include",
      titleFilters: ["(deps)", "bump"],
      titleFiltersMode: "exclude",
      drafts: "readyOnly",
      authors: "excludeMe",
      sort: "created",
      query: "base:main",
    });

    const seeded = triageSeedRawQuery(visual);
    expect(seeded).toBe(
      'is:pr is:open archived:false repo:acme/web org:acme draft:false -author:@me -author:dependabot[bot] label:"bug","high priority" -"(deps)" in:title -"bump" in:title base:main sort:created-desc',
    );

    const parsed = applyRawTriageQuery(createTriageList({ name: "Deps" }), seeded);
    expect(parsed.useRawQuery).toBe(false);
    expect(parsed.repos).toEqual(["acme/web", "acme/*"]);
    expect(parsed.reposMode).toBe("include");
    expect(parsed.people).toEqual(["dependabot[bot]"]);
    expect(parsed.peopleMode).toBe("exclude");
    expect(parsed.labels).toEqual(["bug", "high priority"]);
    expect(parsed.labelsMode).toBe("include");
    expect(parsed.titleFilters).toEqual(["(deps)", "bump"]);
    expect(parsed.titleFiltersMode).toBe("exclude");
    expect(parsed.drafts).toBe("readyOnly");
    expect(parsed.authors).toBe("excludeMe");
    expect(parsed.sort).toBe("created");
    expect(parsed.query).toBe("base:main");

    const custom = applyRawTriageQuery(
      createTriageList(),
      'is:pr is:open -repo:acme/noisy -org:legacy author:alice author:bob -label:"do not merge" in:title scraper draft:true comments:>2',
    );
    expect(custom.repos).toEqual(["acme/noisy", "legacy/*"]);
    expect(custom.reposMode).toBe("exclude");
    expect(custom.people).toEqual(["alice", "bob"]);
    expect(custom.peopleMode).toBe("include");
    expect(custom.labels).toEqual(["do not merge"]);
    expect(custom.labelsMode).toBe("exclude");
    expect(custom.titleFilters).toEqual(["scraper"]);
    expect(custom.titleFiltersMode).toBe("include");
    expect(custom.drafts).toBe("draftsOnly");
    expect(custom.query).toBe("comments:>2");
  });

  it("formats bot actors with [bot] for GitHub search queries", () => {
    expect(actorSearchLogin({ login: "dependabot", isBot: true })).toBe("dependabot[bot]");
    expect(actorSearchLogin({ login: "dependabot[bot]", isBot: true })).toBe("dependabot[bot]");
    expect(actorSearchLogin({ login: "alice" })).toBe("alice");

    const list = createTriageList({ people: [actorSearchLogin({ login: "dependabot", isBot: true })] });
    expect(triageQueries(list)).toEqual([
      "is:pr is:open archived:false author:dependabot[bot] sort:updated-desc",
    ]);
  });

  it("formats tab labels by whole words up to 15 chars and force-capitalizes", () => {
    expect(formatTriageTabLabel("needs review")).toBe("Needs Review");
    expect(formatTriageTabLabel("needs your review")).toBe("Needs Your");
    expect(formatTriageTabLabel("my open PRs")).toBe("My Open PRs");
    expect(formatTriageTabLabel("frontend polish")).toBe("Frontend Polish");
    expect(formatTriageTabLabel("regbase-research")).toBe("Regbase-resear…");
    expect(formatTriageTabLabel("regbase-research, regbase-api")).toBe("Regbase-resear…");
    expect(formatTriageTabLabel("core, sdk, web-client, mobile")).toBe("Core, Sdk");
    expect(formatTriageTabLabel("   ")).toBe("Untitled");
    expect(triageTabLabel(createTriageList({ name: "team frontend prs" }))).toBe("Team Frontend");
  });

  it("filters pull requests by case-insensitive title substrings (include and exclude)", () => {
    const pulls = [
      { id: "1", title: "fix(deps): move svgo to css-select 7" },
      { id: "2", title: "chore(deps): override vulnerable axios" },
      { id: "3", title: "Wait out governor.wyo.gov connection-reset outages" },
    ];

    const includeDeps = createTriageList({
      repos: ["acme/web"],
      titleFilters: ["(DEPS)"],
      titleFiltersMode: "include",
    });
    expect(filterTriagePulls(pulls, includeDeps).map((p) => p.id)).toEqual(["1", "2"]);

    const includeAny = createTriageList({
      repos: ["acme/web"],
      titleFilters: ["svgo", "outage"],
      titleFiltersMode: "include",
    });
    expect(filterTriagePulls(pulls, includeAny).map((p) => p.id)).toEqual(["1", "3"]);

    const excludeDeps = createTriageList({
      repos: ["acme/web"],
      titleFilters: ["(deps)"],
      titleFiltersMode: "exclude",
    });
    expect(filterTriagePulls(pulls, excludeDeps).map((p) => p.id)).toEqual(["3"]);

    expect(triageMatchesTitle("anything", createTriageList({ titleFilters: ["   "] }))).toBe(true);

    const rawMode = createTriageList({
      repos: ["acme/web"],
      titleFilters: ["(deps)"],
      titleFiltersMode: "exclude",
      useRawQuery: true,
      rawQuery: "is:pr is:open repo:acme/web",
    });
    expect(filterTriagePulls(pulls, rawMode).map((p) => p.id)).toEqual(["1", "2", "3"]);
  });

  it("reorders variable-width horizontal tabs without oscillation", () => {
    const widths = { wide: 150, narrow: 50, mid: 90 };
    const origins = horizontalTabOrigins(["wide", "narrow", "mid"], widths, 3, 2);
    expect(origins).toEqual({ wide: 3, narrow: 155, mid: 207 });

    const afterFirstSwap = reorderHorizontalTabs(["wide", "narrow", "mid"], "wide", 31, widths, 3, 2);
    expect(afterFirstSwap).toEqual(["narrow", "wide", "mid"]);

    // Staying at the same X does not oscillate back.
    expect(reorderHorizontalTabs(afterFirstSwap, "wide", 31, widths, 3, 2)).toEqual(["narrow", "wide", "mid"]);

    // Fast drag skips across multiple tabs in one step.
    expect(reorderHorizontalTabs(["wide", "narrow", "mid"], "wide", 140, widths, 3, 2)).toEqual([
      "narrow",
      "mid",
      "wide",
    ]);

    // Dragging a narrow tab leftward across a wide tab swaps and remains stable.
    const movedLeft = reorderHorizontalTabs(["wide", "narrow", "mid"], "narrow", 70, widths, 3, 2);
    expect(movedLeft).toEqual(["narrow", "wide", "mid"]);
    expect(reorderHorizontalTabs(movedLeft, "narrow", 70, widths, 3, 2)).toEqual(["narrow", "wide", "mid"]);
  });
});
