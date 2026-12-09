import type { PullDetail, ReviewerCandidate } from "@/lib/github/types";
import { fuzzyScore } from "@/lib/util";

/** An active `@mention` token immediately before the textarea's caret (UTF-16 offsets). */
export interface MentionRange {
  /** Index of the leading `@`. */
  start: number;
  /** Caret offset at the end of the typed query. */
  end: number;
  /** The text typed after `@` (may be empty right after typing `@`). */
  query: string;
}

/** Someone (or an org team) who can be `@`-mentioned in a pull request comment. */
export interface MentionCandidate {
  /** GitHub username, or team slug when `isTeam` is true. */
  login: string;
  /** Display name when available. */
  name: string | null;
  avatarUrl: string | null;
  isTeam: boolean;
  /** True when the user or team is already participating in this pull request. */
  isParticipant: boolean;
  /** True when GitHub suggests this user for this pull request. */
  suggested: boolean;
}

const QUERY_CHAR = /^[A-Za-z0-9/_-]$/;
const BOUNDARY_CHAR = /^[\s(\[{>"'*~,:;/]$/;

/** Returns the handle inserted after `@` (teams use `owner/slug` on GitHub). */
export function mentionHandle(candidate: Pick<MentionCandidate, "login" | "isTeam">, owner: string): string {
  if (candidate.isTeam && !candidate.login.includes("/") && owner) {
    return `${owner}/${candidate.login}`;
  }
  return candidate.login;
}

export function mentionCandidateKey(candidate: Pick<MentionCandidate, "login" | "isTeam">): string {
  return candidate.isTeam ? `team:${candidate.login.toLowerCase()}` : candidate.login.toLowerCase();
}

/** Finds an active `@mention` ending at `cursor`, or `null` when the caret is not inside one. */
export function activeMention(text: string, cursor: number): MentionRange | null {
  if (cursor <= 0 || cursor > text.length) return null;

  let index = cursor;
  let slashes = 0;
  while (index > 0) {
    const ch = text[index - 1];
    if (ch === "@") {
      const start = index - 1;
      if (start > 0 && !BOUNDARY_CHAR.test(text[start - 1])) {
        return null;
      }
      const query = text.slice(index, cursor);
      if (query.length > 64) return null;
      return { start, end: cursor, query };
    }
    if (!QUERY_CHAR.test(ch)) return null;
    if (ch === "/") {
      slashes += 1;
      if (slashes > 1) return null;
    }
    index -= 1;
  }
  return null;
}

/**
 * Replaces `range` in `text` with `@<handle>` (adding a trailing space unless whitespace already
 * follows), returning the updated text and new caret offset.
 */
export function applyMention(
  text: string,
  range: MentionRange,
  handle: string,
): { text: string; cursor: number } {
  const start = Math.max(0, Math.min(range.start, text.length));
  const end = Math.max(start, Math.min(range.end, text.length));
  const hasTrailingSpace = end < text.length && /\s/.test(text[end]);
  const insertion = hasTrailingSpace ? `@${handle}` : `@${handle} `;
  const updated = text.slice(0, start) + insertion + text.slice(end);
  const cursor = Math.min(start + insertion.length + (hasTrailingSpace ? 1 : 0), updated.length);
  return { text: updated, cursor };
}

function isMentionableLogin(login: string | null | undefined): login is string {
  if (!login) return false;
  const trimmed = login.trim();
  if (!trimmed) return false;
  const lowered = trimmed.toLowerCase();
  return lowered !== "ghost" && !lowered.endsWith("[bot]");
}

/** Extracts people and teams already participating in `pull` for instant `@` suggestions. */
export function pullMentionParticipants(pull: PullDetail): MentionCandidate[] {
  const out: MentionCandidate[] = [];
  const seen = new Set<string>();

  const addActor = (actor: { login: string; avatarUrl?: string | null } | null | undefined) => {
    if (!actor || !isMentionableLogin(actor.login)) return;
    const key = actor.login.toLowerCase();
    if (seen.has(key)) return;
    seen.add(key);
    out.push({
      login: actor.login,
      name: null,
      avatarUrl: actor.avatarUrl ?? null,
      isTeam: false,
      isParticipant: true,
      suggested: false,
    });
  };

  addActor(pull.author);

  for (const reviewer of pull.reviewers) {
    if (reviewer.teamSlug) {
      const key = `team:${reviewer.teamSlug.toLowerCase()}`;
      if (seen.has(key)) continue;
      seen.add(key);
      out.push({
        login: reviewer.teamSlug,
        name: reviewer.reviewer.login !== reviewer.teamSlug ? reviewer.reviewer.login : null,
        avatarUrl: reviewer.reviewer.avatarUrl ?? null,
        isTeam: true,
        isParticipant: true,
        suggested: false,
      });
    } else if (!reviewer.isBot) {
      addActor(reviewer.reviewer);
    }
  }

  for (const entry of pull.activity) {
    if (!entry.automated) {
      addActor(entry.author);
    }
    if (entry.kind.type === "review") {
      for (const item of entry.kind.inline) {
        addActor(item.comment.author);
      }
    }
  }

  for (const thread of pull.threads) {
    for (const comment of thread.comments) {
      addActor(comment.author);
    }
  }

  return out;
}

/** Merges instant PR participants with fetched reviewer/mentionable candidates. */
export function mergeMentionCandidates(
  participants: readonly MentionCandidate[],
  remote: readonly ReviewerCandidate[],
): MentionCandidate[] {
  const byKey = new Map<string, number>();
  const out: MentionCandidate[] = [];

  for (const candidate of participants) {
    if (!isMentionableLogin(candidate.login)) continue;
    const key = mentionCandidateKey(candidate);
    if (!byKey.has(key)) {
      byKey.set(key, out.length);
      out.push({ ...candidate });
    }
  }

  for (const candidate of remote) {
    if (!isMentionableLogin(candidate.login)) continue;
    const isTeam = Boolean(candidate.isTeam);
    const key = mentionCandidateKey({ login: candidate.login, isTeam });
    const existingIndex = byKey.get(key);
    if (existingIndex !== undefined) {
      const existing = out[existingIndex];
      out[existingIndex] = {
        ...existing,
        name: existing.name ?? candidate.name ?? null,
        avatarUrl: existing.avatarUrl ?? candidate.avatarUrl ?? null,
        suggested: existing.suggested || Boolean(candidate.suggested),
      };
    } else {
      byKey.set(key, out.length);
      out.push({
        login: candidate.login,
        name: candidate.name ?? null,
        avatarUrl: candidate.avatarUrl ?? null,
        isTeam,
        isParticipant: false,
        suggested: Boolean(candidate.suggested),
      });
    }
  }

  return out;
}

/** Filters and ranks mention candidates for `query` (the text typed after `@`). */
export function rankMentionCandidates(
  candidates: readonly MentionCandidate[],
  query: string,
  owner: string,
  limit = 8,
): MentionCandidate[] {
  const needle = query.trim().replace(/^@/, "").toLowerCase();
  if (!needle) return candidates.slice(0, limit);

  const scoreField = (text: string, bonus: number): number | null => {
    const base = fuzzyScore(needle, text);
    if (base === null) return null;
    const lowered = text.toLowerCase();
    const exactBonus = lowered === needle ? 40 : lowered.startsWith(needle) ? 24 : lowered.includes(needle) ? 12 : 0;
    return base + exactBonus + bonus;
  };

  const scored: Array<{ index: number; score: number; candidate: MentionCandidate }> = [];
  for (let index = 0; index < candidates.length; index++) {
    const candidate = candidates[index];
    const handle = mentionHandle(candidate, owner);
    const scores = [
      scoreField(candidate.login, 6),
      handle !== candidate.login ? scoreField(handle, 4) : null,
      candidate.name ? scoreField(candidate.name, 0) : null,
    ].filter((s): s is number => s !== null);
    if (scores.length === 0) continue;
    const participantBonus = candidate.isParticipant ? 8 : candidate.suggested ? 3 : 0;
    scored.push({ index, score: Math.max(...scores) + participantBonus, candidate });
  }

  scored.sort((a, b) => (a.score !== b.score ? b.score - a.score : a.index - b.index));
  return scored.slice(0, limit).map((entry) => entry.candidate);
}
