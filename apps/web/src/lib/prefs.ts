import { useSyncExternalStore } from "react";

import type { ViewMode } from "@/lib/diff/layout";
import { DEFAULT_PRIORITY, type PriorityRules } from "@/lib/priority";

export interface Prefs {
  viewMode: ViewMode;
  /** Show only changes with context, folding the rest of each file. */
  collapseUnchanged: boolean;
  wrapLines: boolean;
  /** Whether a new comment starts a review rather than being posted at once, while no review is under way. */
  commentsStartReview: boolean;
  sidebarOpen: boolean;
  sidebarWidth: number;
  treeWidth: number;
  /** Lines shown above and below each match in repository search results. */
  searchContext: number;
  searchPanelHeight: number;
  /** The share of split view's width taken by the old file, on the left. */
  splitRatio: number;
  priority: PriorityRules;
  /** The one sidebar section showing, or null for all of them. */
  sidebarSection: string | null;
}

const DEFAULTS: Prefs = {
  viewMode: "unified",
  collapseUnchanged: false,
  wrapLines: false,
  commentsStartReview: false,
  sidebarOpen: true,
  sidebarWidth: 280,
  treeWidth: 270,
  searchContext: 1,
  searchPanelHeight: 280,
  splitRatio: 0.5,
  priority: DEFAULT_PRIORITY,
  sidebarSection: null,
};

const STORAGE_KEY = "review-ninja:prefs";

let current: Prefs = DEFAULTS;
let loaded = false;
const listeners = new Set<() => void>();

function load(): Prefs {
  if (!loaded && typeof window !== "undefined") {
    loaded = true;
    try {
      const stored = JSON.parse(localStorage.getItem(STORAGE_KEY) ?? "{}") as Partial<Prefs>;
      current = { ...DEFAULTS, ...stored };
    } catch {
      // Unreadable storage: fall back to defaults.
    }
  }
  return current;
}

export function setPrefs(patch: Partial<Prefs>) {
  current = { ...load(), ...patch };
  try {
    localStorage.setItem(STORAGE_KEY, JSON.stringify(current));
  } catch {
    // Storage may be full or disabled; the preference still applies for this session.
  }
  listeners.forEach((listener) => listener());
}

export function getPrefs(): Prefs {
  return load();
}

function subscribe(listener: () => void) {
  listeners.add(listener);
  return () => listeners.delete(listener);
}

export function usePrefs(): Prefs {
  return useSyncExternalStore(subscribe, load, () => DEFAULTS);
}
