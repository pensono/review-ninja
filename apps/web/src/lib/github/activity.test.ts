import { describe, expect, it } from "vitest";

import {
  buildActivity,
  collapsedByDefault,
  hiddenReason,
  type TimelineCommit,
  withoutStatusReports,
} from "./activity";
import type { ActivityEntry } from "./types";

const ann = { login: "ann", avatarUrl: null };
const bob = { login: "bob", avatarUrl: null };

const comment = (id: string, at: string, options: Partial<ActivityEntry> = {}): ActivityEntry => ({
  id,
  author: bob,
  at,
  kind: { type: "comment" },
  bodyHTML: "<p>Looks good</p>",
  automated: false,
  hiddenReason: null,
  ...options,
});

const commit = (id: string, at: string, author = ann): TimelineCommit => ({
  id,
  author,
  oid: `${id}-oid`,
  shortOid: id,
  headline: `Commit ${id}`,
  url: `https://github.com/o/r/pull/1/commits/${id}`,
  at,
});

describe("buildActivity", () => {
  it("gathers commits with nothing between them into one push", () => {
    const activity = buildActivity(
      [comment("c1", "2026-01-01T12:00:00Z")],
      [
        commit("a", "2026-01-01T10:00:00Z"),
        commit("b", "2026-01-01T11:00:00Z"),
        commit("d", "2026-01-01T13:00:00Z"),
      ],
    );
    expect(activity.map((entry) => entry.id)).toEqual(["a", "c1", "d"]);
    expect(activity[0].kind).toMatchObject({ type: "push", commits: [{ shortOid: "a" }, { shortOid: "b" }] });
    expect(activity[0].at).toBe("2026-01-01T11:00:00Z");
    expect(activity[2].kind).toMatchObject({ type: "push", commits: [{ shortOid: "d" }] });
  });

  it("starts a new push when the author changes", () => {
    const activity = buildActivity([], [commit("a", "2026-01-01T10:00:00Z"), commit("b", "2026-01-01T11:00:00Z", bob)]);
    expect(activity.map((entry) => entry.author?.login)).toEqual(["ann", "bob"]);
  });

  it("orders commits written before a comment ahead of it", () => {
    const activity = buildActivity([comment("c1", "2026-01-02T00:00:00Z")], [commit("a", "2026-01-01T00:00:00Z")]);
    expect(activity.map((entry) => entry.id)).toEqual(["a", "c1"]);
  });

  it("groups consecutive body-less inline reviews by one author", () => {
    const inlineReview = (
      id: string,
      at: string,
      extra: { state?: "COMMENTED" | "APPROVED"; bodyHTML?: string } = {},
    ): ActivityEntry => ({
      id,
      author: bob,
      at,
      kind: {
        type: "review",
        state: extra.state ?? "COMMENTED",
        inlineComments: 1,
        inline: [
          {
            threadId: `t-${id}`,
            path: "a.ts",
            line: 1,
            replyTo: "codex",
            comment: {
              id: `c-${id}`,
              author: { login: "bob", avatarUrl: "" },
              bodyHTML: "<p>fixed</p>",
              createdAt: at,
              url: "",
              isPending: false,
              viewerCanDelete: false,
            },
            isResolved: true,
            isOutdated: false,
          },
        ],
      },
      bodyHTML: extra.bodyHTML ?? "",
      automated: false,
      hiddenReason: null,
    });
    const activity = buildActivity(
      [
        inlineReview("r1", "2026-01-01T10:00:00Z"),
        inlineReview("r2", "2026-01-01T11:00:00Z"),
        inlineReview("r3", "2026-01-01T13:00:00Z"),
        inlineReview("r4", "2026-01-01T14:00:00Z", { bodyHTML: "<p>Summary</p>" }),
        inlineReview("r5", "2026-01-01T15:00:00Z", { state: "APPROVED" }),
      ],
      [commit("p1", "2026-01-01T12:00:00Z")],
    );
    expect(activity.map((entry) => entry.id)).toEqual(["r1", "p1", "r3", "r4", "r5"]);
    expect(activity[0].kind).toMatchObject({ type: "review", inlineComments: 2 });
    if (activity[0].kind.type === "review") {
      expect(activity[0].kind.inline.map((item) => item.comment.id)).toEqual(["c-r1", "c-r2"]);
    }
  });
});

describe("withoutStatusReports", () => {
  it("leaves out summarized posts unless they are reviews with inline comments", () => {
    const at = "2026-01-01T12:00:00Z";
    const review = (id: string, inlineComments: number) =>
      comment(id, at, { kind: { type: "review", state: "COMMENTED", inlineComments, inline: [] } });
    const entries = [comment("status", at), review("receipt", 0), review("findings", 2), comment("person", at)];
    const kept = withoutStatusReports(entries, new Set(["status", "receipt", "findings"]));
    expect(kept.map((entry) => entry.id)).toEqual(["findings", "person"]);
  });
});

describe("collapsedByDefault", () => {
  it("collapses pushes, automated posts and hidden posts but not people's posts", () => {
    const [push] = buildActivity([], [commit("a", "2026-01-01T00:00:00Z")]);
    expect(collapsedByDefault(push)).toBe(true);
    expect(collapsedByDefault(comment("c", "2026-01-01T00:00:00Z", { automated: true }))).toBe(true);
    expect(collapsedByDefault(comment("c", "2026-01-01T00:00:00Z", { hiddenReason: "outdated" }))).toBe(true);
    expect(collapsedByDefault(comment("c", "2026-01-01T00:00:00Z"))).toBe(false);
  });
});

describe("hiddenReason", () => {
  it("puts GitHub's reason in words", () => {
    expect(hiddenReason(true, "OFF_TOPIC")).toBe("off topic");
    expect(hiddenReason(true, "outdated")).toBe("outdated");
    expect(hiddenReason(true, null)).toBe("");
    expect(hiddenReason(false, "OUTDATED")).toBeNull();
  });
});
