import { useSyncExternalStore } from "react";

import type { CommentDisplayStyle, ViewMode } from "@/lib/diff/layout";
import { clampStickyMaxLines, DEFAULT_STICKY_MAX_LINES, type StickyModel } from "@/lib/diff/sticky-scopes";
import { DEFAULT_PRIORITY, type PriorityRules } from "@/lib/priority";
import {
  DEFAULT_BOT_REVIEW_RULE,
  DEFAULT_HUMAN_REVIEW_RULE,
  isReviewReadyRule,
  type ReviewReadyRule,
} from "@/lib/review";
import { DEFAULT_SECTIONS, type CustomSection } from "@/lib/sections";
import { DEFAULT_DARK_THEME, DEFAULT_LIGHT_THEME, type SyntaxTheme } from "@/lib/syntax-theme";
import { createTriageList, type TriageList, type TriageRowStyle } from "@/lib/triage";

export interface Prefs {
  viewMode: ViewMode;
  /** Show only changes with context, folding the rest of each file. */
  collapseUnchanged: boolean;
  wrapLines: boolean;
  /** A file opens at its first change past any that only change imports. */
  skipImports: boolean;
  /** Keep enclosing scopes pinned at the top while scrolling (VS Code Sticky Scroll). */
  stickySignatures: boolean;
  /** Which scope model determines sticky lines: outline -> folding -> indentation fallback. */
  stickyModel: StickyModel;
  /** Maximum number of sticky lines shown at once (1..20, VS Code default 5). */
  stickyMaxLines: number;
  /** Whether sticky lines scroll horizontally with the diff content. */
  stickyScrollWithEditor: boolean;
  /** Whether diff comments appear in floating windows over the diff or inline between lines. */
  commentDisplayStyle: CommentDisplayStyle;
  /** Whether a new comment starts a review rather than being posted at once, while no review is under way. */
  commentsStartReview: boolean;
  /** What makes human approvals count as ready (green) on the Reviews status dot. */
  humanReviewReadyRule: ReviewReadyRule;
  /** What makes bot approvals count as ready (green) on the Reviews status dot. */
  botReviewReadyRule: ReviewReadyRule;
  sidebarOpen: boolean;
  sidebarWidth: number;
  treeWidth: number;
  /** Lines shown above and below each match in repository search results. */
  searchContext: number;
  searchPanelHeight: number;
  /** The share of split view's width taken by the old file, on the left. */
  splitRatio: number;
  /** Sidebar sections listing pull requests that match the viewer's rules. */
  customSections: CustomSection[];
  /** Sidebar section ids in the order the viewer arranged them; see `orderSections`. */
  sectionOrder: string[];
  /** Sidebar sections the viewer chose not to see; inbox sections among them are not fetched. */
  hiddenSections: string[];
  /** The one sidebar section showing, or null for all of them. */
  sidebarSection: string | null;
  /** The ids of the syntax themes for light and dark mode, among the presets and imported themes. */
  syntaxLight: string;
  syntaxDark: string;
  importedThemes: SyntaxTheme[];
  /** Configurable lists displayed on the Triage dashboard. */
  triageLists: TriageList[];
  /** Currently selected Triage list tab, or null to default to the first list. */
  activeTriageListId: string | null;
  /** Whether already-pinned PRs are hidden from Triage lists. */
  triageHidePinned: boolean;
  /** Row density for Triage pull request lists. */
  triageRowStyle: TriageRowStyle;
}

const DEFAULTS: Prefs = {
  viewMode: "unified",
  collapseUnchanged: false,
  wrapLines: false,
  skipImports: true,
  stickySignatures: true,
  stickyModel: "outline",
  stickyMaxLines: DEFAULT_STICKY_MAX_LINES,
  stickyScrollWithEditor: true,
  commentDisplayStyle: "floating",
  commentsStartReview: false,
  humanReviewReadyRule: DEFAULT_HUMAN_REVIEW_RULE,
  botReviewReadyRule: DEFAULT_BOT_REVIEW_RULE,
  sidebarOpen: true,
  sidebarWidth: 280,
  treeWidth: 270,
  searchContext: 1,
  searchPanelHeight: 280,
  splitRatio: 0.5,
  customSections: [...DEFAULT_SECTIONS],
  sectionOrder: [],
  hiddenSections: [],
  sidebarSection: null,
  syntaxLight: DEFAULT_LIGHT_THEME,
  syntaxDark: DEFAULT_DARK_THEME,
  importedThemes: [],
  triageLists: [],
  activeTriageListId: null,
  triageHidePinned: false,
  triageRowStyle: "comfortable",
};

const STORAGE_KEY = "review-ninja:prefs";

let current: Prefs = DEFAULTS;
let loaded = false;
const listeners = new Set<() => void>();

function load(): Prefs {
  if (!loaded && typeof window !== "undefined") {
    loaded = true;
    try {
      const { priority, ...stored } = JSON.parse(localStorage.getItem(STORAGE_KEY) ?? "{}") as Partial<Prefs> & {
        priority?: PriorityRules;
      };
      current = { ...DEFAULTS, ...stored };
      if (
        current.stickyModel !== "outline" &&
        current.stickyModel !== "folding" &&
        current.stickyModel !== "indentation"
      ) {
        current.stickyModel = DEFAULTS.stickyModel;
      }
      current.stickyMaxLines = clampStickyMaxLines(current.stickyMaxLines);
      if (current.commentDisplayStyle !== "floating" && current.commentDisplayStyle !== "inline") {
        current.commentDisplayStyle = DEFAULTS.commentDisplayStyle;
      }
      if (!isReviewReadyRule(current.humanReviewReadyRule)) {
        current.humanReviewReadyRule = DEFAULTS.humanReviewReadyRule;
      }
      if (!isReviewReadyRule(current.botReviewReadyRule)) {
        current.botReviewReadyRule = DEFAULTS.botReviewReadyRule;
      }
      // Before custom sections there was only High Priority, with its rules here.
      if (!stored.customSections && priority) {
        current.customSections = [{ ...DEFAULT_SECTIONS[0], rules: { ...DEFAULT_PRIORITY, ...priority } }];
      }
      if (Array.isArray(current.triageLists)) {
        current.triageLists = current.triageLists.map((list) => createTriageList(list));
      } else {
        current.triageLists = [];
      }
      if (current.triageRowStyle !== "comfortable" && current.triageRowStyle !== "compact") {
        current.triageRowStyle = DEFAULTS.triageRowStyle;
      }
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
