import type { PullRef } from "@/lib/github/types";

/** Where the viewer was in a pull request, to return there when it opens again. */
export interface PullPlace {
  tab: "overview" | "changes" | "preview";
  /** The file the changes were showing, or last showed. */
  file: string | null;
  /** The commits on show, as their URL parameter; null for the whole pull request. */
  commits: string | null;
}

interface Stored extends PullPlace {
  at: number;
}

const STORAGE_KEY = "review-ninja:pull-places";
const KEPT = 100;

function placeKey(ref: PullRef): string {
  return `${ref.owner}/${ref.repo}#${ref.number}`;
}

function load(): Record<string, Stored> {
  try {
    return JSON.parse(localStorage.getItem(STORAGE_KEY) ?? "{}") as Record<string, Stored>;
  } catch {
    return {};
  }
}

export function pullPlace(ref: PullRef): PullPlace | null {
  const stored = load()[placeKey(ref)];
  return stored ? { tab: stored.tab, file: stored.file ?? null, commits: stored.commits ?? null } : null;
}

export function rememberPlace(ref: PullRef, place: PullPlace) {
  const all = load();
  const key = placeKey(ref);
  const old = all[key];
  if (old && old.tab === place.tab && old.file === place.file && old.commits === place.commits) return;
  all[key] = { ...place, at: Date.now() };
  const kept = Object.entries(all)
    .sort(([, a], [, b]) => b.at - a.at)
    .slice(0, KEPT);
  try {
    localStorage.setItem(STORAGE_KEY, JSON.stringify(Object.fromEntries(kept)));
  } catch {
    // Storage full or disabled: the place is just not remembered.
  }
}

/** For when the user signs out. */
export function forgetPlaces() {
  try {
    localStorage.removeItem(STORAGE_KEY);
  } catch {
    // Nothing to clean up if storage is unavailable.
  }
}
