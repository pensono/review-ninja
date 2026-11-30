import { describe, expect, it } from "vitest";

import type {
  BotSummary,
  PullDetail,
  ReviewComment,
  ReviewerCandidate,
  ReviewerState,
  ReviewThread,
} from "./github/types";
import { featuredReviewers, filterReviewerCandidates, pendingComments, threadPlace, threadsByPass } from "./review";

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
  const person = (login: string, state: ReviewerState["state"]): ReviewerState => ({
    reviewer: { login, avatarUrl: "" },
    state,
  });
  const by = (login: string, options: Partial<ReviewComment> = {}) =>
    comment(login, { author: { login, avatarUrl: "" }, isPending: false, ...options });
  const codex = (status: BotSummary["status"]): BotSummary => ({
    id: "c",
    name: "Codex",
    avatarUrl: null,
    status,
    text: "",
    links: [],
    url: null,
    at: "",
  });
  const pull = (reviewers: ReviewerState[], threads: ReviewThread[] = []) => ({ reviewers, threads }) as PullDetail;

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
