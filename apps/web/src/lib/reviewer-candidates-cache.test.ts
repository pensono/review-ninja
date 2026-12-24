import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import type { ReviewerCandidate } from "@/lib/github/types";
import {
  clearReviewerCandidatesCache,
  getCachedReviewerCandidates,
  loadReviewerCandidates,
  resetReviewerCandidatesMemoryForTests,
  REVIEWER_CANDIDATES_STALE_MS,
} from "./reviewer-candidates-cache";

function createMemoryStorage(): Storage {
  const store = new Map<string, string>();
  return {
    get length() {
      return store.size;
    },
    clear() {
      store.clear();
    },
    getItem(key: string) {
      return store.get(key) ?? null;
    },
    key(index: number) {
      return Array.from(store.keys())[index] ?? null;
    },
    removeItem(key: string) {
      store.delete(key);
    },
    setItem(key: string, value: string) {
      store.set(key, value);
    },
  };
}

const alice: ReviewerCandidate = {
  login: "alice",
  name: "Alice",
  avatarUrl: null,
  group: "org",
  isTeam: false,
};

const bob: ReviewerCandidate = {
  login: "bob",
  name: "Bob",
  avatarUrl: null,
  group: "participant",
  isTeam: false,
};

describe("reviewer-candidates-cache", () => {
  beforeEach(() => {
    vi.stubGlobal("window", { localStorage: createMemoryStorage() });
    clearReviewerCandidatesCache();
  });

  afterEach(() => {
    clearReviewerCandidatesCache();
    vi.unstubAllGlobals();
  });

  it("shares fresh entries across PRs in the same repo and persists across page reloads", async () => {
    const fetcher = vi.fn(async () => [alice]);
    const t0 = 1_766_500_000_000;

    const first = await loadReviewerCandidates({ owner: "Acme", repo: "Web", number: 1 }, { fetcher, now: t0 });
    expect(first).toEqual([alice]);
    expect(fetcher).toHaveBeenCalledTimes(1);

    // Different PR number + different casing hits fresh cache without refetching.
    const second = await loadReviewerCandidates({ owner: "acme", repo: "web", number: 42 }, { fetcher, now: t0 + 1000 });
    expect(second).toEqual([alice]);
    expect(fetcher).toHaveBeenCalledTimes(1);

    // Cold reload restores from localStorage synchronously.
    resetReviewerCandidatesMemoryForTests();
    const restored = getCachedReviewerCandidates("acme", "web", t0 + 2000);
    expect(restored?.candidates).toEqual([alice]);
    expect(restored?.isStale).toBe(false);
  });

  it("marks old entries stale and refreshes them in place while deduplicating concurrent fetches", async () => {
    const t0 = 1_766_500_000_000;
    const initial = vi.fn(async () => [alice]);
    await loadReviewerCandidates({ owner: "acme", repo: "web", number: 1 }, { fetcher: initial, now: t0 });

    const staleTime = t0 + REVIEWER_CANDIDATES_STALE_MS + 1000;
    expect(getCachedReviewerCandidates("acme", "web", staleTime)?.isStale).toBe(true);

    let resolveFetch!: (list: ReviewerCandidate[]) => void;
    const refresh = vi.fn(
      () =>
        new Promise<ReviewerCandidate[]>((resolve) => {
          resolveFetch = resolve;
        }),
    );

    const p1 = loadReviewerCandidates({ owner: "acme", repo: "web", number: 1 }, { fetcher: refresh, now: staleTime });
    const p2 = loadReviewerCandidates({ owner: "acme", repo: "web", number: 2 }, { fetcher: refresh, now: staleTime });
    expect(refresh).toHaveBeenCalledTimes(1);

    resolveFetch([alice, bob]);
    expect(await Promise.all([p1, p2])).toEqual([
      [alice, bob],
      [alice, bob],
    ]);
    expect(getCachedReviewerCandidates("acme", "web", staleTime)?.candidates).toEqual([alice, bob]);
  });

  it("clears both memory and localStorage on sign-out", async () => {
    const t0 = 1_766_500_000_000;
    await loadReviewerCandidates({ owner: "acme", repo: "web", number: 1 }, { fetcher: async () => [alice], now: t0 });
    clearReviewerCandidatesCache();
    expect(getCachedReviewerCandidates("acme", "web", t0)).toBeNull();
  });
});
