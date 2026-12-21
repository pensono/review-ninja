import { QueryClient } from "@tanstack/react-query";
import { describe, expect, it } from "vitest";

import { keys } from "@/lib/api";
import type { InboxSection, PullSummary } from "@/lib/github/types";

import { partialPullDetail, readCachedQuery, seedPullDetail } from "./index";
import { clear, overLimit, readSync, write, type Entry } from "./store";

const DAY = 24 * 60 * 60_000;

function entry(key: string, size: number, usedAt: number, extra: Partial<Entry> = {}): Entry {
  return { key, format: 1, size, updatedAt: usedAt, usedAt, ...extra };
}

describe("overLimit", () => {
  const now = 100 * DAY;

  it("keeps everything that fits", () => {
    expect(overLimit([entry("a", 10, now), entry("b", 10, now - 1)], now, 20)).toEqual([]);
  });

  it("drops the least recently used entries first", () => {
    const entries = [entry("old", 10, now - 3), entry("new", 10, now - 1), entry("mid", 10, now - 2)];
    expect(overLimit(entries, now, 20)).toEqual(["old"]);
  });

  it("drops expired entries and ones in an older format whatever their size", () => {
    const entries = [entry("expired", 1, now - 31 * DAY), entry("format", 1, now, { format: 0 }), entry("ok", 1, now)];
    expect(overLimit(entries, now, 100)).toEqual(["expired", "format"]);
  });
});

describe("sync hydration", () => {
  const summary: PullSummary = {
    id: "PR_42",
    owner: "acme",
    repo: "app",
    number: 42,
    title: "Ship sync hydration",
    url: "https://github.com/acme/app/pull/42",
    state: "OPEN",
    isDraft: false,
    author: { login: "octocat", avatarUrl: "" },
    createdAt: "2026-12-21T00:00:00Z",
    updatedAt: "2026-12-21T01:00:00Z",
    reviewDecision: "APPROVED",
    checkState: "SUCCESS",
    viewerCanUpdate: true,
    headRefName: "feat/sync",
    openThreadCount: 2,
  };

  it("mirrors written entries in memory synchronously and clears them", async () => {
    await clear();
    const key = keys.pull({ owner: "acme", repo: "app", number: 42 });
    const full = { ...partialPullDetail(summary, "octocat"), isPartial: false, bodyHTML: "<p>Loaded</p>" };
    const updatedAt = Date.now();
    await write(JSON.stringify(key), full, updatedAt);
    expect(readSync(JSON.stringify(key))?.data).toEqual(full);
    expect(readCachedQuery(key)).toEqual({ data: full, updatedAt });
    await clear();
    expect(readCachedQuery(key)).toBeUndefined();
  });

  it("seeds a partial PullDetail from synced inbox summaries with viewer authorship", () => {
    const client = new QueryClient();
    client.setQueryData(keys.session, { signedIn: true, viewer: { login: "octocat", name: null, avatarUrl: "" } });
    client.setQueryData<InboxSection>([...keys.inbox, "review-requested"], {
      id: "review-requested",
      total: 1,
      pulls: [summary],
    });

    const seeded = seedPullDetail(client, { owner: "ACME", repo: "APP", number: 42 });
    expect(seeded?.isPartial).toBe(true);
    expect(seeded?.title).toBe("Ship sync hydration");
    expect(seeded?.headLabel).toBe("feat/sync");
    expect(seeded?.viewerDidAuthor).toBe(true);
    expect(seedPullDetail(client, { owner: "acme", repo: "app", number: 999 })).toBeUndefined();
  });
});
