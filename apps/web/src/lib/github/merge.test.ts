import { describe, expect, it } from "vitest";

import {
  allowedMergeMethods,
  headerAction,
  initialMergeMethod,
  mergeButton,
  mergeReadiness,
  showsMergeInPopover,
  stateChanges,
} from "./merge";
import type { MergeMethod, MergeOptions, PullDetail } from "./types";

const pull = (options: Partial<PullDetail> = {}) =>
  ({
    state: "OPEN",
    isDraft: false,
    viewerDidAuthor: false,
    viewerHasReviewed: false,
    viewerLatestReview: null,
    pendingReviewId: null,
    ...options,
  }) as PullDetail;

describe("headerAction", () => {
  it("submits a first review and updates a later one", () => {
    expect(headerAction(pull())).toEqual({ type: "review", update: false });
    expect(headerAction(pull({ viewerHasReviewed: true, viewerLatestReview: "COMMENTED" }))).toEqual({
      type: "review",
      update: true,
    });
  });

  it("shows the viewer's approval", () => {
    expect(headerAction(pull({ viewerHasReviewed: true, viewerLatestReview: "APPROVED" }))).toEqual({
      type: "approved",
    });
  });

  it("merges the viewer's own open pull request, approved or not", () => {
    expect(headerAction(pull({ viewerDidAuthor: true }))).toEqual({ type: "merge" });
    expect(headerAction(pull({ viewerDidAuthor: true, state: "CLOSED" }))).toEqual({ type: "review", update: false });
  });

  it("says a merged pull request has merged, whoever wrote or approved it", () => {
    expect(headerAction(pull({ state: "MERGED" }))).toEqual({ type: "merged" });
    expect(headerAction(pull({ state: "MERGED", viewerDidAuthor: true }))).toEqual({ type: "merged" });
    expect(headerAction(pull({ state: "MERGED", viewerLatestReview: "APPROVED" }))).toEqual({ type: "merged" });
  });

  it("puts an unsubmitted review first", () => {
    const pending = { pendingReviewId: "PRR_1", viewerHasReviewed: true };
    expect(headerAction(pull({ ...pending, viewerDidAuthor: true }))).toEqual({ type: "review", update: true });
    expect(headerAction(pull({ ...pending, viewerLatestReview: "APPROVED" }))).toEqual({ type: "review", update: true });
    expect(headerAction(pull({ ...pending, state: "MERGED" }))).toEqual({ type: "review", update: true });
  });
});

describe("showsMergeInPopover", () => {
  it("shows merge controls for author PRs and open approved PRs", () => {
    expect(showsMergeInPopover(pull({ viewerDidAuthor: true }))).toBe(true);
    expect(showsMergeInPopover(pull({ viewerLatestReview: "APPROVED" }))).toBe(true);
    expect(showsMergeInPopover(pull({ reviewDecision: "APPROVED" }))).toBe(true);
  });

  it("hides merge controls when unapproved, pending review, closed, or merged", () => {
    expect(showsMergeInPopover(pull())).toBe(false);
    expect(showsMergeInPopover(pull({ viewerLatestReview: "COMMENTED" }))).toBe(false);
    expect(showsMergeInPopover(pull({ viewerLatestReview: "APPROVED", pendingReviewId: "PRR_1" }))).toBe(false);
    expect(showsMergeInPopover(pull({ reviewDecision: "APPROVED", pendingReviewId: "PRR_1" }))).toBe(false);
    expect(showsMergeInPopover(pull({ state: "CLOSED", viewerLatestReview: "APPROVED" }))).toBe(false);
    expect(showsMergeInPopover(pull({ state: "MERGED", viewerLatestReview: "APPROVED" }))).toBe(false);
  });
});

describe("stateChanges", () => {
  it("drafts or closes an open pull request, and readies a draft", () => {
    expect(stateChanges(pull({ viewerCanUpdate: true }))).toEqual({ draft: true, closed: true });
    expect(stateChanges(pull({ viewerCanUpdate: true, isDraft: true }))).toEqual({ draft: false, closed: true });
  });

  it("only reopens a closed one", () => {
    expect(stateChanges(pull({ viewerCanUpdate: true, state: "CLOSED" }))).toEqual({ draft: null, closed: false });
  });

  it("changes nothing that has merged, or that the viewer may not change", () => {
    expect(stateChanges(pull({ viewerCanUpdate: true, state: "MERGED" }))).toEqual({ draft: null, closed: null });
    expect(stateChanges(pull())).toEqual({ draft: null, closed: null });
  });
});

describe("mergeReadiness", () => {
  it("is ready when GitHub would merge it", () => {
    expect(mergeReadiness("CLEAN", false, "APPROVED")).toEqual({ type: "ready", note: null });
    expect(mergeReadiness("UNSTABLE", false, "APPROVED").type).toBe("ready");
  });

  it("offers a bypass for blocked merges only to those allowed one", () => {
    expect(mergeReadiness("BLOCKED", false, "REVIEW_REQUIRED", true)).toEqual({
      type: "needs-bypass",
      reason: "It needs an approving review.",
    });
    expect(mergeReadiness("BLOCKED", false, "REVIEW_REQUIRED").type).toBe("blocked");
    expect(mergeReadiness("BEHIND", false, "APPROVED", true).type).toBe("needs-bypass");
  });

  it("never bypasses conflicts, drafts or an unknown state", () => {
    expect(mergeReadiness("DIRTY", false, "APPROVED", true).type).toBe("blocked");
    expect(mergeReadiness("CLEAN", true, "APPROVED", true).type).toBe("blocked");
    expect(mergeReadiness("UNKNOWN", false, "APPROVED", true).type).toBe("blocked");
    expect(mergeReadiness(null, false, "APPROVED", true).type).toBe("blocked");
  });

  it("names conflicts before a draft, as the merge button does", () => {
    expect(mergeReadiness("DIRTY", true, "APPROVED")).toEqual({
      type: "blocked",
      reason: "This branch has conflicts to resolve first.",
    });
  });
});

describe("allowedMergeMethods", () => {
  const repository = new Set<MergeMethod>(["MERGE", "SQUASH"]);

  it("keeps the repository's methods that every limiting rule allows", () => {
    expect(allowedMergeMethods(repository, [])).toEqual(["MERGE", "SQUASH"]);
    expect(allowedMergeMethods(repository, [{ allowedMergeMethods: ["SQUASH", "REBASE"] }])).toEqual(["SQUASH"]);
  });

  it("ignores rules that don't limit methods", () => {
    expect(allowedMergeMethods(repository, [{ allowedMergeMethods: null }, { allowedMergeMethods: [] }])).toEqual([
      "MERGE",
      "SQUASH",
    ]);
  });
});

describe("initialMergeMethod", () => {
  const options: Omit<MergeOptions, "methods" | "preferred"> = {
    status: "CLEAN",
    canBypass: false,
    autoMerge: null,
    canEnableAutoMerge: false,
    canDisableAutoMerge: false,
  };

  it("starts with the viewer's default when it is allowed", () => {
    expect(initialMergeMethod({ ...options, methods: ["MERGE", "SQUASH"], preferred: "SQUASH" })).toBe("SQUASH");
    expect(initialMergeMethod({ ...options, methods: ["SQUASH"], preferred: "MERGE" })).toBe("SQUASH");
    expect(initialMergeMethod({ ...options, methods: [], preferred: "MERGE" })).toBeNull();
  });

  it("starts with the active auto-merge method when it is allowed", () => {
    expect(
      initialMergeMethod({
        ...options,
        methods: ["MERGE", "SQUASH"],
        preferred: "MERGE",
        autoMerge: { method: "SQUASH", enabledBy: "alice" },
      }),
    ).toBe("SQUASH");
  });
});

describe("mergeButton", () => {
  const options = (overrides: Partial<MergeOptions> = {}): MergeOptions => ({
    methods: ["SQUASH"],
    preferred: null,
    status: "BLOCKED",
    canBypass: false,
    autoMerge: null,
    canEnableAutoMerge: true,
    canDisableAutoMerge: false,
    ...overrides,
  });

  it("accounts for auto-merge when blocked or already enabled", () => {
    expect(mergeButton(undefined, false)).toEqual({ type: "merge" });
    expect(mergeButton(undefined, true)).toEqual({ type: "draft" });
    expect(mergeButton(options({ status: "CLEAN" }), false)).toEqual({ type: "ready" });
    expect(mergeButton(options({ status: "HAS_HOOKS" }), false)).toEqual({ type: "ready" });
    expect(mergeButton(options({ status: "UNSTABLE" }), false)).toEqual({ type: "ready" });
    expect(mergeButton(options({ status: "CLEAN", methods: [] }), false)).toEqual({ type: "merge" });
    expect(mergeButton(options({ status: "CLEAN" }), true)).toEqual({ type: "draft" });
    expect(mergeButton(options({ status: "BLOCKED" }), false)).toEqual({ type: "enable-auto-merge" });
    expect(mergeButton(options({ status: "BEHIND" }), false)).toEqual({ type: "enable-auto-merge" });
    expect(mergeButton(options({ status: "BLOCKED", canEnableAutoMerge: false }), false)).toEqual({ type: "merge" });
    expect(mergeButton(options({ status: "BLOCKED", methods: [] }), false)).toEqual({ type: "merge" });
    expect(mergeButton(options({ status: "BLOCKED" }), true)).toEqual({ type: "draft" });
    expect(mergeButton(options({ status: "DIRTY" }), true)).toEqual({ type: "conflicts" });
    expect(mergeButton(options({ status: "UNKNOWN" }), false)).toEqual({ type: "merge" });
    expect(
      mergeButton(options({ status: "BLOCKED", autoMerge: { method: "SQUASH", enabledBy: "alice" } }), false),
    ).toEqual({ type: "auto-merging", method: "SQUASH" });
    expect(
      mergeButton(options({ status: "DIRTY", autoMerge: { method: "SQUASH", enabledBy: "alice" } }), false),
    ).toEqual({ type: "conflicts" });
  });
});
