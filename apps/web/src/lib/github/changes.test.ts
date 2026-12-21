import { describe, expect, it } from "vitest";

import { parseAction } from "./actions";
import { affects, isOnIn, toggleKey, togglingReaction, turned, withToggle, type PullToggle } from "./changes";
import { formatReactionTooltip, type PullDetail } from "./types";

const pull = {
  id: "PR_1",
  state: "OPEN",
  isDraft: false,
  reactions: [{ content: "HEART", count: 2, viewerHasReacted: false }],
  files: [{ path: "a.ts", viewed: "UNVIEWED" }],
  activity: [
    {
      id: "IC_1",
      author: null,
      at: "2026-01-01T00:00:00Z",
      kind: { type: "comment" },
      bodyHTML: "<p>hi</p>",
      automated: false,
      hiddenReason: null,
      reactions: [],
    },
    {
      id: "PRR_1",
      author: null,
      at: "2026-01-01T00:01:00Z",
      kind: {
        type: "review",
        state: "COMMENTED",
        inlineComments: 1,
        inline: [
          {
            threadId: "t",
            path: "a.ts",
            line: 1,
            replyTo: null,
            isResolved: false,
            isOutdated: false,
            comment: {
              id: "PRRC_1",
              author: null,
              bodyHTML: "<p>nit</p>",
              createdAt: "2026-01-01T00:01:00Z",
              isPending: false,
              viewerCanDelete: false,
              url: "",
              reactions: [],
            },
          },
        ],
      },
      bodyHTML: "",
      automated: false,
      hiddenReason: null,
      reactions: [],
    },
  ],
  threads: [
    {
      id: "t",
      isResolved: false,
      viewerCanResolve: true,
      viewerCanUnresolve: false,
      comments: [{ id: "PRRC_1", reactions: [] }],
    },
  ],
} as unknown as PullDetail;

const toggles: PullToggle[] = [
  { type: "viewed", path: "a.ts", viewed: true },
  { type: "resolve", threadId: "t", resolved: true },
  { type: "closed", closed: true },
  { type: "draft", draft: true },
  { type: "react", subjectId: "PR_1", content: "THUMBS_UP", reacted: true },
  { type: "react", subjectId: "IC_1", content: "ROCKET", reacted: true },
  { type: "react", subjectId: "PRRC_1", content: "EYES", reacted: true },
];

describe("toggles", () => {
  it("share a key with their opposite, and differ from each other", () => {
    for (const toggle of toggles) expect(toggleKey(turned(toggle, false))).toBe(toggleKey(toggle));
    expect(new Set(toggles.map(toggleKey)).size).toBe(toggles.length);
  });

  it("show on the pull request as made, either way", () => {
    for (const toggle of toggles) {
      expect(isOnIn(pull, toggle)).toBe(false);
      const made = withToggle(pull, toggle);
      expect(isOnIn(made, toggle)).toBe(true);
      expect(isOnIn(withToggle(made, turned(toggle, false)), toggle)).toBe(false);
    }
  });
});

describe("affects", () => {
  it("leaves the inbox alone for changes that don't show in it", () => {
    expect(affects({ type: "viewed", path: "a.ts", viewed: true })).toEqual([]);
    expect(affects({ type: "resolve", threadId: "t", resolved: true })).toEqual(["merge-options"]);
    expect(affects({ type: "comment", body: "hi" })).toEqual(["pull"]);
    expect(affects({ type: "rename", title: "New title" })).toEqual(["pull", "inbox"]);
    expect(affects({ type: "submit-review", event: "APPROVE", body: "" })).toContain("inbox");
    expect(affects({ type: "request-reviewer", login: "ann" })).toEqual(["pull", "merge-options", "inbox"]);
    expect(affects({ type: "remove-reviewer", login: "ann" })).toEqual(["pull", "merge-options", "inbox"]);
    expect(affects({ type: "merge", method: "SQUASH", headOid: "abc" })).toContain("inbox");
    expect(affects({ type: "enable-auto-merge", method: "SQUASH", headOid: "abc" })).toEqual(["merge-options"]);
    expect(affects({ type: "disable-auto-merge" })).toEqual(["merge-options"]);
  });
});

describe("parseAction reviewer mutations", () => {
  it("accepts user and team reviewer requests and removals, rejecting blank logins", () => {
    expect(parseAction({ type: "request-reviewer", login: " ann " })).toEqual({
      type: "request-reviewer",
      login: "ann",
    });
    expect(parseAction({ type: "remove-reviewer", login: "platform", isTeam: true })).toEqual({
      type: "remove-reviewer",
      login: "platform",
      isTeam: true,
    });
    expect(parseAction({ type: "request-reviewer", login: "   " })).toBeNull();
    expect(parseAction({ type: "remove-reviewer", login: "ann", isTeam: "yes" })).toBeNull();
  });

  it("parses rename actions, trimming whitespace and rejecting blank titles", () => {
    expect(parseAction({ type: "rename", title: "  Fix login flow  " })).toEqual({
      type: "rename",
      title: "Fix login flow",
    });
    expect(parseAction({ type: "rename", title: "   " })).toBeNull();
    expect(parseAction({ type: "rename", title: 123 })).toBeNull();
  });
});

describe("reactions", () => {
  it("keeps canonical GitHub order, updates counts idempotently, and removes zero-count groups", () => {
    const start = [{ content: "HEART" as const, count: 1, viewerHasReacted: false }];
    const withThumbsUp = togglingReaction(start, "THUMBS_UP", true);
    expect(withThumbsUp).toEqual([
      { content: "THUMBS_UP", count: 1, viewerHasReacted: true },
      { content: "HEART", count: 1, viewerHasReacted: false },
    ]);
    // Idempotent repeat
    expect(togglingReaction(withThumbsUp, "THUMBS_UP", true)).toEqual(withThumbsUp);

    // Incrementing an existing group someone else reacted to
    const hearted = togglingReaction(withThumbsUp, "HEART", true);
    expect(hearted[1]).toEqual({ content: "HEART", count: 2, viewerHasReacted: true });

    // Removing drops to 1 when another user still reacted, or deletes when 0
    expect(togglingReaction(hearted, "HEART", false)[1]).toEqual({
      content: "HEART",
      count: 1,
      viewerHasReacted: false,
    });
    expect(togglingReaction(withThumbsUp, "THUMBS_UP", false)).toEqual(start);
  });

  it("updates inline comments inside review activity alongside review threads", () => {
    const updated = withToggle(pull, { type: "react", subjectId: "PRRC_1", content: "ROCKET", reacted: true });
    expect(updated.threads[0].comments[0].reactions).toEqual([
      { content: "ROCKET", count: 1, viewerHasReacted: true },
    ]);
    const review = updated.activity[1];
    expect(review.kind.type === "review" && review.kind.inline[0].comment.reactions).toEqual([
      { content: "ROCKET", count: 1, viewerHasReacted: true },
    ]);
  });

  it("parses valid reaction actions and rejects invalid content", () => {
    expect(parseAction({ type: "react", subjectId: "PR_1", content: "ROCKET", reacted: true })).toEqual({
      type: "react",
      subjectId: "PR_1",
      content: "ROCKET",
      reacted: true,
    });
    expect(parseAction({ type: "react", subjectId: "PR_1", content: "FIRE", reacted: true })).toBeNull();
    expect(parseAction({ type: "react", subjectId: "  ", content: "ROCKET", reacted: true })).toBeNull();
    expect(affects({ type: "react", subjectId: "PR_1", content: "ROCKET", reacted: true })).toEqual([]);
  });

  it("parses valid update-comment actions and rejects invalid kinds or empty bodies", () => {
    expect(
      parseAction({ type: "update-comment", commentId: "PRRC_1", kind: "review-comment", body: "Updated" }),
    ).toEqual({
      type: "update-comment",
      commentId: "PRRC_1",
      kind: "review-comment",
      body: "Updated",
    });
    expect(
      parseAction({ type: "update-comment", commentId: "IC_1", kind: "issue-comment", body: "Updated" }),
    ).toEqual({
      type: "update-comment",
      commentId: "IC_1",
      kind: "issue-comment",
      body: "Updated",
    });
    expect(parseAction({ type: "update-comment", commentId: "PRR_1", kind: "review", body: "Updated" })).toEqual({
      type: "update-comment",
      commentId: "PRR_1",
      kind: "review",
      body: "Updated",
    });
    expect(parseAction({ type: "update-comment", commentId: "PRRC_1", kind: "unknown", body: "Updated" })).toBeNull();
    expect(parseAction({ type: "update-comment", commentId: "PRRC_1", kind: "review-comment", body: "   " })).toBeNull();
    expect(parseAction({ type: "update-comment", commentId: "  ", kind: "review-comment", body: "Updated" })).toBeNull();
    expect(affects({ type: "update-comment", commentId: "PRRC_1", kind: "review-comment", body: "Updated" })).toEqual([
      "pull",
    ]);
  });

  it("parses valid delete-comment actions with optional kind", () => {
    expect(parseAction({ type: "delete-comment", commentId: "PRRC_1" })).toEqual({
      type: "delete-comment",
      commentId: "PRRC_1",
    });
    expect(parseAction({ type: "delete-comment", commentId: "IC_1", kind: "issue-comment" })).toEqual({
      type: "delete-comment",
      commentId: "IC_1",
      kind: "issue-comment",
    });
    expect(parseAction({ type: "delete-comment", commentId: "  " })).toBeNull();
    expect(parseAction({ type: "delete-comment", commentId: "IC_1", kind: "unknown" })).toBeNull();
    expect(affects({ type: "delete-comment", commentId: "IC_1", kind: "issue-comment" })).toEqual(["pull"]);
  });

  it("formats reactor tooltips and updates viewer login optimistically", () => {
    expect(formatReactionTooltip({ content: "THUMBS_UP", count: 2, viewerHasReacted: false })).toBe("Thumbs up (2)");
    expect(formatReactionTooltip({ content: "THUMBS_UP", count: 1, viewerHasReacted: false, users: ["alice"] })).toBe(
      "alice",
    );
    expect(
      formatReactionTooltip({ content: "THUMBS_UP", count: 2, viewerHasReacted: false, users: ["alice", "bob"] }),
    ).toBe("alice and bob");
    expect(
      formatReactionTooltip({
        content: "THUMBS_UP",
        count: 3,
        viewerHasReacted: false,
        users: ["alice", "bob", "carol"],
      }),
    ).toBe("alice, bob, and carol");
    expect(
      formatReactionTooltip({ content: "THUMBS_UP", count: 5, viewerHasReacted: false, users: ["alice", "bob"] }),
    ).toBe("alice, bob, and 3 more");

    const added = togglingReaction(
      [{ content: "HEART", count: 1, viewerHasReacted: false, users: ["alice"] }],
      "HEART",
      true,
      "ethan",
    );
    expect(added[0].users).toEqual(["alice", "ethan"]);
    expect(togglingReaction(added, "HEART", false, "ethan")[0].users).toEqual(["alice"]);
  });
});
