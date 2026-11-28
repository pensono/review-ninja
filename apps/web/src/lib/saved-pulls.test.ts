import { describe, expect, it } from "vitest";

import type { PullDetail, PullSummary } from "./github/types";
import {
  RECENT_SHOWN,
  shownRecents,
  summaryOf,
  withFresh,
  withoutPinned,
  withPinMoved,
  withPinToggled,
  withVisit,
  type SavedPulls,
} from "./saved-pulls";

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

const ids = (pulls: PullSummary[]) => pulls.map((p) => p.id);
const empty: SavedPulls = { pinned: [], recent: [] };

describe("withVisit", () => {
  it("puts the pull request first in recents, once", () => {
    const saved = withVisit(withVisit(withVisit(empty, pull("a")), pull("b")), pull("a"));
    expect(ids(saved.recent)).toEqual(["a", "b"]);
  });

  it("keeps only the summary of a detail, refreshing a pinned copy too", () => {
    const detail = { ...pull("a", "new"), bodyHTML: "<p>long</p>", files: [] } as unknown as PullDetail;
    const saved = withVisit({ pinned: [pull("a", "old")], recent: [] }, detail);
    expect(saved.recent[0]).toEqual(summaryOf(pull("a", "new")));
    expect(saved.recent[0]).not.toHaveProperty("bodyHTML");
    expect(saved.pinned[0].title).toBe("new");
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
    expect(saved.pinned.map((p) => p.title)).toEqual(["new"]);
    expect(saved.recent.map((p) => p.title)).toEqual(["old", "new"]);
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
