import { describe, expect, it } from "vitest";

import type {
  ActivityEntry,
  BotSummary,
  PullDetail,
  ReviewComment,
  ReviewerCandidate,
  ReviewerState,
  ReviewThread,
} from "./github/types";
import {
  botReviewStatus,
  featuredReviewers,
  filterReviewerCandidates,
  mergeComments,
  pendingComments,
  plainCommentExcerpt,
  reviewerApprovalIsGreen,
  reviewerComments,
  threadPlace,
  threadsByPass,
} from "./review";

const comment = (id: string, options: Partial<ReviewComment> = {}): ReviewComment => ({
  id,
  author: { login: "me", avatarUrl: "" },
  bodyHTML: `<p>${id}</p>`,
  createdAt: "2026-01-01T00:00:00Z",
  isPending: true,
  viewerCanDelete: true,
  url: "",
  ...options,
});

const thread = (id: string, path: string, line: number | null, comments: ReviewComment[], options: Partial<ReviewThread> = {}): ReviewThread => ({
  id,
  path,
  line,
  startLine: null,
  side: "RIGHT",
  startSide: null,
  subjectType: "LINE",
  isResolved: false,
  isOutdated: false,
  viewerCanReply: true,
  viewerCanResolve: true,
  viewerCanUnresolve: false,
  comments,
  ...options,
});

describe("pendingComments", () => {
  it("keeps only pending comments, by file in tree order and then by line", () => {
    const items = pendingComments(
      [
        thread("t1", "b.ts", 20, [comment("b20")]),
        thread("t2", "a.ts", 5, [comment("published", { isPending: false })]),
        thread("t3", "b.ts", 3, [comment("b3")]),
        thread("t4", "b.ts", null, [comment("bfile")], { subjectType: "FILE" }),
        thread("t5", "z.ts", 1, [comment("z1")]),
        thread("t6", "c.ts", 1, [comment("c1")]),
      ],
      ["c.ts", "b.ts", "a.ts"],
    );
    expect(items.map((item) => item.comment.id)).toEqual(["c1", "bfile", "b3", "b20", "z1"]);
  });

  it("names who a reply answers", () => {
    const items = pendingComments(
      [
        thread("t1", "a.ts", 1, [
          comment("theirs", { isPending: false, author: { login: "alice", avatarUrl: "" } }),
          comment("mine"),
        ]),
        thread("t2", "a.ts", 2, [comment("new")]),
      ],
      ["a.ts"],
    );
    expect(items.map((item) => [item.comment.id, item.replyTo])).toEqual([
      ["mine", "alice"],
      ["new", null],
    ]);
  });
});

describe("threadsByPass", () => {
  const by = (login: string) => [comment(login, { author: { login, avatarUrl: "" } })];

  it("groups by reviewer and reviewed commit, the latest pass first, open before resolved", () => {
    const passes = threadsByPass(
      [
        thread("a-old-1", "b.ts", 9, by("alice"), { reviewedOid: "c1", reviewedAt: "2026-01-01" }),
        thread("bob", "a.ts", 1, by("bob"), { reviewedOid: "c1", reviewedAt: "2026-01-02" }),
        thread("a-done", "a.ts", 2, by("alice"), { reviewedOid: "c2", reviewedAt: "2026-01-03", isResolved: true }),
        thread("a-new-b", "b.ts", 5, by("alice"), { reviewedOid: "c2", reviewedAt: "2026-01-03" }),
        thread("a-new-a", "a.ts", 7, by("alice"), { reviewedOid: "c2", reviewedAt: "2026-01-04" }),
        thread("a-old-2", "a.ts", 3, by("alice"), { reviewedOid: "c1", reviewedAt: "2026-01-01" }),
      ],
      ["a.ts", "b.ts"],
    );
    expect(passes.map((pass) => [pass.key, pass.at, pass.threads.map((t) => t.id)])).toEqual([
      ["alice@c2", "2026-01-04", ["a-new-a", "a-new-b", "a-done"]],
      ["bob@c1", "2026-01-02", ["bob"]],
      ["alice@c1", "2026-01-01", ["a-old-2", "a-old-1"]],
    ]);
  });
});

describe("threadPlace", () => {
  it("describes lines, ranges, files, and outdated threads", () => {
    expect(threadPlace(thread("t", "a", 4, []))).toBe("Line 4");
    expect(threadPlace(thread("t", "a", 9, [], { startLine: 4 }))).toBe("Lines 4–9");
    expect(threadPlace(thread("t", "a", null, [], { subjectType: "FILE" }))).toBe("File");
    expect(threadPlace(thread("t", "a", null, []))).toBe("Outdated");
  });
});

describe("featuredReviewers", () => {
  const HEAD = "665d4b01234567890abcdef1234567890abcdef1";
  const OLD = "1111111aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
  const person = (
    login: string,
    state: ReviewerState["state"],
    options: Partial<ReviewerState> = {},
  ): ReviewerState => ({
    reviewer: { login, avatarUrl: "" },
    state,
    ...options,
  });
  const by = (login: string, options: Partial<ReviewComment> = {}) =>
    comment(login, { author: { login, avatarUrl: "" }, isPending: false, ...options });
  const codex = (status: BotSummary["status"], reviewedOids: string[] = ["665d4b0"]): BotSummary => ({
    id: "c",
    name: "Codex",
    avatarUrl: null,
    status,
    text: "",
    links: [],
    url: null,
    at: "",
    reviewedOids,
  });
  const pull = (
    reviewers: ReviewerState[],
    threads: ReviewThread[] = [],
    options: Partial<PullDetail> = {},
  ) => ({ reviewers, threads, headRefOid: HEAD, reviewDecision: null, ...options }) as PullDetail;

  it("shows only those requesting changes, in red", () => {
    const featured = featuredReviewers(
      pull([person("ann", "APPROVED"), person("bob", null), person("cat", "COMMENTED"), person("dan", "CHANGES_REQUESTED")]),
      [codex("success")],
    );
    expect(featured.people.map(({ reviewer }) => reviewer.login)).toEqual(["dan"]);
    expect(featured.bots).toEqual([]);
    expect(featured.tone).toBe("failure");
  });

  it("shows anyone with a conversation still open, in amber", () => {
    const featured = featuredReviewers(
      pull(
        [person("ann", "APPROVED"), person("cat", "COMMENTED"), person("dan", "COMMENTED")],
        [
          thread("t1", "a.ts", 1, [by("cat")]),
          thread("t2", "a.ts", 2, [by("dan")], { isResolved: true }),
          thread("t3", "a.ts", 3, [by("dan", { isPending: true })]),
        ],
      ),
      [],
    );
    expect(featured.people.map(({ reviewer }) => reviewer.login)).toEqual(["cat"]);
    expect(featured.tone).toBe("warning");
  });

  it("shows a reviewing bot with open findings or a failed run, in amber", () => {
    const featured = featuredReviewers(pull([person("ann", "APPROVED")]), [codex("warning")]);
    expect(featured.bots.map((bot) => bot.name)).toEqual(["Codex"]);
    expect(featured.tone).toBe("warning");
    expect(featuredReviewers(pull([]), [codex("failure")]).bots.map((bot) => bot.name)).toEqual(["Codex"]);
  });

  it("shows no one without a problem: amber while anyone is yet to review, green once someone approved", () => {
    const approved = featuredReviewers(pull([person("ann", "APPROVED")]), [codex("success")]);
    expect([approved.people, approved.bots, approved.tone]).toEqual([[], [], "success"]);
    expect(featuredReviewers(pull([]), [codex("success")]).tone).toBe("success");
    expect(featuredReviewers(pull([person("ann", "APPROVED"), person("bob", null)]), []).tone).toBe("warning");
    expect(featuredReviewers(pull([person("ann", "APPROVED")]), [codex("pending")]).tone).toBe("warning");
    expect(featuredReviewers(pull([person("cat", "COMMENTED")]), []).tone).toBeNull();
  });

  it("defaults bot readiness to last commit and respects configurable bot rules", () => {
    const staleCodex = codex("success", ["1111111"]);
    const freshCodex = codex("success", ["665d4b0"]);
    const mixedCodex = codex("success", ["665d4b0", "1111111"]);
    const staleAppBot = person("coderabbitai", "APPROVED", { reviewedOid: OLD, isBot: true });
    const freshAppBot = person("coderabbitai", "APPROVED", { reviewedOid: HEAD, isBot: true });

    // Default (humans: any-commit, bots: last-commit): stale or non-affirmative bot reviews are not green.
    const resolvedCodex = codex("neutral", ["665d4b0"]);
    const missingOidCodex = codex("success", []);
    expect(featuredReviewers(pull([]), [staleCodex]).tone).toBeNull();
    expect(featuredReviewers(pull([]), [mixedCodex]).tone).toBeNull();
    expect(featuredReviewers(pull([]), [resolvedCodex]).tone).toBeNull();
    expect(featuredReviewers(pull([]), [missingOidCodex]).tone).toBeNull();
    expect(featuredReviewers(pull([staleAppBot]), []).tone).toBeNull();
    expect(featuredReviewers(pull([]), [freshCodex]).tone).toBe("success");
    expect(featuredReviewers(pull([freshAppBot]), []).tone).toBe("success");

    // Individual bot indicators also only show green for an affirmative review on the latest commit.
    expect(botReviewStatus(staleCodex, HEAD)).toBe("neutral");
    expect(botReviewStatus(mixedCodex, HEAD)).toBe("neutral");
    expect(botReviewStatus(resolvedCodex, HEAD)).toBe("neutral");
    expect(botReviewStatus(missingOidCodex, HEAD)).toBe("neutral");
    expect(botReviewStatus(freshCodex, HEAD)).toBe("success");
    expect(reviewerApprovalIsGreen(staleAppBot, HEAD)).toBe(false);
    expect(reviewerApprovalIsGreen(freshAppBot, HEAD)).toBe(true);

    // Bots set to any-commit: stale bot approval counts as green.
    expect(featuredReviewers(pull([]), [staleCodex], { humans: "any-commit", bots: "any-commit" }).tone).toBe("success");
    expect(featuredReviewers(pull([staleAppBot]), [], { humans: "any-commit", bots: "any-commit" }).tone).toBe("success");

    // Bots set to repository: follows GitHub reviewDecision when a bot approved.
    const repoBot = { humans: "last-commit", bots: "repository" } as const;
    expect(featuredReviewers(pull([], [], { reviewDecision: "REVIEW_REQUIRED" }), [freshCodex], repoBot).tone).toBeNull();
    expect(featuredReviewers(pull([], [], { reviewDecision: "APPROVED" }), [freshCodex], repoBot).tone).toBe("success");
    // A human-only repo approval does not bypass the human last-commit rule via the bot repository rule.
    expect(
      featuredReviewers(
        pull([person("ann", "APPROVED", { reviewedOid: OLD })], [], { reviewDecision: "APPROVED" }),
        [],
        repoBot,
      ).tone,
    ).toBeNull();
  });

  it("supports any-commit, last-commit, and repository rules for human reviewers", () => {
    const staleHuman = person("ann", "APPROVED", { reviewedOid: OLD });
    const freshHuman = person("ann", "APPROVED", { reviewedOid: HEAD });

    // Default humans: any-commit.
    expect(featuredReviewers(pull([staleHuman]), []).tone).toBe("success");

    // Humans: last-commit.
    const lastHuman = { humans: "last-commit", bots: "last-commit" } as const;
    expect(featuredReviewers(pull([staleHuman]), [], lastHuman).tone).toBeNull();
    expect(featuredReviewers(pull([freshHuman]), [], lastHuman).tone).toBe("success");

    // Humans: repository.
    const repoHuman = { humans: "repository", bots: "last-commit" } as const;
    expect(featuredReviewers(pull([freshHuman], [], { reviewDecision: "REVIEW_REQUIRED" }), [], repoHuman).tone).toBeNull();
    expect(featuredReviewers(pull([staleHuman], [], { reviewDecision: "APPROVED" }), [], repoHuman).tone).toBe("success");
    expect(featuredReviewers(pull([staleHuman], [], { reviewDecision: null }), [], repoHuman).tone).toBe("success");
  });
});

describe("filterReviewerCandidates", () => {
  const candidates: ReviewerCandidate[] = [
    { login: "author", name: "PR Author", avatarUrl: null, group: "org" },
    { login: "pending-user", name: "Already Requested", avatarUrl: null, group: "org" },
    { login: "jannisp", name: "Jannis Peters", avatarUrl: null, group: "org" },
    { login: "alex-dev", name: "Alex Jannis", avatarUrl: null, group: "org" },
    { login: "contrib", name: "External Jannis", avatarUrl: null, group: "participant" },
    { login: "other", name: "Someone Else", avatarUrl: null, group: "participant" },
  ];

  it("matches org members and repo participants by substring and fuzzy subsequence", () => {
    const sub = filterReviewerCandidates(candidates, "jannis", "author", new Set(["pending-user"]));
    expect(sub.org.map((c) => c.login)).toEqual(["jannisp", "alex-dev"]);
    expect(sub.participants.map((c) => c.login)).toEqual(["contrib"]);

    const fuzzy = filterReviewerCandidates(candidates, "jnsp", "author", new Set(["pending-user"]));
    expect(fuzzy.org.map((c) => c.login)).toEqual(["jannisp"]);
    expect(fuzzy.participants).toEqual([]);

    const all = filterReviewerCandidates(candidates, "", "author", new Set(["pending-user"]));
    expect(all.org.map((c) => c.login)).toEqual(["jannisp", "alex-dev"]);
    expect(all.participants.map((c) => c.login)).toEqual(["contrib", "other"]);
  });
});

describe("reviewerComments & mergeComments", () => {
  it("extracts latest approval notes and puts approved-reviewer open threads first", () => {
    const reviewers: ReviewerState[] = [
      { reviewer: { login: "maya", avatarUrl: "" }, state: "APPROVED" },
      { reviewer: { login: "alex", avatarUrl: "" }, state: "APPROVED" },
      { reviewer: { login: "bob", avatarUrl: "" }, state: "CHANGES_REQUESTED" },
    ];
    const activity: ActivityEntry[] = [
      {
        id: "r1",
        author: { login: "maya", avatarUrl: "" },
        at: "2026-01-01T00:00:00Z",
        kind: { type: "review", state: "APPROVED", inlineComments: 1, inline: [] },
        bodyHTML: "<p>LGTM &amp; ship once you fix the nit</p>",
        automated: false,
        hiddenReason: null,
      },
      {
        id: "r2",
        author: { login: "alex", avatarUrl: "" },
        at: "2026-01-01T00:00:00Z",
        kind: { type: "review", state: "APPROVED", inlineComments: 0, inline: [] },
        bodyHTML: "<p>Earlier note</p>",
        automated: false,
        hiddenReason: null,
      },
      {
        id: "r3",
        author: { login: "alex", avatarUrl: "" },
        at: "2026-01-01T00:05:00Z",
        kind: { type: "review", state: "APPROVED", inlineComments: 0, inline: [] },
        bodyHTML: "",
        automated: false,
        hiddenReason: null,
      },
      {
        id: "r4",
        author: { login: "bob", avatarUrl: "" },
        at: "2026-01-01T00:00:00Z",
        kind: { type: "review", state: "APPROVED", inlineComments: 0, inline: [] },
        bodyHTML: "<p>Stale approval</p>",
        automated: false,
        hiddenReason: null,
      },
    ];
    const threads: ReviewThread[] = [
      thread("bob-open", "a.ts", 10, [comment("c1", { author: { login: "bob", avatarUrl: "" }, isPending: false })]),
      thread("maya-open", "b.ts", 45, [comment("c2", { author: { login: "maya", avatarUrl: "" }, isPending: false })]),
      thread(
        "maya-resolved",
        "c.ts",
        5,
        [comment("c3", { author: { login: "maya", avatarUrl: "" }, isPending: false })],
        { isResolved: true },
      ),
      thread("maya-pending", "d.ts", 8, [comment("c4", { author: { login: "maya", avatarUrl: "" }, isPending: true })]),
    ];

    expect(plainCommentExcerpt("<!-- bot --><p>Hello &amp; <code>world</code></p>")).toBe("Hello & world");

    const byReviewer = reviewerComments(reviewers, activity, threads);
    expect(byReviewer.get("maya")?.approvalNote?.text).toBe("LGTM & ship once you fix the nit");
    expect(byReviewer.get("maya")?.openThreads.map((t) => t.id)).toEqual(["maya-open"]);
    expect(byReviewer.get("alex")?.approvalNote).toBeNull();
    expect(byReviewer.get("bob")?.approvalNote).toBeNull();
    expect(byReviewer.get("bob")?.openThreads.map((t) => t.id)).toEqual(["bob-open"]);

    const merge = mergeComments(reviewers, activity, threads);
    expect(merge.approvalNotes.map((n) => n.reviewer.login)).toEqual(["maya"]);
    expect(merge.openThreads.map((t) => t.id)).toEqual(["maya-open", "bob-open"]);
  });
});
