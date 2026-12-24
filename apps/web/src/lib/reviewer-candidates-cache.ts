import { api } from "@/lib/api";
import type { PullRef, ReviewerCandidate } from "@/lib/github/types";

const STORAGE_KEY = "review-ninja:reviewer-candidates:v1";
export const REVIEWER_CANDIDATES_STALE_MS = 5 * 60 * 1000;
const MAX_AGE_MS = 7 * 24 * 60 * 60 * 1000;
const MAX_REPOS = 25;

interface CacheEntry {
  candidates: ReviewerCandidate[];
  updatedAt: number;
}

const memoryCache = new Map<string, CacheEntry>();
const inFlight = new Map<string, Promise<ReviewerCandidate[]>>();
let hydratedFromStorage = false;

export function reviewerRepoKey(owner: string, repo: string): string {
  return `${owner.toLowerCase()}/${repo.toLowerCase()}`;
}

function hydrateStorageOnce(now = Date.now()): void {
  if (hydratedFromStorage) return;
  hydratedFromStorage = true;
  if (typeof window === "undefined") return;
  try {
    const raw = window.localStorage.getItem(STORAGE_KEY);
    if (!raw) return;
    const parsed = JSON.parse(raw) as Record<string, CacheEntry>;
    if (!parsed || typeof parsed !== "object") return;
    for (const [key, entry] of Object.entries(parsed)) {
      if (
        entry &&
        Array.isArray(entry.candidates) &&
        typeof entry.updatedAt === "number" &&
        now - entry.updatedAt < MAX_AGE_MS
      ) {
        memoryCache.set(key, entry);
      }
    }
  } catch {
    // Corrupted or unavailable storage just falls back to live fetches.
  }
}

function persistStorage(now = Date.now()): void {
  if (typeof window === "undefined") return;
  try {
    const kept = [...memoryCache.entries()]
      .filter(([, entry]) => now - entry.updatedAt < MAX_AGE_MS)
      .sort((a, b) => b[1].updatedAt - a[1].updatedAt)
      .slice(0, MAX_REPOS);
    window.localStorage.setItem(STORAGE_KEY, JSON.stringify(Object.fromEntries(kept)));
  } catch {
    // Quota or private-mode errors are non-fatal; memory cache still works.
  }
}

/** Synchronously returns cached reviewer candidates for `owner/repo` from memory or localStorage. */
export function getCachedReviewerCandidates(
  owner: string,
  repo: string,
  now = Date.now(),
): { candidates: ReviewerCandidate[]; updatedAt: number; isStale: boolean } | null {
  hydrateStorageOnce(now);
  const key = reviewerRepoKey(owner, repo);
  const entry = memoryCache.get(key);
  if (!entry) return null;
  if (now - entry.updatedAt >= MAX_AGE_MS) {
    memoryCache.delete(key);
    return null;
  }
  return {
    candidates: entry.candidates,
    updatedAt: entry.updatedAt,
    isStale: now - entry.updatedAt >= REVIEWER_CANDIDATES_STALE_MS,
  };
}

/** Returns whether a reviewer-candidates fetch for `owner/repo` is currently in flight. */
export function isLoadingReviewerCandidates(owner: string, repo: string): boolean {
  return inFlight.has(reviewerRepoKey(owner, repo));
}

/**
 * Loads reviewer candidates for `ref`'s repository (`owner/repo`).
 * Returns immediately from cache when fresh; otherwise deduplicates concurrent network fetches
 * and updates both memory and localStorage.
 */
export function loadReviewerCandidates(
  ref: PullRef,
  options?: { force?: boolean; fetcher?: (ref: PullRef) => Promise<ReviewerCandidate[]>; now?: number },
): Promise<ReviewerCandidate[]> {
  const now = options?.now ?? Date.now();
  const cached = getCachedReviewerCandidates(ref.owner, ref.repo, now);
  if (!options?.force && cached && !cached.isStale) {
    return Promise.resolve(cached.candidates);
  }
  const key = reviewerRepoKey(ref.owner, ref.repo);
  const existing = inFlight.get(key);
  if (existing) return existing;

  const fetchCandidates = options?.fetcher ?? api.reviewerCandidates;
  const promise = fetchCandidates(ref)
    .then((fetched) => {
      const savedAt = options?.now ?? Date.now();
      memoryCache.set(key, { candidates: fetched, updatedAt: savedAt });
      persistStorage(savedAt);
      return fetched;
    })
    .catch(() => cached?.candidates ?? [])
    .finally(() => {
      inFlight.delete(key);
    });
  inFlight.set(key, promise);
  return promise;
}

/** Fire-and-forget pre-warm when a PR opens; skips the network if the repo cache is already fresh. */
export function prewarmReviewerCandidates(ref: PullRef): void {
  const cached = getCachedReviewerCandidates(ref.owner, ref.repo);
  if (cached && !cached.isStale) return;
  void loadReviewerCandidates(ref);
}

/** Drops all cached reviewer candidates from memory and localStorage (on sign-out or account switch). */
export function clearReviewerCandidatesCache(): void {
  memoryCache.clear();
  inFlight.clear();
  hydratedFromStorage = false;
  if (typeof window === "undefined") return;
  try {
    window.localStorage.removeItem(STORAGE_KEY);
  } catch {}
}

/** Test-only helper to simulate a cold page reload without clearing localStorage. */
export function resetReviewerCandidatesMemoryForTests(): void {
  memoryCache.clear();
  inFlight.clear();
  hydratedFromStorage = false;
}
