import "server-only";

import { execFile } from "node:child_process";
import { createHash } from "node:crypto";
import { accessSync, constants } from "node:fs";
import { readdir, readFile, realpath, stat } from "node:fs/promises";
import path from "node:path";

import {
  extraDefinitionSymbols,
  extractImports,
  findDefinitions,
  resolveImportPaths,
  type DefinitionResult,
  type SymbolToken,
} from "@/lib/definition";
import type { FileContent } from "@/lib/github/types";
import type { DirectoryEntry } from "@/lib/tree";
import {
  MAX_CONTEXT_LINES,
  MAX_MATCHES,
  compileQuery,
  searchText,
  type SearchableFile,
  type SearchQuery,
  type SearchResults,
} from "@/lib/search";
import {
  STAGED,
  UNSTAGED,
  isLocalChange,
  localCommits,
  type CursorTurn,
  type FileSide,
  type LocalChangeKind,
  type SessionChanges,
  type SessionFile,
  type SessionShown,
} from "@/lib/sessions";
import {
  checkpointFileContent,
  diffCheckpointFiles,
  loadCursorTurns,
} from "./cursor-checkpoints";
import {
  LOG_FORMAT,
  countLines,
  githubRepoOf,
  isBinary,
  isSafePath,
  isStaged,
  isUnstaged,
  parseLog,
  parseNumstat,
  parseStatus,
  splitPatch,
  stagedState,
  type StatusEntry,
} from "./git-parse";

export class GitError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "GitError";
  }
}

const MAX_OUTPUT = 128 * 1024 * 1024;
const MAX_TEXT_BYTES = 2 * 1024 * 1024;
/** More than a review can take in; the rest is left out. */
const MAX_FILES = 3000;
/** The tree git hashes an empty directory to, to compare with in a repository with no commits. */
const EMPTY_TREE = "4b825dc642cb6eb9a060e54bf8d69288fbee4904";

function git(cwd: string, args: string[]): Promise<Buffer> {
  return new Promise((resolve, reject) => {
    execFile(
      "git",
      ["-c", "core.quotepath=off", ...args],
      // Reading the status would otherwise refresh the index, taking its lock from under an agent at work.
      { cwd, encoding: "buffer", maxBuffer: MAX_OUTPUT, env: { ...process.env, GIT_OPTIONAL_LOCKS: "0" } },
      (error, stdout, stderr) => {
        if (error) reject(new GitError(stderr.toString("utf8").trim() || error.message));
        else resolve(stdout);
      },
    );
  });
}

async function gitText(cwd: string, args: string[]): Promise<string> {
  return (await git(cwd, args)).toString("utf8");
}

async function maybe(cwd: string, args: string[]): Promise<string | null> {
  try {
    return (await gitText(cwd, args)).trim() || null;
  } catch {
    return null;
  }
}

const rootCache = new Map<string, string>();

/** The root of the checkout a folder is in, cached across reads so reading files avoids spawning git. */
export async function checkoutRoot(folder: string, refresh = false): Promise<string> {
  try {
    await stat(folder);
  } catch {
    rootCache.delete(folder);
    throw new GitError("This session's folder no longer exists.");
  }
  if (!refresh) {
    const cached = rootCache.get(folder);
    if (cached) {
      try {
        await stat(path.join(cached, ".git"));
        return cached;
      } catch {
        rootCache.delete(folder);
      }
    }
  }
  const resolved = (await gitText(folder, ["rev-parse", "--show-toplevel"])).trim();
  if (rootCache.size > 128) rootCache.clear();
  rootCache.set(folder, resolved);
  rootCache.set(resolved, resolved);
  return resolved;
}

/** Whether a checkout has a branch out and a remote on GitHub for one of `repos`, given as "owner/repo". */
export async function isCheckoutOf(folder: string, branch: string, repos: readonly string[]): Promise<boolean> {
  const current = await maybe(folder, ["symbolic-ref", "--quiet", "--short", "HEAD"]);
  if (current !== branch) return false;
  const urls = await maybe(folder, ["config", "--get-regexp", "^remote\\..*\\.url$"]);
  return (urls ?? "").split("\n").some((line) => {
    const repo = githubRepoOf(line.slice(line.indexOf(" ") + 1));
    return repo !== null && repos.includes(repo);
  });
}

/** The branch the work is compared with, and where the work left it. */
async function branchBase(root: string): Promise<{ name: string | null; oid: string }> {
  const head = await maybe(root, ["rev-parse", "--verify", "--quiet", "HEAD^{commit}"]);
  if (!head) return { name: null, oid: EMPTY_TREE };
  const remoteHead = await maybe(root, ["symbolic-ref", "--quiet", "--short", "refs/remotes/origin/HEAD"]);
  for (const candidate of [remoteHead, "origin/main", "origin/master", "main", "master"]) {
    if (!candidate || !(await maybe(root, ["rev-parse", "--verify", "--quiet", `${candidate}^{commit}`]))) continue;
    const oid = await maybe(root, ["merge-base", "HEAD", candidate]);
    if (oid) return { name: candidate.replace(/^origin\//, ""), oid };
  }
  return { name: null, oid: head };
}

function versionOf(...parts: (string | number | null)[]): string {
  return createHash("sha1").update(parts.join("\0")).digest("hex").slice(0, 16);
}

async function fileStamp(root: string, file: string): Promise<string> {
  try {
    const info = await stat(path.join(root, file));
    return `${info.size}:${info.mtimeMs}`;
  } catch {
    return "gone";
  }
}

async function untrackedFile(root: string, file: string, entry: StatusEntry): Promise<SessionFile | null> {
  try {
    const full = path.join(root, file);
    const info = await stat(full);
    if (!info.isFile()) return null;
    let additions = 0;
    if (info.size <= MAX_TEXT_BYTES) {
      const bytes = await readFile(full);
      if (!isBinary(bytes)) additions = countLines(bytes.toString("utf8"));
    }
    return {
      path: file,
      previousPath: null,
      status: "added",
      additions,
      deletions: 0,
      patch: null,
      viewed: stagedState(entry),
      staged: false,
      version: versionOf(info.size, info.mtimeMs),
      local: "uncommitted",
    };
  } catch {
    return null;
  }
}

/** As many of a branch's commits as are listed to choose from: the latest. */
const MAX_COMMITS = 100;

/** The branch's commits since `base`, following each merge's first parent so they form one line. */
async function branchCommits(root: string, base: string, head: string | null) {
  if (!head || head === base) return { commits: [], count: 0 };
  const run = base === EMPTY_TREE ? head : `${base}..${head}`;
  const [log, count] = await Promise.all([
    gitText(root, ["log", "--first-parent", `-n${MAX_COMMITS}`, LOG_FORMAT, run, "--"]),
    gitText(root, ["rev-list", "--first-parent", "--count", run, "--"]),
  ]);
  return { commits: parseLog(log), count: Number(count.trim()) || 0 };
}

async function resolveUpstream(
  root: string,
  branch: string | null,
  pushedHead?: string | null,
): Promise<string | null> {
  return (
    (pushedHead && OID.test(pushedHead)
      ? await maybe(root, ["rev-parse", "--verify", "--quiet", `${pushedHead}^{commit}`])
      : null) ??
    (await maybe(root, ["rev-parse", "--verify", "--quiet", "@{upstream}^{commit}"])) ??
    (branch ? await maybe(root, ["rev-parse", "--verify", "--quiet", `refs/remotes/origin/${branch}^{commit}`]) : null)
  );
}

/** Where local commits not yet pushed begin in `commits`, and the pushed commit they diverge from. */
async function unpushedInfo(
  root: string,
  base: string,
  head: string | null,
  commits: readonly { oid: string }[],
  upstream: string | null,
): Promise<{ index: number; pushedBase: string } | null> {
  if (commits.length === 0 || !head) return null;
  if (!upstream) return { index: 0, pushedBase: base };
  if (upstream === head) return null;
  const shared = await maybe(root, ["merge-base", head, upstream]);
  if (!shared) return { index: 0, pushedBase: base };
  if (shared === head) return null;
  const idx = commits.findIndex((commit) => commit.oid === shared);
  if (idx !== -1) return idx + 1 < commits.length ? { index: idx + 1, pushedBase: shared } : null;
  if (shared === base) return { index: 0, pushedBase: base };
  try {
    await git(root, ["merge-base", "--is-ancestor", commits[0].oid, upstream]);
    return null;
  } catch {
    return { index: 0, pushedBase: base };
  }
}

/**
 * Index into `turns` where turns for work not yet pushed begin.
 * Returns `0` when the branch has never been pushed, or `turns.length` when everything matches `upstream`.
 */
export async function unpushedTurnsStart(
  root: string,
  turns: readonly CursorTurn[],
  upstream: string | null,
  hasUnpushedCommits: boolean,
  uncommittedCount: number,
): Promise<number> {
  if (turns.length === 0 || !upstream) return 0;
  if (!hasUnpushedCommits && uncommittedCount === 0) return turns.length;
  const rawEpoch = await maybe(root, ["show", "-s", "--format=%ct", upstream]);
  const pushedEpoch = rawEpoch !== null ? Number.parseInt(rawEpoch, 10) : Number.NaN;
  if (Number.isNaN(pushedEpoch)) return 0;
  const index = turns.findIndex((turn) => {
    const ms = Date.parse(turn.at);
    return !Number.isNaN(ms) && Math.floor(ms / 1000) > pushedEpoch;
  });
  return index === -1 ? turns.length : index;
}

/** Paths touched by unpushed commits included in `comparedHead`. */
async function unpushedPaths(
  root: string,
  head: string | null,
  commits: readonly { oid: string }[],
  unpushed: { index: number; pushedBase: string } | null,
  comparedHead: FileSide,
): Promise<ReadonlySet<string>> {
  if (!unpushed || !head) return new Set();
  let end: string;
  if (comparedHead === UNSTAGED || comparedHead === STAGED || "checkpoint" in comparedHead) {
    end = head;
  } else {
    const included = commits.slice(unpushed.index).some((commit) => commit.oid === comparedHead.oid);
    if (!included) return new Set();
    end = comparedHead.oid;
  }
  if (unpushed.pushedBase === end) return new Set();
  try {
    const output = await gitText(root, ["diff", "--name-only", "-z", "--find-renames", unpushed.pushedBase, end]);
    return new Set(output.split("\0").filter(Boolean));
  } catch {
    return new Set();
  }
}

const OID = /^[0-9a-f]{7,64}$/;
const rank = (point: string) => (point === UNSTAGED ? 2 : point === STAGED ? 1 : 0);

/** What the changes are between, and the `git diff` arguments that compare them. */
async function sides(
  root: string,
  shown: SessionShown,
  branchStart: string,
  head: string | null,
): Promise<{ base: FileSide; head: FileSide; args: string[] }> {
  let from: FileSide;
  let to: FileSide;
  if ("turnFrom" in shown) {
    throw new GitError("Turn diffs use Grok Build checkpoints rather than git.");
  }
  if ("preset" in shown) {
    from = { oid: shown.preset === "all" ? branchStart : (head ?? EMPTY_TREE) };
    to = UNSTAGED;
  } else {
    for (const point of [shown.from, shown.to]) {
      if (!OID.test(point) && !isLocalChange(point)) throw new GitError(`"${point}" names no commit.`);
    }
    if (rank(shown.from) > rank(shown.to)) throw new GitError("The run of commits ends before it starts.");
    if (shown.from === UNSTAGED) from = STAGED;
    else if (shown.from === STAGED) from = { oid: head ?? EMPTY_TREE };
    else from = { oid: (await maybe(root, ["rev-parse", "--verify", "--quiet", `${shown.from}^`])) ?? EMPTY_TREE };
    to = isLocalChange(shown.to) ? shown.to : { oid: shown.to };
  }
  const name = (side: FileSide) => (typeof side === "object" ? ("oid" in side ? side.oid : "") : side);
  let args: string[];
  if (from === STAGED) args = [];
  else if (to === STAGED) args = ["--cached", name(from)];
  else if (to === UNSTAGED) args = [name(from)];
  else args = [name(from), name(to)];
  return { base: from, head: to, args };
}

/**
 * A session's changes: everything since its branch left the base branch, staged or not; everything not committed
 * yet; a run of its commits; or a run of its Cursor turns. New files git does not track
 * yet count wherever the working tree does.
 */
export async function sessionChanges(
  folder: string,
  shown: SessionShown,
  pushedHead?: string | null,
  sessionId?: string | null,
  cursorDir?: string,
): Promise<SessionChanges> {
  const root = await checkoutRoot(folder, true);
  const [branch, base, head, statusOutput] = await Promise.all([
    maybe(root, ["symbolic-ref", "--quiet", "--short", "HEAD"]),
    branchBase(root),
    maybe(root, ["rev-parse", "--verify", "--quiet", "HEAD^{commit}"]),
    gitText(root, ["status", "--porcelain=v1", "-z", "--untracked-files=all"]),
  ]);
  const branchListed = await branchCommits(root, base.oid, head);
  const status = parseStatus(statusOutput);
  const byPath = new Map(status.map((entry) => [entry.path, entry]));
  const upstream = await resolveUpstream(root, branch, pushedHead);
  const unpushed = await unpushedInfo(root, base.oid, head, branchListed.commits, upstream);
  const stagedCount = status.filter(isStaged).length;
  const unstagedCount = status.filter(isUnstaged).length;
  const uncommittedCount = status.filter((entry) => isStaged(entry) || isUnstaged(entry)).length;
  const turns = sessionId ? loadCursorTurns(sessionId, root, cursorDir) : [];
  const unpushedTurnsFrom = await unpushedTurnsStart(
    root,
    turns,
    upstream,
    unpushed !== null,
    uncommittedCount,
  );

  if ("turnFrom" in shown) {
    if (!sessionId) throw new GitError("Turn diffs are only available for a local Grok Build session.");
    const fromIndex = turns.findIndex((turn) => turn.id === shown.turnFrom);
    const toIndex = turns.findIndex((turn) => turn.id === shown.turnTo);
    if (fromIndex === -1 || toIndex === -1) {
      throw new GitError("Those turns are no longer available in this Grok Build session.");
    }
    const low = Math.min(fromIndex, toIndex);
    const high = Math.max(fromIndex, toIndex);
    const startCp = turns[low].startCheckpointId;
    const endCp = turns[high].endCheckpointId;
    const diffResult = diffCheckpointFiles(sessionId, root, startCp, endCp, byPath, cursorDir);
    return {
      folder: root,
      branch,
      baseName: base.name,
      baseOid: base.oid,
      commits: localCommits(branchListed.commits, head, EMPTY_TREE),
      commitCount: branchListed.count + 2,
      unpushedFrom: unpushed?.index ?? null,
      uncommittedCount,
      stagedCount,
      unstagedCount,
      base: { checkpoint: startCp },
      head: endCp ? { checkpoint: endCp } : "worktree",
      files: diffResult.files,
      truncated: diffResult.truncated,
      turns,
      unpushedTurnsFrom,
    };
  }

  const compared = await sides(root, shown, base.oid, head);
  const diff = ["diff", "--no-color", "--no-ext-diff", "--find-renames", ...compared.args];
  const [numstat, patches, unpushedSet] = await Promise.all([
    gitText(root, [...diff, "--numstat", "-z"]),
    gitText(root, [...diff, "--src-prefix=a/", "--dst-prefix=b/"]),
    unpushedPaths(root, head, branchListed.commits, unpushed, compared.head),
  ]);
  const counts = parseNumstat(numstat);
  const sections = splitPatch(patches);
  // Both list the files in the same order; should they ever not, each diff is worked out from the files instead.
  const matched = sections.length === counts.length;

  const tracked = await Promise.all(
    counts.slice(0, MAX_FILES).map(async (count, index): Promise<SessionFile> => {
      const section = matched ? sections[index] : null;
      const entry = byPath.get(count.path);
      const patch = section?.patch ?? null;
      const hasUncommitted =
        compared.head === UNSTAGED
          ? Boolean(entry && (isStaged(entry) || isUnstaged(entry)))
          : compared.head === STAGED
            ? Boolean(entry && isStaged(entry))
            : false;
      const local: LocalChangeKind | null = hasUncommitted
        ? "uncommitted"
        : unpushedSet.has(count.path)
          ? "unpushed"
          : null;
      return {
        path: count.path,
        previousPath: count.previousPath,
        status: section?.status ?? (count.previousPath ? "renamed" : "modified"),
        additions: count.additions,
        deletions: count.deletions,
        patch,
        viewed: stagedState(entry),
        staged: entry ? isStaged(entry) : false,
        version: versionOf(patch, count.additions, count.deletions, await fileStamp(root, count.path)),
        local,
      };
    }),
  );

  const inDiff = new Set(tracked.map((file) => file.path));
  const untracked =
    compared.head === UNSTAGED ? status.filter((entry) => entry.worktree === "?" && !inDiff.has(entry.path)) : [];
  const room = Math.max(0, MAX_FILES - tracked.length);
  const added = await Promise.all(untracked.slice(0, room).map((entry) => untrackedFile(root, entry.path, entry)));

  return {
    folder: root,
    branch,
    baseName: base.name,
    baseOid: base.oid,
    commits: localCommits(branchListed.commits, head, EMPTY_TREE),
    commitCount: branchListed.count + 2,
    unpushedFrom: unpushed?.index ?? null,
    uncommittedCount,
    stagedCount,
    unstagedCount,
    base: compared.base,
    head: compared.head,
    files: [...tracked, ...added.filter((file): file is SessionFile => file !== null)],
    truncated: counts.length + untracked.length > MAX_FILES,
    turns,
    unpushedTurnsFrom,
  };
}

function content(bytes: Buffer): FileContent {
  if (bytes.byteLength > MAX_TEXT_BYTES) return { text: null, reason: "too-large" };
  if (isBinary(bytes)) return { text: null, reason: "binary" };
  return { text: bytes.toString("utf8"), reason: null };
}

/** A file's text in the working tree, in the index, at a commit, or at a Cursor checkpoint. */
export async function fileText(
  folder: string,
  file: string,
  side: FileSide,
  sessionId?: string | null,
  cursorDir?: string,
): Promise<FileContent> {
  const root = await checkoutRoot(folder);
  if (side === "worktree") {
    let real: string;
    try {
      real = await realpath(path.join(root, file));
    } catch {
      return { text: null, reason: "missing" };
    }
    // A link may lead out of the checkout, which is not the session's to show.
    const realRoot = await realpath(root);
    if (!real.startsWith(realRoot + path.sep)) return { text: null, reason: "missing" };
    const info = await stat(real);
    if (!info.isFile()) return { text: null, reason: "missing" };
    if (info.size > MAX_TEXT_BYTES) return { text: null, reason: "too-large" };
    return content(await readFile(real));
  }
  if (typeof side === "object" && "checkpoint" in side) {
    if (!sessionId) return { text: null, reason: "missing" };
    return checkpointFileContent(sessionId, side.checkpoint, root, file, cursorDir);
  }
  const object = side === "index" ? `:${file}` : `${side.oid}:${file}`;
  try {
    return content(await git(root, ["cat-file", "blob", object]));
  } catch {
    return { text: null, reason: "missing" };
  }
}

function parseLsTree(bytes: Buffer, prefix: string): DirectoryEntry[] {
  const entries: DirectoryEntry[] = [];
  for (const record of bytes.toString("utf8").split("\0")) {
    if (!record) continue;
    const tab = record.indexOf("\t");
    if (tab === -1) continue;
    const meta = record.slice(0, tab).split(" ");
    const name = record.slice(tab + 1);
    if (!name || meta.length < 2) continue;
    if (meta[1] === "tree") entries.push({ name, path: `${prefix}${name}`, kind: "dir" });
    else if (meta[1] === "blob") entries.push({ name, path: `${prefix}${name}`, kind: "file" });
  }
  return entries;
}

async function ignoredPaths(root: string, candidates: string[]): Promise<Set<string>> {
  const ignored = new Set<string>();
  for (let start = 0; start < candidates.length; start += 200) {
    const chunk = candidates.slice(start, start + 200);
    const stdout = await new Promise<string>((resolve) => {
      execFile(
        "git",
        ["-c", "core.quotepath=off", "check-ignore", "-z", "--", ...chunk],
        {
          cwd: root,
          encoding: "utf8",
          maxBuffer: MAX_OUTPUT,
          env: { ...process.env, GIT_OPTIONAL_LOCKS: "0" },
        },
        (error, out) => {
          // git check-ignore exits 0 when matches exist, 1 when none are ignored.
          if (!error) resolve(out);
          else resolve("");
        },
      );
    });
    for (const item of stdout.split("\0")) {
      if (item) ignored.add(item);
    }
  }
  return ignored;
}

/** Direct files and subdirectories inside `dirPath` in the working tree or at a commit. */
export async function directoryEntries(
  folder: string,
  dirPath: string,
  side: FileSide,
): Promise<DirectoryEntry[]> {
  const normalized = dirPath.replace(/^\/+|\/+$/g, "");
  const root = await checkoutRoot(folder);
  const prefix = normalized ? `${normalized}/` : "";

  if (side === "worktree") {
    const realRoot = await realpath(root);
    let realTarget: string;
    try {
      realTarget = await realpath(normalized ? path.join(root, normalized) : root);
    } catch {
      return [];
    }
    if (realTarget !== realRoot && !realTarget.startsWith(realRoot + path.sep)) return [];

    let names: string[];
    try {
      names = await readdir(realTarget);
    } catch {
      return [];
    }

    const candidates: Array<{ entry: DirectoryEntry; checkPath: string }> = [];
    for (const name of names) {
      if (name === ".git") continue;
      let realChild: string;
      try {
        realChild = await realpath(path.join(realTarget, name));
      } catch {
        continue;
      }
      if (!realChild.startsWith(realRoot + path.sep)) continue;
      let info;
      try {
        info = await stat(realChild);
      } catch {
        continue;
      }
      const relPath = `${prefix}${name}`;
      if (info.isDirectory()) {
        candidates.push({ entry: { name, path: relPath, kind: "dir" }, checkPath: `${relPath}/` });
      } else if (info.isFile()) {
        candidates.push({ entry: { name, path: relPath, kind: "file" }, checkPath: relPath });
      }
    }
    const ignored = await ignoredPaths(
      root,
      candidates.map((c) => c.checkPath),
    );
    return candidates
      .filter((c) => !ignored.has(c.checkPath) && !ignored.has(c.entry.path))
      .map((c) => c.entry);
  }

  let oid: string | null;
  if (side === "index" || "checkpoint" in side) {
    oid = await maybe(root, ["rev-parse", "--verify", "--quiet", "HEAD^{commit}"]);
  } else {
    oid = side.oid;
  }
  if (!oid) return [];
  const spec = normalized ? `${oid}:${normalized}` : oid;
  try {
    return parseLsTree(await git(root, ["ls-tree", "-z", spec]), prefix);
  } catch {
    return [];
  }
}

/** Stages files, or takes them out of the index again, as `git add` and `git restore --staged` do. */
export async function stageFiles(folder: string, paths: string[], staged: boolean): Promise<void> {
  const root = await checkoutRoot(folder);
  if (staged) {
    await git(root, ["--literal-pathspecs", "add", "--all", "--", ...paths]);
  } else if (await maybe(root, ["rev-parse", "--verify", "--quiet", "HEAD^{commit}"])) {
    await git(root, ["--literal-pathspecs", "restore", "--staged", "--", ...paths]);
  } else {
    await git(root, ["--literal-pathspecs", "rm", "--cached", "-r", "--quiet", "--", ...paths]);
  }
}

let cachedRgPath: string | null | undefined;

function findRg(): string | null {
  if (cachedRgPath !== undefined) return cachedRgPath;
  const dirs = [
    "/opt/homebrew/bin",
    "/usr/local/bin",
    "/usr/bin",
    ...(process.env.PATH ?? "").split(path.delimiter).filter(Boolean),
  ];
  for (const dir of dirs) {
    const candidate = path.join(dir, "rg");
    try {
      accessSync(candidate, constants.X_OK);
      cachedRgPath = candidate;
      return candidate;
    } catch {
      // Not executable here.
    }
  }
  cachedRgPath = null;
  return null;
}

const ASCII_WORD = /^[A-Za-z0-9_]$/;

type GrepOutcome = { kind: "paths"; paths: string[] } | { kind: "unsupported" };

function runGrep(executable: string, cwd: string, args: string[], signal?: AbortSignal): Promise<GrepOutcome> {
  if (signal?.aborted) return Promise.resolve({ kind: "paths", paths: [] });
  return new Promise((resolve) => {
    execFile(
      executable,
      args,
      {
        cwd,
        encoding: "buffer",
        maxBuffer: MAX_OUTPUT,
        signal,
        env: { ...process.env, GIT_OPTIONAL_LOCKS: "0" },
      },
      (error, stdout) => {
        if (signal?.aborted) {
          resolve({ kind: "paths", paths: [] });
          return;
        }
        if (error) {
          const code: unknown = (error as { code?: unknown }).code;
          if (code === 1) {
            resolve({ kind: "paths", paths: [] });
          } else {
            resolve({ kind: "unsupported" });
          }
          return;
        }
        const paths = stdout
          .toString("utf8")
          .split("\0")
          .map((entry) => (entry.startsWith("./") ? entry.slice(2) : entry))
          .filter((entry) => entry.length > 0)
          .sort();
        resolve({ kind: "paths", paths });
      },
    );
  });
}

async function matchingCheckoutPaths(root: string, query: SearchQuery, signal?: AbortSignal): Promise<string[]> {
  const canUseWordFlag =
    !query.regex &&
    query.wholeWord &&
    query.text.length > 0 &&
    ASCII_WORD.test(query.text[0]) &&
    ASCII_WORD.test(query.text[query.text.length - 1]);

  const rg = findRg();
  if (rg) {
    const args = [
      "--no-config",
      "--color=never",
      "--files-with-matches",
      "--null",
      "--no-messages",
      "--hidden",
      "--glob",
      "!.git",
      "--max-filesize",
      String(MAX_TEXT_BYTES),
    ];
    if (!query.regex) args.push("--fixed-strings");
    if (!query.matchCase) args.push("--ignore-case");
    if (canUseWordFlag) args.push("--word-regexp");
    args.push("-e", query.text, "--", ".");

    const outcome = await runGrep(rg, root, args, signal);
    if (outcome.kind === "paths") return outcome.paths;
  }

  if (signal?.aborted) return [];

  const gitArgs = ["-c", "core.quotepath=off", "grep", "-l", "-z", "--untracked", "-I", query.regex ? "-P" : "-F"];
  if (!query.matchCase) gitArgs.push("-i");
  if (canUseWordFlag) gitArgs.push("-w");
  gitArgs.push("-e", query.text, "--");

  const gitOutcome = await runGrep("git", root, gitArgs, signal);
  if (gitOutcome.kind === "paths") return gitOutcome.paths;

  if (signal?.aborted) return [];

  const lsOutcome = await runGrep(
    "git",
    root,
    ["-c", "core.quotepath=off", "ls-files", "-z", "--cached", "--others", "--exclude-standard"],
    signal,
  );
  return lsOutcome.kind === "paths" ? lsOutcome.paths : [];
}

/**
 * Searches tracked and untracked non-ignored files in a local checkout.
 *
 * Uses `rg` (when available) or `git grep` to quickly narrow to matching file paths, then runs
 * `searchText` on just those files so highlight ranges, context, dedenting, and truncation match PR search.
 */
export async function searchCheckout(
  folder: string,
  query: SearchQuery,
  options: { context: number; maxMatches?: number; signal?: AbortSignal },
): Promise<SearchResults> {
  const re = compileQuery(query);
  const results: SearchResults = { files: [], matchCount: 0, truncated: false, skippedFiles: 0 };
  if (!re) return results;

  const context = Math.max(0, Math.min(MAX_CONTEXT_LINES, Math.floor(options.context)));
  const limit = options.maxMatches ?? MAX_MATCHES;
  const root = await checkoutRoot(folder);
  const realRoot = await realpath(root);
  if (options.signal?.aborted) return results;

  const candidates = await matchingCheckoutPaths(root, query, options.signal);
  for (const relativePath of candidates) {
    if (options.signal?.aborted) break;
    if (!isSafePath(relativePath)) continue;
    let real: string;
    try {
      real = await realpath(path.join(root, relativePath));
    } catch {
      continue;
    }
    if (!real.startsWith(realRoot + path.sep)) continue;
    let info;
    try {
      info = await stat(real);
    } catch {
      continue;
    }
    if (!info.isFile()) continue;
    if (info.size > MAX_TEXT_BYTES) {
      results.skippedFiles++;
      continue;
    }
    let bytes: Buffer;
    try {
      bytes = await readFile(real);
    } catch {
      continue;
    }
    const text = content(bytes).text;
    if (text === null) {
      results.skippedFiles++;
      continue;
    }
    if (results.matchCount >= limit) {
      re.lastIndex = 0;
      if (re.test(text)) {
        results.truncated = true;
        break;
      }
      continue;
    }
    const found = searchText(relativePath, text, re, context, limit - results.matchCount);
    if (!found) continue;
    results.files.push(found.file);
    results.matchCount += found.file.matchCount;
    if (found.cut) {
      results.truncated = true;
      break;
    }
  }
  return results;
}

/** Finds candidate definitions for `token` in a local checkout using `rg` or `git grep`. */
export async function findDefinitionsInCheckout(
  folder: string,
  options: {
    token: SymbolToken;
    currentPath: string;
    currentLine?: number | null;
    signal?: AbortSignal;
  },
): Promise<DefinitionResult> {
  const { token, currentPath, currentLine = null, signal } = options;
  const root = await checkoutRoot(folder);
  const realRoot = await realpath(root);
  if (signal?.aborted) return { targets: [], alreadyAtDefinition: false };

  const readSafeFile = async (relativePath: string): Promise<string | null> => {
    if (!isSafePath(relativePath)) return null;
    try {
      const real = await realpath(path.join(root, relativePath));
      if (!real.startsWith(realRoot + path.sep)) return null;
      const info = await stat(real);
      if (!info.isFile() || info.size > MAX_TEXT_BYTES) return null;
      return content(await readFile(real)).text;
    } catch {
      return null;
    }
  };

  const sourceText = (await readSafeFile(currentPath)) ?? "";
  const candidatePaths = new Set<string>();
  if (currentPath) candidatePaths.add(currentPath);

  const imports = extractImports(sourceText, currentPath);
  const relevantSpecifiers: string[] = token.isImportPath
    ? [token.name]
    : imports
        .filter(
          (b) =>
            (!token.isMemberAccess && b.localName === token.name) ||
            (token.isMemberAccess && token.qualifier && b.isNamespace && b.localName === token.qualifier),
        )
        .map((b) => b.specifier);

  let repoPaths: Set<string> = new Set();
  if (relevantSpecifiers.length > 0) {
    const ls = await runGrep(
      "git",
      root,
      ["-c", "core.quotepath=off", "ls-files", "-z", "--cached", "--others", "--exclude-standard"],
      signal,
    );
    if (ls.kind === "paths") repoPaths = new Set(ls.paths);
    for (const spec of relevantSpecifiers) {
      for (const resolved of resolveImportPaths(spec, currentPath, repoPaths)) {
        candidatePaths.add(resolved);
      }
    }
  }

  if (!token.isImportPath) {
    const symbols = extraDefinitionSymbols(token, currentPath, sourceText);
    for (const sym of symbols) {
      if (signal?.aborted) return { targets: [], alreadyAtDefinition: false };
      const matched = await matchingCheckoutPaths(
        root,
        { text: sym, matchCase: true, wholeWord: true, regex: false },
        signal,
      );
      for (const p of matched) candidatePaths.add(p);
    }
  }

  if (signal?.aborted) return { targets: [], alreadyAtDefinition: false };

  const searchable: SearchableFile[] = [];
  for (const relativePath of [...candidatePaths].sort()) {
    if (signal?.aborted) return { targets: [], alreadyAtDefinition: false };
    if (relativePath === currentPath) {
      searchable.push({ path: relativePath, text: sourceText });
    } else {
      const text = await readSafeFile(relativePath);
      if (text !== null) searchable.push({ path: relativePath, text });
    }
  }
  for (const p of repoPaths) {
    if (!candidatePaths.has(p)) searchable.push({ path: p, text: null });
  }

  return findDefinitions(searchable, {
    token,
    currentPath,
    currentLine,
    currentText: sourceText,
  });
}
