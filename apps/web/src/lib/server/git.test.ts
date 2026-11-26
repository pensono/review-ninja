import { execFileSync } from "node:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";

import { afterAll, beforeAll, describe, expect, it, vi } from "vitest";

vi.mock("server-only", () => ({}));

const { sessionChanges } = await import("./git");

describe("sessionChanges", () => {
  let root: string;
  const oids: Record<string, string> = {};
  const git = (...args: string[]) => execFileSync("git", args, { cwd: root, encoding: "utf8" }).trim();
  const write = (file: string, text: string) => writeFileSync(path.join(root, file), text);
  const paths = async (shown: Parameters<typeof sessionChanges>[1]) =>
    (await sessionChanges(root, shown)).files.map((file) => file.path).sort();

  beforeAll(() => {
    root = mkdtempSync(path.join(tmpdir(), "review-ninja-session-"));
    git("init", "--quiet", "--initial-branch=main");
    git("config", "user.email", "test@example.com");
    git("config", "user.name", "Test");
    write("a.txt", "a\n");
    git("add", ".");
    git("commit", "--quiet", "-m", "start");
    oids.start = git("rev-parse", "HEAD");
    git("switch", "--quiet", "-c", "feature");
    write("a.txt", "a\none\n");
    git("commit", "--quiet", "-am", "one");
    oids.one = git("rev-parse", "HEAD");
    write("b.txt", "b\n");
    git("add", "b.txt");
    git("commit", "--quiet", "-m", "two");
    oids.two = git("rev-parse", "HEAD");

    write("b.txt", "b\nstaged\n");
    git("add", "b.txt");
    write("a.txt", "a\none\nunstaged\n");
    write("c.txt", "new\n");
  });

  afterAll(() => rmSync(root, { recursive: true, force: true }));

  it("lists the branch's commits, then what is staged and what is not", async () => {
    const changes = await sessionChanges(root, { preset: "all" });
    expect(changes.baseOid).toBe(oids.start);
    expect(changes.commits.map((commit) => commit.headline)).toEqual([
      "one",
      "two",
      "Staged changes",
      "Unstaged changes",
    ]);
    expect(changes.commits[0]).toMatchObject({ oid: oids.one, parentOid: oids.start, author: { login: "Test" } });
    expect(changes.commits[2]).toMatchObject({ oid: "index", parentOid: oids.two });
    expect(changes.commitCount).toBe(4);
    expect(changes).toMatchObject({ base: { oid: oids.start }, head: "worktree" });
    expect(changes.files.map((file) => file.path).sort()).toEqual(["a.txt", "b.txt", "c.txt"]);
  });

  it("shows what is not committed, staged or not", async () => {
    const changes = await sessionChanges(root, { preset: "uncommitted" });
    expect(changes).toMatchObject({ base: { oid: oids.two }, head: "worktree" });
    expect(changes.files.map((file) => [file.path, file.viewed])).toEqual([
      ["a.txt", "UNVIEWED"],
      ["b.txt", "VIEWED"],
      ["c.txt", "UNVIEWED"],
    ]);
    expect(await paths({ from: "worktree", to: "worktree" })).toEqual(["a.txt", "c.txt"]);
  });

  it("shows a run of commits, which may end with what is staged", async () => {
    const two = await sessionChanges(root, { from: oids.two, to: oids.two });
    expect(two).toMatchObject({ base: { oid: oids.one }, head: { oid: oids.two } });
    expect(two.files.map((file) => file.path)).toEqual(["b.txt"]);
    expect(await paths({ from: "index", to: "index" })).toEqual(["b.txt"]);
    expect(await paths({ from: oids.one, to: "index" })).toEqual(["a.txt", "b.txt"]);
    expect(await paths({ from: oids.one.slice(0, 7), to: oids.one })).toEqual(["a.txt"]);
  });

  it("refuses a run that ends before it starts or names no commit", async () => {
    await expect(sessionChanges(root, { from: "worktree", to: "index" })).rejects.toThrow("ends before it starts");
    await expect(sessionChanges(root, { from: "index", to: oids.two })).rejects.toThrow("ends before it starts");
    await expect(sessionChanges(root, { from: "--output=x", to: oids.two })).rejects.toThrow("names no commit");
  });
});
