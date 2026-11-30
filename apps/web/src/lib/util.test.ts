import { describe, expect, it } from "vitest";

import { nextTimeAgoChange, parsePullLink, timeAgo } from "./util";

describe("nextTimeAgoChange", () => {
  const at = "2026-11-25T12:00:00.000Z";
  const start = new Date(at).getTime();
  const after = (seconds: number) => start + seconds * 1000;

  it("is the moment the text changes, not before", () => {
    for (const seconds of [0, 5, 9.4, 30, 59.4, 61, 3599, 7200, 86400 * 3, 86400 * 29.9, 86400 * 200, 86400 * 364]) {
      const now = after(seconds);
      const next = nextTimeAgoChange(at, now);
      expect(next).toBeGreaterThan(now);
      expect(timeAgo(at, next - 1)).toBe(timeAgo(at, now));
      expect(timeAgo(at, next)).not.toBe(timeAgo(at, now));
    }
  });

  it("moves from months to a year at 365 days rather than at 13 months", () => {
    expect(nextTimeAgoChange(at, after(86400 * 361))).toBe(after(86400 * 365 - 0.5));
  });

  it("waits for a time in the future to be ten seconds old", () => {
    expect(nextTimeAgoChange(at, after(-60))).toBe(after(9.5));
  });
});

describe("parsePullLink", () => {
  it("matches direct GitHub pull request URLs", () => {
    expect(parsePullLink("https://github.com/regbase/regbase-research/pull/1429")).toEqual({
      owner: "regbase",
      repo: "regbase-research",
      number: 1429,
    });
    expect(parsePullLink("https://www.github.com/org/repo/pull/42/")).toEqual({
      owner: "org",
      repo: "repo",
      number: 42,
    });
  });

  it("ignores issues, commit sub-pages, and comment anchors", () => {
    expect(parsePullLink("https://github.com/regbase/regbase-research/issues/1429")).toBeNull();
    expect(parsePullLink("https://github.com/regbase/regbase-research/pull/1429/commits/abc123")).toBeNull();
    expect(parsePullLink("https://github.com/regbase/regbase-research/pull/1429#discussion_r123")).toBeNull();
    expect(parsePullLink("https://example.com/regbase/regbase-research/pull/1429")).toBeNull();
  });
});
