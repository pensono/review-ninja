import { describe, expect, it } from "vitest";

import type { PullDetail, PullSummary } from "./github/types";
import {
  isSavedSession,
  RECENT_SHOWN,
  savedPullsOnly,
  savedSessionOf,
  shownRecents,
  summaryOf,
  withFresh,
  withFreshSessions,
  withoutPinned,
  withoutPinnedSessions,
  withPinMoved,
  withPinToggled,
  withRenamed,
  withSessionsCoalesced,
  withVisit,
  type SavedItem,
  type SavedPulls,
} from "./saved-pulls";
import { sessionForPull, sessionMatchesPull, sessionsWithoutPull, type CursorSession } from "./sessions";

const pull = (id: string, title = id): PullSummary => ({
  id,
  owner: "o",
  repo: "r",
  number: 1,
  title,
  url: "",
  state: "OPEN",
  isDraft: false,
  author: null,
  createdAt: "2026-01-01",
  updatedAt: "2026-01-01",
  reviewDecision: null,
  checkState: null,
  viewerCanUpdate: false,
});

const ids = (items: SavedItem[]) => items.map((p) => p.id);
const titleOf = (item: SavedItem) => (isSavedSession(item) ? item.session.name : item.title);
const empty: SavedPulls = { pinned: [], recent: [] };

const session = (id: string, name = id, extra: Partial<CursorSession> = {}): CursorSession => ({
  id,
  name,
  folder: `/w/${id}`,
  project: "r",
  branch: "feat",
  updatedAt: "2026-01-01",
  ...extra,
});

describe("withVisit", () => {
  it("puts the pull request first in recents, once", () => {
    const saved = withVisit(withVisit(withVisit(empty, pull("a")), pull("b")), pull("a"));
    expect(ids(saved.recent)).toEqual(["a", "b"]);
  });

  it("keeps only the summary of a detail, refreshing a pinned copy too", () => {
    const detail = {
      ...pull("a", "new"),
      openThreadCount: 3,
      bodyHTML: "<p>long</p>",
      files: [],
    } as unknown as PullDetail;
    const saved = withVisit({ pinned: [pull("a", "old")], recent: [] }, detail);
    expect(saved.recent[0]).toEqual(summaryOf({ ...pull("a", "new"), openThreadCount: 3 }));
    expect(saved.recent[0]).not.toHaveProperty("bodyHTML");
    expect(titleOf(saved.pinned[0])).toBe("new");
  });
});

describe("withRenamed", () => {
  it("renames the matching pull across pinned and recent without touching other entries", () => {
    const a = { ...pull("a", "Old title"), number: 1 };
    const b = { ...pull("b", "Other"), number: 2 };
    const saved = withRenamed({ pinned: [a], recent: [b, a] }, { owner: "o", repo: "r", number: 1 }, "New title");
    expect(saved.pinned.map(titleOf)).toEqual(["New title"]);
    expect(saved.recent.map(titleOf)).toEqual(["Other", "New title"]);
  });
});

describe("withPinToggled", () => {
  it("adds to the end, and removes when pinned already", () => {
    const pinned = withPinToggled(withPinToggled(empty, pull("a")), pull("b"));
    expect(ids(pinned.pinned)).toEqual(["a", "b"]);
    expect(ids(withPinToggled(pinned, pull("a")).pinned)).toEqual(["b"]);
  });
});

describe("withPinMoved", () => {
  const saved: SavedPulls = { pinned: ["a", "b", "c", "d"].map((id) => pull(id)), recent: [] };
  it("moves a pin to before the one at the place given", () => {
    expect(ids(withPinMoved(saved, "a", 3).pinned)).toEqual(["b", "c", "a", "d"]);
    expect(ids(withPinMoved(saved, "d", 0).pinned)).toEqual(["d", "a", "b", "c"]);
    expect(ids(withPinMoved(saved, "b", 4).pinned)).toEqual(["a", "c", "d", "b"]);
    expect(ids(withPinMoved(saved, "b", 1).pinned)).toEqual(["a", "b", "c", "d"]);
    expect(withPinMoved(saved, "z", 0)).toBe(saved);
  });
});

describe("withFresh", () => {
  it("replaces summaries GitHub returned and keeps the rest", () => {
    const saved = withFresh({ pinned: [pull("a", "old")], recent: [pull("b", "old"), pull("a", "old")] }, [
      pull("a", "new"),
    ]);
    expect(saved.pinned.map(titleOf)).toEqual(["new"]);
    expect(saved.recent.map(titleOf)).toEqual(["old", "new"]);
  });
});

describe("shownRecents", () => {
  it("leaves out pinned pull requests and shows a few", () => {
    const recent = ["a", "b", "c", "d", "e", "f", "g"].map((id) => pull(id));
    expect(ids(shownRecents({ pinned: [pull("b")], recent }))).toEqual(["a", "c", "d", "e", "f"]);
    expect(shownRecents({ pinned: [], recent })).toHaveLength(RECENT_SHOWN);
  });
});

describe("withoutPinned", () => {
  it("leaves pinned pull requests out of an inbox section and its count", () => {
    const section = { pulls: ["a", "b", "c"].map((id) => pull(id)), total: 10 };
    const shown = withoutPinned({ pinned: [pull("b"), pull("z")], recent: [] }, section);
    expect(ids(shown.pulls)).toEqual(["a", "c"]);
    expect(shown.total).toBe(9);
  });
});

describe("Cursor sessions in saved pulls and PR matching", () => {
  it("pins, reorders, visits, and refreshes sessions alongside pull requests", () => {
    const s1 = session("s1", "Old session");
    const saved = withVisit(withPinToggled(withPinToggled(empty, pull("a")), savedSessionOf(s1)), savedSessionOf(s1));
    expect(ids(saved.pinned)).toEqual(["a", "session:s1"]);
    expect(savedPullsOnly(saved.pinned).map((p) => p.id)).toEqual(["a"]);
    expect(shownRecents(saved)).toEqual([]);
    expect(withoutPinnedSessions(saved, [s1, session("s2")]).map((s) => s.id)).toEqual(["s2"]);

    const moved = withPinMoved(saved, "session:s1", 0);
    expect(ids(moved.pinned)).toEqual(["session:s1", "a"]);

    const refreshed = withFreshSessions(moved, [session("s1", "New session")]);
    expect(refreshed.pinned.map(titleOf)).toEqual(["New session", "a"]);
    expect(refreshed.recent.map(titleOf)).toEqual(["New session"]);
  });

  it("matches sessions against open pull requests and hides them from In Development", () => {
    const openPr: PullSummary = { ...pull("pr1"), owner: "acme", repo: "web", headRefName: "feat/one" };
    const mergedPr: PullSummary = {
      ...pull("pr2"),
      owner: "acme",
      repo: "web",
      state: "MERGED",
      headRefName: "feat/merged",
    };
    const byRemote = session("s1", "Worktree", { project: "default", branch: "feat/one", repos: ["acme/web"] });
    const byProject = session("s2", "Project", { project: "web", branch: "feat/one" });
    const onMerged = session("s3", "Merged", { project: "web", branch: "feat/merged", repos: ["acme/web"] });
    const localOnly = session("s4", "WIP", { project: "web", branch: "main", repos: ["acme/web"] });

    expect(sessionMatchesPull(byRemote, openPr)).toBe(true);
    expect(sessionMatchesPull(byProject, openPr)).toBe(true);
    expect(sessionMatchesPull(onMerged, mergedPr)).toBe(false);
    expect(sessionMatchesPull(localOnly, openPr)).toBe(false);
    expect(sessionForPull(openPr, [localOnly, byRemote])?.id).toBe("s1");
    expect(sessionsWithoutPull([byRemote, onMerged, localOnly], [openPr, mergedPr]).map((s) => s.id)).toEqual([
      "s3",
      "s4",
    ]);
  });

  it("coalesces pinned and recent sessions into matching open pull requests", () => {
    const matched = session("s1", "Column IDs", {
      project: "regbase-research",
      branch: "cursor/custom-column-ids",
      repos: ["regbase/regbase-research"],
    });
    const other = session("s2", "Unrelated", {
      project: "regbase-research",
      branch: "other-branch",
      repos: ["regbase/regbase-research"],
    });
    const pr: PullSummary = {
      ...pull("pr1479", "Store custom project columns under stable col_* IDs"),
      owner: "regbase",
      repo: "regbase-research",
      number: 1479,
      headRefName: "cursor/custom-column-ids",
    };
    const merged: PullSummary = {
      ...pull("pr999", "Old merged"),
      owner: "regbase",
      repo: "regbase-research",
      number: 999,
      state: "MERGED",
      headRefName: "other-branch",
    };

    const saved: SavedPulls = {
      pinned: [pull("a"), savedSessionOf(matched), savedSessionOf(other)],
      recent: [savedSessionOf(matched), pull("b")],
    };
    const coalesced = withSessionsCoalesced(saved, [pr, merged]);
    expect(ids(coalesced.pinned)).toEqual(["a", "pr1479", "session:s2"]);
    expect(ids(coalesced.recent)).toEqual(["pr1479", "b"]);
    expect(ids(shownRecents(coalesced))).toEqual(["b"]);

    // Returns the same reference when nothing matches, avoiding unnecessary saves/re-renders.
    expect(withSessionsCoalesced(coalesced, [pr, merged])).toBe(coalesced);

    // Deduplicates when both the session and the PR are already pinned (in either order).
    expect(ids(withSessionsCoalesced({ pinned: [pr, savedSessionOf(matched)], recent: [] }, [pr]).pinned)).toEqual([
      "pr1479",
    ]);
    expect(ids(withSessionsCoalesced({ pinned: [savedSessionOf(matched), pr], recent: [] }, [pr]).pinned)).toEqual([
      "pr1479",
    ]);
  });
});
