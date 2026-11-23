import { describe, expect, it } from "vitest";

import { completeEntry, matchSuggestions, suggestionRepos, typedEntry } from "./suggestions";

describe("typedEntry", () => {
  it("is what follows the last comma", () => {
    expect(typedEntry("alice, bo")).toBe("bo");
    expect(typedEntry("ali")).toBe("ali");
    expect(typedEntry("alice, ")).toBe("");
  });
});

describe("completeEntry", () => {
  it("replaces the entry being typed and leaves room for the next", () => {
    expect(completeEntry("alice, bo", "bob")).toBe("alice, bob, ");
    expect(completeEntry("bo", "bob")).toBe("bob, ");
    expect(completeEntry("", "bob")).toBe("bob, ");
  });
});

describe("matchSuggestions", () => {
  const repos = ["acme/web", "acme/api", "other/acme-tools", "acme/webhooks"];

  it("puts candidates starting with the entry first, including by repository name", () => {
    expect(matchSuggestions(repos, "web")).toEqual(["acme/web", "acme/webhooks"]);
    expect(matchSuggestions(repos, "tools")).toEqual(["other/acme-tools"]);
    expect(matchSuggestions(repos, "api")).toEqual(["acme/api"]);
    expect(matchSuggestions(["acme/web", "x/y-acme"], "acme")).toEqual(["acme/web", "x/y-acme"]);
  });

  it("leaves out entries already listed and the exact entry typed", () => {
    expect(matchSuggestions(repos, "acme/web, acme/")).toEqual(["acme/api", "acme/webhooks"]);
    expect(matchSuggestions(["bob", "bobby"], "bob")).toEqual(["bobby"]);
  });

  it("ignores case, duplicates and a leading @", () => {
    expect(matchSuggestions(["Alice", "alice", "malice"], "@AL")).toEqual(["Alice", "malice"]);
  });

  it("offers everything when nothing is typed yet, up to the limit", () => {
    expect(matchSuggestions(repos, "", 2)).toEqual(["acme/web", "acme/api"]);
  });
});

describe("suggestionRepos", () => {
  it("prefers the repositories listed", () => {
    expect(suggestionRepos(["a/b"], ["c/d", "c/d"])).toEqual(["a/b"]);
  });

  it("otherwise ranks those seen by how often", () => {
    expect(suggestionRepos([], ["a/b", "c/d", "c/d", "e/f"], 2)).toEqual(["c/d", "a/b"]);
  });
});
