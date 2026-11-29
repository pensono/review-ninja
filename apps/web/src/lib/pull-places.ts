import type { PullRef } from "@/lib/github/types";
import { clearPreviewPool } from "@/lib/preview-cache";

/** Where the viewer was in a pull request, to return there when it opens again. */
export interface PullPlace {
  tab: "overview" | "changes" | "comments" | "preview";
  /** The file the changes were showing, or last showed. */
  file: string | null;
  /** The commits on show, as their URL parameter; null for the whole pull request. */
  commits: string | null;
}

/** The Preview tab's own tabs: the address each was sent to, and which is in front. */
export interface PreviewTabs {
  urls: string[];
  active: number;
}

interface Stored extends PullPlace {
  at: number;
  preview?: PreviewTabs;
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
  all[key] = { ...place, preview: old?.preview, at: Date.now() };
  save(all);
}

export function previewTabs(ref: PullRef): PreviewTabs | null {
  const preview = load()[placeKey(ref)]?.preview;
  return preview?.urls.length ? preview : null;
}

export function rememberPreviewTabs(ref: PullRef, preview: PreviewTabs) {
  const all = load();
  const key = placeKey(ref);
  const old = all[key] ?? { tab: "preview", file: null, commits: null, at: 0 };
  if (JSON.stringify(old.preview) === JSON.stringify(preview)) return;
  all[key] = { ...old, preview, at: Date.now() };
  save(all);
}

function save(all: Record<string, Stored>) {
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
  clearPreviewPool();
  try {
    localStorage.removeItem(STORAGE_KEY);
  } catch {
    // Nothing to clean up if storage is unavailable.
  }
}
