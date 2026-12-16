import { useQuery } from "@tanstack/react-query";
import { useMemo, useSyncExternalStore } from "react";

import { api, keys } from "@/lib/api";
import type { PullSummary } from "@/lib/github/types";
import { sessionMatchesPull, sessionSavedId, type CursorSession } from "@/lib/sessions";

/** A Cursor session remembered alongside pull requests in Pinned or Recents. */
export interface SavedSession {
  kind: "session";
  /** `"session:<id>"`, distinct from GitHub pull request node ids. */
  id: string;
  session: CursorSession;
}

export type SavedItem = PullSummary | SavedSession;

export function isSavedSession(item: SavedItem): item is SavedSession {
  return "kind" in item && item.kind === "session";
}

export function savedSessionOf(session: CursorSession): SavedSession {
  return { kind: "session", id: sessionSavedId(session.id), session };
}

/**
 * Pull requests and Cursor sessions the viewer pinned or opened lately, kept in local storage as
 * last seen so they show at once; fresh state replaces them when it arrives.
 */
export interface SavedPulls {
  /** In the order they were pinned. */
  pinned: SavedItem[];
  /** Most recently opened first. */
  recent: SavedItem[];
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
    ...(pull.headRefName ? { headRefName: pull.headRefName } : {}),
    ...(pull.openThreadCount !== undefined ? { openThreadCount: pull.openThreadCount } : {}),
  };
}

function normalizeItem(item: SavedItem): SavedItem {
  return isSavedSession(item) ? item : summaryOf(item);
}

export function withVisit(saved: SavedPulls, item: SavedItem): SavedPulls {
  const next = normalizeItem(item);
  return {
    pinned: saved.pinned.map((entry) => (entry.id === next.id ? next : entry)),
    recent: [next, ...saved.recent.filter((entry) => entry.id !== next.id)].slice(0, RECENT_KEPT),
  };
}

export function withPinToggled(saved: SavedPulls, item: SavedItem): SavedPulls {
  const next = normalizeItem(item);
  const pinned = saved.pinned.some((entry) => entry.id === next.id)
    ? saved.pinned.filter((entry) => entry.id !== next.id)
    : [...saved.pinned, next];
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

/** Replaces remembered pull summaries with fresher ones, leaving sessions and any GitHub did not return. */
export function withFresh(saved: SavedPulls, fresh: readonly PullSummary[]): SavedPulls {
  const byId = new Map(fresh.map((p) => [p.id, p]));
  const update = (item: SavedItem): SavedItem => (isSavedSession(item) ? item : (byId.get(item.id) ?? item));
  return {
    pinned: saved.pinned.map(update),
    recent: saved.recent.map(update),
  };
}

/** Updates the remembered title of `ref` in both pinned and recent lists. */
export function withRenamed(
  saved: SavedPulls,
  ref: { owner: string; repo: string; number: number },
  title: string,
): SavedPulls {
  let changed = false;
  const update = (item: SavedItem): SavedItem => {
    if (
      isSavedSession(item) ||
      item.owner !== ref.owner ||
      item.repo !== ref.repo ||
      item.number !== ref.number ||
      item.title === title
    ) {
      return item;
    }
    changed = true;
    return { ...item, title };
  };
  const pinned = saved.pinned.map(update);
  const recent = saved.recent.map(update);
  return changed ? { pinned, recent } : saved;
}

/** Replaces remembered Cursor sessions with fresher ones, leaving pull requests and any Cursor did not return. */
export function withFreshSessions(saved: SavedPulls, fresh: readonly CursorSession[]): SavedPulls {
  const byId = new Map(fresh.map((s) => [sessionSavedId(s.id), savedSessionOf(s)]));
  let changed = false;
  const update = (item: SavedItem): SavedItem => {
    if (!isSavedSession(item)) return item;
    const newer = byId.get(item.id);
    if (!newer || JSON.stringify(newer.session) === JSON.stringify(item.session)) return item;
    changed = true;
    return newer;
  };
  const pinned = saved.pinned.map(update);
  const recent = saved.recent.map(update);
  return changed ? { pinned, recent } : saved;
}

/**
 * Promotes any pinned or recent Cursor session whose branch now has an open pull request in `pulls`,
 * keeping the session's position and dropping duplicates if that pull request is already listed.
 */
export function withSessionsCoalesced(saved: SavedPulls, pulls: readonly PullSummary[]): SavedPulls {
  const open = pulls.filter((p) => p.state === "OPEN" && p.headRefName);
  if (open.length === 0) return saved;
  let changed = false;
  const coalesce = (items: readonly SavedItem[]): SavedItem[] => {
    const seen = new Set<string>();
    const out: SavedItem[] = [];
    for (const item of items) {
      let resolved = item;
      if (isSavedSession(item)) {
        const match = open.find((p) => sessionMatchesPull(item.session, p));
        if (match) {
          resolved = summaryOf(match);
          changed = true;
        }
      }
      if (!seen.has(resolved.id)) {
        seen.add(resolved.id);
        out.push(resolved);
      } else {
        changed = true;
      }
    }
    return out;
  };
  const pinned = coalesce(saved.pinned);
  const recent = coalesce(saved.recent);
  return changed ? { pinned, recent } : saved;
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

/** Cursor sessions without those pinned above them. */
export function withoutPinnedSessions(saved: SavedPulls, sessions: readonly CursorSession[]): CursorSession[] {
  const pinned = new Set(saved.pinned.map((p) => p.id));
  return sessions.filter((session) => !pinned.has(sessionSavedId(session.id)));
}

/** Recents to show: pinned ones are already listed above them. */
export function shownRecents(saved: SavedPulls): SavedItem[] {
  const pinned = new Set(saved.pinned.map((p) => p.id));
  return saved.recent.filter((p) => !pinned.has(p.id)).slice(0, RECENT_SHOWN);
}

/** Only the pull requests from a list of saved items. */
export function savedPullsOnly(items: readonly SavedItem[]): PullSummary[] {
  return items.filter((item): item is PullSummary => !isSavedSession(item));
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
  if (next === current) return;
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
  save(withSessionsCoalesced(withVisit(load(), pull), [pull]));
}

export function visitSession(session: CursorSession) {
  save(withVisit(load(), savedSessionOf(session)));
}

export function togglePin(pull: PullSummary) {
  save(withPinToggled(load(), pull));
}

export function togglePinSession(session: CursorSession) {
  save(withPinToggled(load(), savedSessionOf(session)));
}

export function refreshSavedSessions(sessions: readonly CursorSession[]) {
  save(withFreshSessions(load(), sessions));
}

export function coalesceSavedSessions(pulls: readonly PullSummary[]) {
  save(withSessionsCoalesced(load(), pulls));
}

export function movePin(id: string, to: number) {
  save(withPinMoved(load(), id, to));
}

export function renameSavedPull(ref: { owner: string; repo: string; number: number }, title: string) {
  save(withRenamed(load(), ref, title));
}

/** Removes pinned and recent items, for when the user signs out. */
export function forgetSavedPulls() {
  save(EMPTY);
}

export function useSavedPulls(): SavedPulls {
  const saved = useSyncExternalStore(subscribe, load, () => EMPTY);
  const ids = useMemo(
    () => [...new Set(savedPullsOnly([...saved.pinned, ...saved.recent]).map((p) => p.id))].sort(),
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

export function useSessionPinned(sessionId: string): boolean {
  return usePinned(sessionSavedId(sessionId));
}
