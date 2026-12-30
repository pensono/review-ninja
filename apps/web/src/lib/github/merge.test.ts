import { afterEach, describe, expect, it, vi } from "vitest";

import { openDownstackEntries } from "@/components/pull/stack";

import { mergeAsync, parseAction, performAction } from "./actions";
import {
  allowedMergeMethods,
  headerAction,
  initialMergeMethod,
  mergeButton,
  mergeReadiness,
  showsMergeInPopover,
  stateChanges,
} from "./merge";
import type { MergeMethod, MergeOptions, PullDetail, PullStack } from "./types";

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

describe("stacked pull requests & async merge", () => {
  const ref = { owner: "acme", repo: "app", number: 42 };
  const headOid = "a".repeat(40);

  afterEach(() => {
    vi.restoreAllMocks();
  });

  function jsonResponse(body: unknown, status = 200) {
    return new Response(JSON.stringify(body), {
      status,
      headers: { "Content-Type": "application/json" },
    });
  }

  it("computes open downstack pull requests in stack order", () => {
    const stack: PullStack = {
      number: 7,
      size: 4,
      position: 3,
      baseRefName: "main",
      entries: [
        { position: 1, number: 101, title: "Part 1", state: "MERGED", isDraft: false, reviewDecision: null, checkState: null, url: "" },
        { position: 2, number: 102, title: "Part 2", state: "OPEN", isDraft: false, reviewDecision: null, checkState: null, url: "" },
        { position: 3, number: 103, title: "Part 3", state: "OPEN", isDraft: false, reviewDecision: null, checkState: null, url: "" },
        { position: 4, number: 104, title: "Part 4", state: "OPEN", isDraft: false, reviewDecision: null, checkState: null, url: "" },
      ],
    };
    expect(openDownstackEntries(stack).map((e) => e.number)).toEqual([102]);
  });

  it("submits PUT merge-async with API version 2026-03-10 and polls until merged", async () => {
    const calls: { url: string; init?: RequestInit }[] = [];
    vi.spyOn(globalThis, "fetch").mockImplementation(async (input, init) => {
      const url = typeof input === "string" ? input : input instanceof URL ? input.toString() : input.url;
      calls.push({ url, init });
      if (calls.length === 1) {
        return jsonResponse({ status: "pending", details: { uuid: "job-1" } }, 202);
      }
      if (calls.length === 2) {
        return jsonResponse({ status: "pending", details: { uuid: "job-1" } }, 200);
      }
      return jsonResponse({ status: "merged", details: { sha: "deadbeef" } }, 200);
    });

    await mergeAsync("tok", ref, { method: "SQUASH", headOid, pollIntervalMs: 1, timeoutMs: 5000 });
    expect(calls).toHaveLength(3);
    expect(calls[0].url).toContain("/repos/acme/app/pulls/42/merge-async");
    expect(calls[0].init?.method).toBe("PUT");
    expect((calls[0].init?.headers as Record<string, string>)["X-GitHub-Api-Version"]).toBe("2026-03-10");
    expect(JSON.parse(String(calls[0].init?.body))).toEqual({ sha: headOid, merge_method: "squash" });
    expect(calls[1].url).toContain("/repos/acme/app/pulls/42/merge-async/job-1");
  });

  it("follows an existing pending UUID on 409 and surfaces failed messages", async () => {
    let step = 0;
    vi.spyOn(globalThis, "fetch").mockImplementation(async () => {
      step += 1;
      if (step === 1) return jsonResponse({ status: "pending", details: { uuid: "existing-9" } }, 409);
      return jsonResponse({ status: "failed", details: { message: "Required status check failed." } }, 200);
    });

    await expect(
      mergeAsync("tok", ref, { method: "MERGE", headOid, pollIntervalMs: 1, timeoutMs: 5000 }),
    ).rejects.toThrow("Required status check failed.");
  });

  it("omits merge_method for merge_queue and sends bypass_rules when bypassing", async () => {
    const bodies: unknown[] = [];
    vi.spyOn(globalThis, "fetch").mockImplementation(async (_input, init) => {
      bodies.push(JSON.parse(String(init?.body)));
      return jsonResponse({ status: "enqueued", details: {} }, 200);
    });

    await mergeAsync("tok", ref, { method: "SQUASH", headOid, useMergeQueue: true, pollIntervalMs: 1 });
    await mergeAsync("tok", ref, {
      method: "REBASE",
      headOid,
      bypass: true,
      useMergeQueue: true,
      pollIntervalMs: 1,
    });
    expect(bodies[0]).toEqual({ sha: headOid, merge_action: "merge_queue" });
    expect(bodies[1]).toEqual({
      sha: headOid,
      merge_method: "rebase",
      merge_action: "direct_merge",
      bypass_rules: true,
    });
  });

  it("falls back to merge-async when GraphQL rejects a stacked PR", async () => {
    const urls: string[] = [];
    vi.spyOn(globalThis, "fetch").mockImplementation(async (input) => {
      const url = typeof input === "string" ? input : input instanceof URL ? input.toString() : input.url;
      urls.push(url);
      if (urls.length === 1) {
        return jsonResponse({ data: { repository: { pullRequest: { id: "PR_42", pendingReviews: { nodes: [] } } } } });
      }
      if (urls.length === 2) {
        return jsonResponse({
          errors: [{ message: "This pull request is part of a stack and must be merged using the asynchronous merge REST API." }],
        });
      }
      return jsonResponse({ status: "merged", details: { sha: "feed" } }, 200);
    });

    await performAction("tok", ref, { type: "merge", method: "SQUASH", headOid });
    expect(urls).toHaveLength(3);
    expect(urls[2]).toContain("/repos/acme/app/pulls/42/merge-async");
  });

  it("sends includeStack on stacked auto-merge mutations and parses stacked action fields", async () => {
    const inputs: unknown[] = [];
    let call = 0;
    vi.spyOn(globalThis, "fetch").mockImplementation(async (_input, init) => {
      call += 1;
      const body = JSON.parse(String(init?.body)) as { variables?: { input?: unknown } };
      if (call === 1 || call === 3) {
        return jsonResponse({ data: { repository: { pullRequest: { id: "PR_42", pendingReviews: { nodes: [] } } } } });
      }
      inputs.push(body.variables?.input);
      return jsonResponse({ data: { ok: true } });
    });

    await performAction("tok", ref, { type: "enable-auto-merge", method: "SQUASH", headOid, isStacked: true });
    await performAction("tok", ref, { type: "disable-auto-merge", isStacked: true });
    expect(inputs[0]).toEqual({
      pullRequestId: "PR_42",
      mergeMethod: "SQUASH",
      expectedHeadOid: headOid,
      includeStack: true,
    });
    expect(inputs[1]).toEqual({ pullRequestId: "PR_42", includeStack: true });

    expect(
      parseAction({ type: "merge", method: "SQUASH", headOid, bypass: true, isStacked: true, useMergeQueue: false }),
    ).toEqual({ type: "merge", method: "SQUASH", headOid, bypass: true, isStacked: true });
    expect(parseAction({ type: "enable-auto-merge", method: "SQUASH", headOid, isStacked: true })).toEqual({
      type: "enable-auto-merge",
      method: "SQUASH",
      headOid,
      isStacked: true,
    });
    expect(parseAction({ type: "disable-auto-merge", isStacked: true })).toEqual({
      type: "disable-auto-merge",
      isStacked: true,
    });
  });
});
