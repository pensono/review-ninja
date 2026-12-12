import type { ChangedFile, PullCommit, PullSummary } from "@/lib/github/types";

/** A session pinned in Cursor's agents window. */
export interface CursorSession {
  id: string;
  name: string;
  /** The folder the agent works in; null for cloud agents and chats without one. */
  folder: string | null;
  /** The repository the folder is a checkout of, to tell sessions in different ones apart. */
  project: string | null;
  /** The branch it last worked on, as Cursor recorded it or as checked out in `folder`. */
  branch: string | null;
  /** Null when Cursor keeps nothing about the session on this computer, as for cloud agents. */
  updatedAt: string | null;
  /** GitHub repositories (`"owner/repo"` in lower case) configured as remotes of `folder`. */
  repos?: string[];
  /** Whether Review Ninja can send diff replies directly into this existing chat. */
  canSend?: boolean;
}

/** One user turn in a local Cursor session that changed at least one file in the checkout. */
export interface CursorTurn {
  /** Cursor's user bubble ID. */
  id: string;
  /** 1-based ordinal among the session's listed turns, oldest first. */
  number: number;
  /** First line of the user's prompt. */
  headline: string;
  at: string;
  /** Checkpoint taken right before this turn began. */
  startCheckpointId: string;
  /** Checkpoint taken right before the next turn began, or null when this turn ends at the live working tree. */
  endCheckpointId: string | null;
  /** Files inside the checkout modified during this turn. */
  changedFiles: number;
}

/** A run of a Cursor session's turns, as inclusive indices into its turn list. */
export interface TurnRange {
  from: number;
  to: number;
}

/** Headline for a single turn, "Last N turns" when a multi-turn range reaches the newest turn, or "N turns". */
export function turnRangeLabel(turns: readonly CursorTurn[], range: TurnRange): string {
  const count = range.to - range.from + 1;
  if (range.from < 0 || range.to >= turns.length) return count === 1 ? "1 turn" : `${count} turns`;
  if (range.from === range.to) return turns[range.from].headline;
  if (range.to === turns.length - 1) return `Last ${count} turns`;
  return `${count} turns`;
}

export type SessionPreset = "all" | "uncommitted" | "last-agent-turn";

/** A fixed range of turns or a preset that follows the latest turn with file changes. */
export type TurnSelection = { turnFrom: string; turnTo: string } | { preset: "last-agent-turn" };

/** Stand-ins, in a session's list of commits, for what is staged and what is not, which come after its commits. */
export const STAGED = "index";
export const UNSTAGED = "worktree";

/** Which changes of a session are shown: a preset, a run of commits, or a run of Cursor turns (inclusive). */
export type SessionShown =
  | { preset: SessionPreset }
  | { from: string; to: string }
  | { turnFrom: string; turnTo: string };

export function isTurnSelection(shown: SessionShown): shown is TurnSelection {
  return "turnFrom" in shown || ("preset" in shown && shown.preset === "last-agent-turn");
}

export function selectedTurnRange(shown: SessionShown | null, turns: readonly CursorTurn[]): TurnRange | null {
  if (!shown || !isTurnSelection(shown)) return null;
  if ("preset" in shown) {
    const last = turns.length - 1;
    return last < 0 ? null : { from: last, to: last };
  }
  const from = turns.findIndex((turn) => turn.id === shown.turnFrom);
  const to = turns.findIndex((turn) => turn.id === shown.turnTo);
  return from < 0 || to < 0 ? null : { from: Math.min(from, to), to: Math.max(from, to) };
}

export function sessionShownFromParams(params: URLSearchParams): SessionShown {
  const turnFrom = params.get("turnFrom");
  const turnTo = params.get("turnTo");
  if (turnFrom && turnTo) return { turnFrom, turnTo };
  const from = params.get("from");
  const to = params.get("to");
  if (from && to) return { from, to };
  const preset = params.get("preset");
  return { preset: preset === "all" || preset === "last-agent-turn" ? preset : "uncommitted" };
}

/** What kind of local (unpushed) change a file has in the checkout. */
export type LocalChangeKind = "uncommitted" | "unpushed";

/** The query parameters of `GET /api/sessions/:id/changes`. */
export function shownParams(shown: SessionShown, pushedHead?: string): Record<string, string> {
  const base: Record<string, string> =
    "preset" in shown
      ? { preset: shown.preset }
      : "turnFrom" in shown
        ? { turnFrom: shown.turnFrom, turnTo: shown.turnTo }
        : { from: shown.from, to: shown.to };
  if (pushedHead) base.pushed = pushedHead;
  return base;
}

/** A session's commits, then the stand-ins for staged and unstaged changes. */
export function localCommits(commits: PullCommit[], headOid: string | null, emptyTree: string): PullCommit[] {
  const local = (oid: string, headline: string, parentOid: string): PullCommit => ({
    oid,
    shortOid: oid,
    headline,
    url: "",
    at: "",
    author: null,
    parentOid,
  });
  return [
    ...commits,
    local(STAGED, "Staged changes", headOid ?? emptyTree),
    local(UNSTAGED, "Unstaged changes", STAGED),
  ];
}

export function isLocalChange(oid: string): oid is typeof STAGED | typeof UNSTAGED {
  return oid === STAGED || oid === UNSTAGED;
}

/** A file a session changed. `viewed` says how much of it is staged: all of it, some, or none. */
export interface SessionFile extends ChangedFile {
  /** Whether the index has changes to it, which unstaging would take back. */
  staged: boolean;
  /** Differs whenever the file's changes do, for knowing when its text must load again. */
  version: string;
  /** Non-null when the file has uncommitted edits or belongs to local commits not yet pushed. */
  local?: LocalChangeKind | null;
}

export interface SessionChanges {
  /** The root of the checkout. */
  folder: string;
  /** Null when no branch is checked out. */
  branch: string | null;
  /** The branch the session's work is compared with, such as "main". */
  baseName: string | null;
  /** Where the branch left `baseName`, which its changes start from. */
  baseOid: string;
  /** The commits on the branch since it left `baseName`, oldest first, then stand-ins for staged and unstaged. */
  commits: PullCommit[];
  /** The length `commits` would have with every commit of the branch, more when it holds only the latest. */
  commitCount: number;
  /** Index into `commits` where commits made locally but not yet pushed to upstream begin, or null when none. */
  unpushedFrom: number | null;
  /** Files with any uncommitted change (staged, unstaged, or untracked). */
  uncommittedCount: number;
  /** Files with staged changes in the index. */
  stagedCount: number;
  /** Files with unstaged or untracked changes in the working tree. */
  unstagedCount: number;
  /** What the files' changes are between. */
  base: FileSide;
  head: FileSide;
  files: SessionFile[];
  /** True when there were more files than are listed. */
  truncated: boolean;
  /** Recent Cursor turns that changed files in this checkout, oldest first. */
  turns?: CursorTurn[];
  /** Index into `turns` where turns for not-yet-pushed work begin (equals `turns.length` when all turns are pushed). */
  unpushedTurnsFrom?: number;
}

/** Where a file's text is read from: the working tree, the index, a commit, or a Cursor checkpoint. */
export type FileSide = "worktree" | "index" | { oid: string } | { checkpoint: string };

/** Query-string encoding for a `FileSide`. */
export function fileSideParam(side: FileSide): string {
  if (typeof side === "string") return side;
  return "checkpoint" in side ? `checkpoint:${side.checkpoint}` : side.oid;
}

/** Mutations accepted by `POST /api/sessions/:id/stage`. */
export interface StageRequest {
  paths: string[];
  staged: boolean;
}

/** Under "-", which no GitHub owner can be named, so it never shadows a pull request's path. */
export function sessionHref(id: string): string {
  return `/-/sessions/${id}`;
}

/** The id used when pinning or remembering a Cursor session alongside pull requests. */
export function sessionSavedId(id: string): string {
  return `session:${id}`;
}

/** Whether a Cursor session is working on `pull`'s open branch. */
export function sessionMatchesPull(session: CursorSession, pull: PullSummary): boolean {
  if (pull.state !== "OPEN" || !session.branch || !pull.headRefName || pull.headRefName !== session.branch) {
    return false;
  }
  const full = `${pull.owner}/${pull.repo}`.toLowerCase();
  if (session.repos && session.repos.length > 0) return session.repos.includes(full);
  return session.project?.toLowerCase() === pull.repo.toLowerCase();
}

/** The first Cursor session working on `pull`, if any. */
export function sessionForPull(pull: PullSummary, sessions: readonly CursorSession[]): CursorSession | undefined {
  return sessions.find((session) => sessionMatchesPull(session, pull));
}

/** Sessions that do not match any open pull request in `pulls`. */
export function sessionsWithoutPull(
  sessions: readonly CursorSession[],
  pulls: readonly PullSummary[],
): CursorSession[] {
  const open = pulls.filter((pull) => pull.state === "OPEN" && pull.headRefName);
  if (open.length === 0) return [...sessions];
  return sessions.filter((session) => !open.some((pull) => sessionMatchesPull(session, pull)));
}
