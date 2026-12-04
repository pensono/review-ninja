import { execFileSync } from "node:child_process";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";

import { afterAll, beforeAll, describe, expect, it, vi } from "vitest";

import { InvalidPattern } from "@/lib/search";
import type { CursorTurn } from "@/lib/sessions";

vi.mock("server-only", () => ({}));

const { searchCheckout, sessionChanges, unpushedTurnsStart } = await import("./git");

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

describe("searchCheckout", () => {
  let root: string;
  const git = (...args: string[]) => execFileSync("git", args, { cwd: root, encoding: "utf8" }).trim();
  const write = (file: string, data: string | Buffer) => {
    const full = path.join(root, file);
    mkdirSync(path.dirname(full), { recursive: true });
    writeFileSync(full, data);
  };

  beforeAll(() => {
    root = mkdtempSync(path.join(tmpdir(), "review-ninja-search-"));
    git("init", "--quiet", "--initial-branch=main");
    git("config", "user.email", "test@example.com");
    git("config", "user.name", "Test");
    write(".gitignore", "ignored/\n*.log\n");
    write("src/alpha.ts", "export function greet(name: string) {\n  const flag = '--flag';\n  return a.foo + name;\n}\n");
    write("ignored/secret.ts", "export function greet() {}\n");
    write("notes.log", "greet\n");
    write("bin.dat", Buffer.from([0x00, 0x01, 0x67, 0x72, 0x65, 0x65, 0x74]));
    git("add", ".");
    git("commit", "--quiet", "-m", "initial");
    write("src/beta.ts", "const greeting = greet('world');\n");
  });

  afterAll(() => rmSync(root, { recursive: true, force: true }));

  it("searches tracked and untracked files while skipping gitignored and binary files", async () => {
    const basic = await searchCheckout(
      root,
      { text: "greet", matchCase: false, wholeWord: false, regex: false },
      { context: 1 },
    );
    expect(basic.files.map((file) => file.path)).toEqual(["src/alpha.ts", "src/beta.ts"]);
    expect(basic.matchCount).toBe(3);

    const word = await searchCheckout(
      root,
      { text: "greet", matchCase: false, wholeWord: true, regex: false },
      { context: 0 },
    );
    expect(word.matchCount).toBe(2);

    const dotted = await searchCheckout(
      root,
      { text: ".foo", matchCase: false, wholeWord: true, regex: false },
      { context: 0 },
    );
    expect(dotted.files.map((file) => file.path)).toEqual(["src/alpha.ts"]);
    expect(dotted.matchCount).toBe(1);

    const dashes = await searchCheckout(
      root,
      { text: "--flag", matchCase: false, wholeWord: false, regex: false },
      { context: 0 },
    );
    expect(dashes.files.map((file) => file.path)).toEqual(["src/alpha.ts"]);

    const lookbehind = await searchCheckout(
      root,
      { text: "(?<=a\\.)foo", matchCase: false, wholeWord: false, regex: true },
      { context: 0 },
    );
    expect(lookbehind.files.map((file) => file.path)).toEqual(["src/alpha.ts"]);

    await expect(
      searchCheckout(root, { text: "(unclosed", matchCase: false, wholeWord: false, regex: true }, { context: 0 }),
    ).rejects.toBeInstanceOf(InvalidPattern);
  });
});

describe("sessionChanges unpushed and uncommitted counts", () => {
  it("reports unpushed commits and staged/unstaged file counts", async () => {
    const bare = mkdtempSync(path.join(tmpdir(), "review-ninja-remote-"));
    const repo = mkdtempSync(path.join(tmpdir(), "review-ninja-local-"));
    const run = (cwd: string, ...args: string[]) => execFileSync("git", args, { cwd, stdio: "ignore" });
    const put = (file: string, content: string) => writeFileSync(path.join(repo, file), content);

    try {
      run(bare, "init", "--bare", "--quiet");
      run(repo, "init", "--quiet", "--initial-branch=main");
      run(repo, "config", "user.email", "test@example.com");
      run(repo, "config", "user.name", "Test");
      run(repo, "remote", "add", "origin", bare);
      put("base.txt", "base\n");
      run(repo, "add", ".");
      run(repo, "commit", "--quiet", "-m", "Base commit");
      run(repo, "push", "--quiet", "-u", "origin", "main");

      run(repo, "checkout", "--quiet", "-b", "feature");
      put("a.txt", "one\n");
      run(repo, "add", "a.txt");
      run(repo, "commit", "--quiet", "-m", "First commit");

      let changes = await sessionChanges(repo, { preset: "all" });
      expect(changes.unpushedFrom).toBe(0);
      expect(changes.uncommittedCount).toBe(0);
      expect(changes.stagedCount).toBe(0);
      expect(changes.unstagedCount).toBe(0);

      run(repo, "push", "--quiet", "-u", "origin", "feature");
      put("b.txt", "two\n");
      run(repo, "add", "b.txt");
      run(repo, "commit", "--quiet", "-m", "Second unpushed commit");

      put("staged.txt", "staged\n");
      run(repo, "add", "staged.txt");
      put("unstaged.txt", "unstaged\n");
      put("both.txt", "v1\n");
      run(repo, "add", "both.txt");
      put("both.txt", "v2\n");

      changes = await sessionChanges(repo, { preset: "all" });
      expect(changes.unpushedFrom).toBe(1);
      expect(changes.stagedCount).toBe(2);
      expect(changes.unstagedCount).toBe(2);
      expect(changes.uncommittedCount).toBe(3);
      const localByPath = new Map(changes.files.map((file) => [file.path, file.local]));
      expect(localByPath.get("a.txt")).toBeNull();
      expect(localByPath.get("b.txt")).toBe("unpushed");
      expect(localByPath.get("staged.txt")).toBe("uncommitted");
      expect(localByPath.get("unstaged.txt")).toBe("uncommitted");
      expect(localByPath.get("both.txt")).toBe("uncommitted");

      const firstOid = changes.commits[0].oid;
      run(repo, "push", "--quiet", "origin", "feature");
      changes = await sessionChanges(repo, { preset: "all" });
      expect(changes.unpushedFrom).toBeNull();
      const afterPush = new Map(changes.files.map((file) => [file.path, file.local]));
      expect(afterPush.get("a.txt")).toBeNull();
      expect(afterPush.get("b.txt")).toBeNull();
      expect(afterPush.get("staged.txt")).toBe("uncommitted");
      expect(afterPush.get("unstaged.txt")).toBe("uncommitted");
      expect(afterPush.get("both.txt")).toBe("uncommitted");

      // Passing an explicit pushedHead overrides upstream (e.g. GitHub's PR headOid).
      const withExplicitPushed = await sessionChanges(repo, { preset: "all" }, firstOid);
      const explicitLocal = new Map(withExplicitPushed.files.map((file) => [file.path, file.local]));
      expect(withExplicitPushed.unpushedFrom).toBe(1);
      expect(explicitLocal.get("a.txt")).toBeNull();
      expect(explicitLocal.get("b.txt")).toBe("unpushed");
      expect(explicitLocal.get("staged.txt")).toBe("uncommitted");
    } finally {
      rmSync(bare, { recursive: true, force: true });
      rmSync(repo, { recursive: true, force: true });
    }
  });
});

describe("unpushedTurnsStart", () => {
  it("splits turns by pushed commit timestamp and short-circuits clean trees", async () => {
    const repo = mkdtempSync(path.join(tmpdir(), "review-ninja-turns-"));
    const run = (args: string[], env?: Record<string, string>) =>
      execFileSync("git", args, {
        cwd: repo,
        encoding: "utf8",
        env: env ? { ...process.env, ...env } : process.env,
      }).trim();

    try {
      run(["init", "--quiet", "--initial-branch=main"]);
      run(["config", "user.email", "test@example.com"]);
      run(["config", "user.name", "Test"]);
      writeFileSync(path.join(repo, "a.txt"), "v1\n");
      run(["add", "."]);
      run(["commit", "--quiet", "-m", "pushed commit"], {
        GIT_AUTHOR_DATE: "2026-12-03T10:05:00Z",
        GIT_COMMITTER_DATE: "2026-12-03T10:05:00Z",
      });
      const pushedOid = run(["rev-parse", "HEAD"]);

      const turns: CursorTurn[] = [
        {
          id: "t1",
          number: 1,
          headline: "Before push",
          at: "2026-12-03T10:00:00.000Z",
          startCheckpointId: "cp1",
          endCheckpointId: "cp2",
          changedFiles: 1,
        },
        {
          id: "t2",
          number: 2,
          headline: "Same second as push",
          at: "2026-12-03T10:05:00.500Z",
          startCheckpointId: "cp2",
          endCheckpointId: "cp3",
          changedFiles: 1,
        },
        {
          id: "t3",
          number: 3,
          headline: "After push",
          at: "2026-12-03T10:06:00.000Z",
          startCheckpointId: "cp3",
          endCheckpointId: null,
          changedFiles: 1,
        },
      ];

      // Never pushed -> all turns are unpushed.
      expect(await unpushedTurnsStart(repo, turns, null, false, 1)).toBe(0);
      // Clean tree matching upstream -> 0 unpushed turns.
      expect(await unpushedTurnsStart(repo, turns, pushedOid, false, 0)).toBe(3);
      // Uncommitted changes -> split strictly after pushed commit second.
      expect(await unpushedTurnsStart(repo, turns, pushedOid, false, 1)).toBe(2);
      // Unpushed commits -> split strictly after pushed commit second.
      expect(await unpushedTurnsStart(repo, turns, pushedOid, true, 0)).toBe(2);
      // All turns before pushed commit -> 0 unpushed turns.
      expect(await unpushedTurnsStart(repo, turns.slice(0, 2), pushedOid, false, 1)).toBe(2);
    } finally {
      rmSync(repo, { recursive: true, force: true });
    }
  });
});
