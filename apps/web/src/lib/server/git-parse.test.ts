import { execFileSync } from "node:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";

import { afterAll, beforeAll, describe, expect, it } from "vitest";

import {
  countLines,
  githubRepoOf,
  isSafePath,
  parseLog,
  parseNumstat,
  parseStatus,
  splitPatch,
  stagedState,
} from "./git-parse";

describe("parsing what git says about a checkout", () => {
  let root: string;
  const git = (...args: string[]) =>
    execFileSync("git", ["-c", "core.quotepath=off", ...args], { cwd: root, encoding: "utf8" });
  const write = (file: string, text: string | Buffer) => writeFileSync(path.join(root, file), text);

  beforeAll(() => {
    root = mkdtempSync(path.join(tmpdir(), "review-ninja-git-"));
    git("init", "--quiet", "--initial-branch=main");
    git("config", "user.email", "test@example.com");
    git("config", "user.name", "Test");
    write("kept.txt", "one\ntwo\nthree\n");
    write("gone.txt", "bye\n");
    write("moved.txt", "a\nb\nc\nd\ne\nf\n");
    write("image.bin", Buffer.from([0, 1, 2, 3]));
    git("add", ".");
    git("commit", "--quiet", "-m", "start");

    write("kept.txt", "one\n2\nthree\nfour\n");
    git("rm", "--quiet", "gone.txt");
    git("mv", "moved.txt", "renamed.txt");
    write("image.bin", Buffer.from([0, 1, 2, 4]));
    write("with space.txt", "new\n");
    git("add", "kept.txt", "image.bin");
    // Partly staged: changed again after staging.
    write("kept.txt", "one\n2\nthree\nfour\nfive\n");
  });

  afterAll(() => rmSync(root, { recursive: true, force: true }));

  it("reads what is staged and what is not", () => {
    const entries = parseStatus(git("status", "--porcelain=v1", "-z", "--untracked-files=all"));
    const byPath = new Map(entries.map((entry) => [entry.path, entry]));
    expect(byPath.get("kept.txt")).toMatchObject({ index: "M", worktree: "M" });
    expect(byPath.get("renamed.txt")).toMatchObject({ index: "R", worktree: " " });
    expect(byPath.has("moved.txt")).toBe(false);
    expect(byPath.get("with space.txt")).toMatchObject({ index: "?", worktree: "?" });
    expect(stagedState(byPath.get("kept.txt"))).toBe("DISMISSED");
    expect(stagedState(byPath.get("renamed.txt"))).toBe("VIEWED");
    expect(stagedState(byPath.get("with space.txt"))).toBe("UNVIEWED");
  });

  it("matches each file's counts with its hunks", () => {
    const diff = ["diff", "--no-color", "--no-ext-diff", "--find-renames", "HEAD"];
    const counts = parseNumstat(git(...diff, "--numstat", "-z"));
    const sections = splitPatch(git(...diff));
    expect(sections).toHaveLength(counts.length);
    const files = counts.map((count, index) => ({ ...count, ...sections[index] }));
    const byPath = new Map(files.map((file) => [file.path, file]));

    expect(byPath.get("kept.txt")).toMatchObject({ status: "modified", additions: 3, deletions: 1 });
    expect(byPath.get("kept.txt")?.patch).toBe(
      ["@@ -1,3 +1,5 @@", " one", "-two", "+2", " three", "+four", "+five"].join("\n"),
    );
    expect(byPath.get("gone.txt")).toMatchObject({ status: "removed", deletions: 1, patch: "@@ -1 +0,0 @@\n-bye" });
    expect(byPath.get("renamed.txt")).toMatchObject({
      status: "renamed",
      previousPath: "moved.txt",
      additions: 0,
      deletions: 0,
      patch: null,
    });
    expect(byPath.get("image.bin")).toMatchObject({ status: "modified", additions: 0, patch: null });
  });
});

describe("splitPatch", () => {
  it("keeps a changed line that begins like a file header", () => {
    const output = [
      "diff --git a/x b/x",
      "index 1..2 100644",
      "--- a/x",
      "+++ b/x",
      "@@ -1 +1 @@",
      "-diff --git a/y b/y",
      "+same",
      "",
    ].join("\n");
    // Lines of a hunk always start with a space, a sign or a backslash, so a header can't hide in one.
    expect(splitPatch(output)).toEqual([{ status: "modified", patch: "@@ -1 +1 @@\n-diff --git a/y b/y\n+same" }]);
  });

  it("gives files with conflicts no hunks to read", () => {
    expect(splitPatch("diff --cc x\nindex 1,2..3\n@@@ -1,1 -1,1 +1,1 @@@\n- a\n -b\n++c\n")).toEqual([
      { status: "modified", patch: null },
    ]);
  });
});

describe("parseLog", () => {
  it("reads commits oldest first, keeping a merge's first parent", () => {
    const output = [
      "b2\0a1 c3\0Merge c\0Ada\x002026-01-02T00:00:00Z\x1e",
      "\na1\0\0start\0Ada\x002026-01-01T00:00:00Z\x1e",
      "\n",
    ].join("");
    expect(parseLog(output)).toEqual([
      expect.objectContaining({
        oid: "a1",
        headline: "start",
        parentOid: null,
        author: { login: "Ada", avatarUrl: null },
      }),
      expect.objectContaining({ oid: "b2", headline: "Merge c", parentOid: "a1", at: "2026-01-02T00:00:00Z" }),
    ]);
  });
});

describe("githubRepoOf", () => {
  it("reads the repository from a remote's URL", () => {
    expect(githubRepoOf("git@github.com:Regbase/regbase-research.git")).toBe("regbase/regbase-research");
    expect(githubRepoOf("https://github.com/octo/app")).toBe("octo/app");
    expect(githubRepoOf("ssh://git@github.com/octo/app.git/")).toBe("octo/app");
    expect(githubRepoOf("https://gitlab.com/octo/app.git")).toBeNull();
  });
});

describe("countLines", () => {
  it("counts a last line with or without its newline", () => {
    expect(countLines("")).toBe(0);
    expect(countLines("a")).toBe(1);
    expect(countLines("a\n")).toBe(1);
    expect(countLines("a\nb")).toBe(2);
  });
});

describe("isSafePath", () => {
  it("allows only paths inside the checkout", () => {
    expect(isSafePath("src/app.ts")).toBe(true);
    expect(isSafePath("with space.txt")).toBe(true);
    expect(isSafePath("../outside")).toBe(false);
    expect(isSafePath("a/../../b")).toBe(false);
    expect(isSafePath("/etc/passwd")).toBe(false);
    expect(isSafePath("C:\\x")).toBe(false);
    expect(isSafePath("")).toBe(false);
  });
});
