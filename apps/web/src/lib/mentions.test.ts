import { describe, expect, it } from "vitest";

import {
  activeMention,
  applyMention,
  mentionHandle,
  mergeMentionCandidates,
  rankMentionCandidates,
  type MentionCandidate,
} from "./mentions";

describe("activeMention", () => {
  it("detects mentions at start, whitespace, and punctuation boundaries", () => {
    expect(activeMention("@", 1)).toEqual({ start: 0, end: 1, query: "" });
    expect(activeMention("cc @ali", 7)).toEqual({ start: 3, end: 7, query: "ali" });
    expect(activeMention("(@acme/front", 12)).toEqual({ start: 1, end: 12, query: "acme/front" });
    expect(activeMention("line1\n@bob", 10)).toEqual({ start: 6, end: 10, query: "bob" });
  });

  it("ignores emails, backticks, spaces, and extra slashes", () => {
    expect(activeMention("foo@bar", 7)).toBeNull();
    expect(activeMention("`@alice", 7)).toBeNull();
    expect(activeMention("@alice ", 7)).toBeNull();
    expect(activeMention("@a/b/c", 6)).toBeNull();
  });
});

describe("applyMention", () => {
  it("inserts @handle with a trailing space unless whitespace already follows", () => {
    expect(applyMention("hi @al", { start: 3, end: 6, query: "al" }, "alice")).toEqual({
      text: "hi @alice ",
      cursor: 10,
    });
    expect(applyMention("hi @al there", { start: 3, end: 6, query: "al" }, "alice")).toEqual({
      text: "hi @alice there",
      cursor: 10,
    });
  });
});

describe("mergeMentionCandidates & rankMentionCandidates", () => {
  it("merges metadata, drops bots, and ranks participants ahead of other matches", () => {
    const participants: MentionCandidate[] = [
      { login: "alice", name: null, avatarUrl: null, isTeam: false, isParticipant: true, suggested: false },
      { login: "bob", name: null, avatarUrl: null, isTeam: false, isParticipant: true, suggested: false },
    ];
    const merged = mergeMentionCandidates(participants, [
      { login: "alex", name: "Alex Mercer", avatarUrl: null, group: "org" },
      { login: "alice", name: "Alice Chen", avatarUrl: "https://example.com/a.png", group: "org" },
      { login: "frontend", name: "Frontend Team", avatarUrl: null, isTeam: true, group: "org" },
      { login: "dependabot[bot]", name: null, avatarUrl: null, group: "participant" },
    ]);

    expect(merged.map((c) => c.login)).toEqual(["alice", "bob", "alex", "frontend"]);
    expect(merged[0].name).toBe("Alice Chen");
    expect(merged[0].isParticipant).toBe(true);

    expect(rankMentionCandidates(merged, "", "acme").map((c) => c.login)).toEqual([
      "alice",
      "bob",
      "alex",
      "frontend",
    ]);
    expect(rankMentionCandidates(merged, "al", "acme")[0]?.login).toBe("alice");

    const teamMatches = rankMentionCandidates(merged, "acme/fr", "acme");
    expect(teamMatches[0]?.login).toBe("frontend");
    expect(mentionHandle(teamMatches[0], "acme")).toBe("acme/frontend");
  });
});
