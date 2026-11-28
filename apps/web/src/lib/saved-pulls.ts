import { useQuery } from "@tanstack/react-query";
import { useMemo, useSyncExternalStore } from "react";

import { api, keys } from "@/lib/api";
import type { PullSummary } from "@/lib/github/types";

/**
 * Pull requests the viewer pinned or opened lately, kept in local storage as the
 * summaries last seen so they show at once; GitHub's current state replaces them
 * when it arrives.
 */
export interface SavedPulls {
  /** In the order they were pinned. */
  pinned: PullSummary[];
  /** Most recently opened first. */
  recent: PullSummary[];
}

/** Recents shown; more are kept so unpinning one can bring it back. */
export const RECENT_SHOWN = 5;
const RECENT_KEPT = 15;
const STORAGE_KEY = "review-ninja:saved-pulls";
const REFRESH_MS = 2 * 60_000;
const EMPTY: SavedPulls = { pinned: [], recent: [] };

/** The summary fields of a pull request, dropping anything a detail adds. */
export function summaryOf(pull: PullSummary): PullSummary {
  return {
    id: pull.id,
    owner: pull.owner,
    repo: pull.repo,
    number: pull.number,
    title: pull.title,
    url: pull.url,
    state: pull.state,
    isDraft: pull.isDraft,
    author: pull.author,
    createdAt: pull.createdAt,
    updatedAt: pull.updatedAt,
    reviewDecision: pull.reviewDecision,
    checkState: pull.checkState,
    viewerCanUpdate: pull.viewerCanUpdate,
  };
}

export function withVisit(saved: SavedPulls, pull: PullSummary): SavedPulls {
  const summary = summaryOf(pull);
  return {
    pinned: saved.pinned.map((p) => (p.id === summary.id ? summary : p)),
    recent: [summary, ...saved.recent.filter((p) => p.id !== summary.id)].slice(0, RECENT_KEPT),
  };
}

export function withPinToggled(saved: SavedPulls, pull: PullSummary): SavedPulls {
  const pinned = saved.pinned.some((p) => p.id === pull.id)
    ? saved.pinned.filter((p) => p.id !== pull.id)
    : [...saved.pinned, summaryOf(pull)];
  return { ...saved, pinned };
}

/** Moves a pin to before the one now at `to`, or to the end when `to` is past the last. */
export function withPinMoved(saved: SavedPulls, id: string, to: number): SavedPulls {
  const from = saved.pinned.findIndex((p) => p.id === id);
  if (from < 0) return saved;
  const pinned = saved.pinned.filter((p) => p.id !== id);
  pinned.splice(to > from ? to - 1 : to, 0, saved.pinned[from]);
  return { ...saved, pinned };
}

/** Replaces remembered summaries with fresher ones, leaving any GitHub did not return. */
export function withFresh(saved: SavedPulls, fresh: readonly PullSummary[]): SavedPulls {
  const byId = new Map(fresh.map((p) => [p.id, p]));
  return {
    pinned: saved.pinned.map((p) => byId.get(p.id) ?? p),
    recent: saved.recent.map((p) => byId.get(p.id) ?? p),
  };
}

/** An inbox section's pull requests without the pinned ones, which are already listed above it. */
export function withoutPinned(
  saved: SavedPulls,
  section: { pulls: PullSummary[]; total: number },
): { pulls: PullSummary[]; total: number } {
  const pinned = new Set(saved.pinned.map((p) => p.id));
  const pulls = section.pulls.filter((p) => !pinned.has(p.id));
  return { pulls, total: Math.max(0, section.total - (section.pulls.length - pulls.length)) };
}

/** Recents to show: pinned ones are already listed above them. */
export function shownRecents(saved: SavedPulls): PullSummary[] {
  const pinned = new Set(saved.pinned.map((p) => p.id));
  return saved.recent.filter((p) => !pinned.has(p.id)).slice(0, RECENT_SHOWN);
}

let current: SavedPulls = EMPTY;
let loaded = false;
const listeners = new Set<() => void>();

function load(): SavedPulls {
  if (!loaded && typeof window !== "undefined") {
    loaded = true;
    try {
      const stored = JSON.parse(localStorage.getItem(STORAGE_KEY) ?? "{}") as Partial<SavedPulls>;
      current = { pinned: stored.pinned ?? [], recent: stored.recent ?? [] };
    } catch {
      // Unreadable storage: start empty.
    }
  }
  return current;
}

function save(next: SavedPulls) {
  current = next;
  try {
    localStorage.setItem(STORAGE_KEY, JSON.stringify(next));
  } catch {
    // Storage full or disabled: the lists still apply for this session.
  }
  listeners.forEach((listener) => listener());
}

function subscribe(listener: () => void) {
  listeners.add(listener);
  return () => listeners.delete(listener);
}

export function visitPull(pull: PullSummary) {
  save(withVisit(load(), pull));
}

export function togglePin(pull: PullSummary) {
  save(withPinToggled(load(), pull));
}

export function movePin(id: string, to: number) {
  save(withPinMoved(load(), id, to));
}

/** Removes pinned and recent pull requests, for when the user signs out. */
export function forgetSavedPulls() {
  save(EMPTY);
}

export function useSavedPulls(): SavedPulls {
  const saved = useSyncExternalStore(subscribe, load, () => EMPTY);
  const ids = useMemo(
    () => [...new Set([...saved.pinned, ...saved.recent].map((p) => p.id))].sort(),
    [saved],
  );
  useQuery({
    queryKey: keys.savedPulls(ids),
    queryFn: async () => {
      const fresh = await api.summaries(ids);
      save(withFresh(load(), fresh));
      return fresh;
    },
    enabled: ids.length > 0,
    staleTime: 60_000,
    refetchInterval: REFRESH_MS,
  });
  return saved;
}

export function usePinned(id: string): boolean {
  return useSyncExternalStore(
    subscribe,
    () => load().pinned.some((p) => p.id === id),
    () => false,
  );
}
