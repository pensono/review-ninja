import type { PullCommit } from "@/lib/github/types";
import { STAGED, UNSTAGED, isLocalChange } from "@/lib/sessions";

/** A run of the pull request's commits, as inclusive indices into its commit list. */
export interface CommitRange {
  from: number;
  to: number;
}

/** The two commits a diff is between: the one before the first commit of the run, and the last. */
export interface RangeRevision {
  base: string;
  head: string;
}

/** The smallest run that holds every commit given; null when none of them belong to the pull request. */
export function rangeOf(commits: readonly PullCommit[], oids: readonly string[]): CommitRange | null {
  const indices = oids.map((oid) => commits.findIndex((commit) => commit.oid === oid)).filter((i) => i !== -1);
  if (indices.length === 0) return null;
  return { from: Math.min(...indices), to: Math.max(...indices) };
}

/** `abc1234` for one commit, `abc1234..def5678` for a run. */
export function rangeParam(commits: readonly PullCommit[], range: CommitRange): string {
  const from = commits[range.from].shortOid;
  return range.from === range.to ? from : `${from}..${commits[range.to].shortOid}`;
}

/** Reads `rangeParam`'s format, matching each end by the start of its SHA, or as a stand-in for local changes. */
export function parseRange(param: string | null, commits: readonly PullCommit[]): CommitRange | null {
  if (!param) return null;
  const [first, last = first] = param.split("..");
  const find = (prefix: string) => {
    if (isLocalChange(prefix)) return commits.findIndex((commit) => commit.oid === prefix);
    return /^[0-9a-f]{4,40}$/.test(prefix) ? commits.findIndex((commit) => commit.oid.startsWith(prefix)) : -1;
  };
  const from = find(first);
  const to = find(last);
  if (from === -1 || to === -1) return null;
  return { from: Math.min(from, to), to: Math.max(from, to) };
}

/**
 * The run in a `rangeParam` that reaches past a pull request's commits into a session's pending changes, as the
 * session's changes take it: each end the full SHA where the pull request has it. Null for a run on GitHub alone.
 */
export function pendingRun(param: string | null, commits: readonly PullCommit[]): { from: string; to: string } | null {
  if (!param) return null;
  const [first, last = first] = param.split("..");
  const valid = (end: string) => isLocalChange(end) || /^[0-9a-f]{7,40}$/.test(end);
  if (!valid(first) || !valid(last)) return null;
  const resolve = (end: string) => commits.find((commit) => commit.oid.startsWith(end))?.oid;
  const to = isLocalChange(last) ? undefined : resolve(last);
  if (to) return null;
  return { from: (isLocalChange(first) ? undefined : resolve(first)) ?? first, to: last };
}

/**
 * A session's commits that a pull request does not have yet, then the stand-ins for what is staged and what is
 * not. Null when the session's checkout does not have the pull request's head, so its changes are not pending
 * on top of the pull request's.
 */
export function pendingCommits(headOid: string, local: readonly PullCommit[]): PullCommit[] | null {
  const stage = local.findIndex((commit) => isLocalChange(commit.oid));
  if (stage === -1) return null;
  if (local[stage].parentOid === headOid) return local.slice(stage);
  const at = local.findIndex((commit) => commit.oid === headOid);
  return at === -1 || at > stage ? null : local.slice(at + 1);
}

/** Null when the commit before the run is unknown, as for a pull request's root commit. */
export function rangeRevision(commits: readonly PullCommit[], range: CommitRange): RangeRevision | null {
  const base = commits[range.from]?.parentOid;
  const head = commits[range.to]?.oid;
  return base && head ? { base, head } : null;
}

/**
 * The commits pushed after `reviewed`: "current" when there are none, null when `reviewed` is not among
 * `commits`, as after a force push.
 */
export function rangeSince(commits: readonly PullCommit[], reviewed: string): CommitRange | "current" | null {
  const index = commits.findIndex((commit) => commit.oid === reviewed);
  if (index === -1) return null;
  return index === commits.length - 1 ? "current" : { from: index + 1, to: commits.length - 1 };
}

/** "Fix the parser" for one commit, "3 commits" for a run. */
export function rangeLabel(commits: readonly PullCommit[], range: CommitRange): string {
  if (range.from === range.to) return commits[range.from].headline;
  const picked = commits.slice(range.from, range.to + 1);
  const count = picked.filter((commit) => !isLocalChange(commit.oid)).length;
  const local = [STAGED, UNSTAGED].filter((oid) => picked.some((commit) => commit.oid === oid));
  if (local.length === 0) return `${count} commits`;
  const changes = `${local.map((oid) => (oid === STAGED ? "staged" : "unstaged")).join(" and ")} changes`;
  if (count === 0) return changes.charAt(0).toUpperCase() + changes.slice(1);
  return `${count} ${count === 1 ? "commit" : "commits"}, ${changes}`;
}

/**
 * Null for a run that is every commit of the pull request, which is just
 * its whole diff. `total` is the pull request's commit count, which the
 * list falls short of when it holds only the latest commits.
 */
export function narrowed(range: CommitRange | null, commits: readonly PullCommit[], total: number): CommitRange | null {
  if (!range) return null;
  return range.from === 0 && range.to === commits.length - 1 && commits.length === total ? null : range;
}
