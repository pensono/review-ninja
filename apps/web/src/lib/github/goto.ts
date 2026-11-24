import type { PullSummary } from "./types";

/** The longest query GitHub's search accepts. */
const QUERY_LIMIT = 256;
const TEXT_LIMIT = 120;

export const REPO_NAME = /^[\w.-]+\/[\w.-]+$/;

function repoOf(pull: { owner: string; repo: string }): string {
  return `${pull.owner}/${pull.repo}`;
}

/** The repository of the pull request at `path`, a page of this app. */
export function repoAtPath(path: string): string | null {
  const match = /^\/([^/]+)\/([^/]+)\/pull\/\d+/.exec(path);
  return match ? `${match[1]}/${match[2]}` : null;
}

/**
 * The repositories to search, each once: the open pull request's first, then those of the given pull requests
 * in their order.
 */
export function gotoRepos(current: string | null, pulls: readonly { owner: string; repo: string }[]): string[] {
  const seen = new Set<string>();
  const out: string[] = [];
  for (const repo of [...(current ? [current] : []), ...pulls.map(repoOf)]) {
    const key = repo.toLowerCase();
    if (seen.has(key)) continue;
    seen.add(key);
    out.push(repo);
  }
  return out;
}

/**
 * Searches for pull requests in `repos` matching `text`, which is a number or a few words. GitHub matches a
 * number against pull request numbers as well as text. A query holds only so many repositories, so many
 * repositories take several queries.
 */
export function gotoQueries(text: string, repos: readonly string[]): string[] {
  const words = text.trim().replace(/^#(?=\d)/, "").slice(0, TEXT_LIMIT);
  if (!words || repos.length === 0) return [];
  const base = `is:pr ${words} sort:updated-desc`;
  const queries: string[] = [];
  let query = base;
  for (const repo of repos) {
    const qualifier = ` repo:${repo}`;
    if (query !== base && query.length + qualifier.length > QUERY_LIMIT) {
      queries.push(query);
      query = base;
    }
    query += qualifier;
  }
  queries.push(query);
  return queries;
}

/** The pull request number `text` is, as in "1417" or "#1417". */
function gotoNumber(text: string): string | undefined {
  return /^#?(\d+)$/.exec(text.trim())?.[1];
}

/**
 * Each pull request once, the first of any repeated. When `text` is a number, those numbered so come first, ahead
 * of those that only mention it. Then those in the open pull request's repository, then the rest, newest first.
 */
export function sortGotoResults(pulls: readonly PullSummary[], current: string | null, text = ""): PullSummary[] {
  const byId = new Map<string, PullSummary>();
  for (const pull of pulls) if (!byId.has(pull.id)) byId.set(pull.id, pull);
  const currentKey = current?.toLowerCase();
  const number = gotoNumber(text);
  const rank = (pull: PullSummary) =>
    (String(pull.number) === number ? 0 : 2) + (repoOf(pull).toLowerCase() === currentKey ? 0 : 1);
  return [...byId.values()].sort((a, b) => rank(a) - rank(b) || b.updatedAt.localeCompare(a.updatedAt));
}

/**
 * The pull requests among `pulls`, those already at hand, that match `text` without asking GitHub: for a number,
 * those whose number starts with it; otherwise those whose repository, number and title hold every word.
 */
export function matchKnownPulls(text: string, pulls: readonly PullSummary[], current: string | null): PullSummary[] {
  const query = text.trim().toLowerCase();
  if (!query) return [];
  const number = gotoNumber(query);
  const words = query.split(/\s+/);
  const matches = pulls.filter((pull) =>
    number !== undefined
      ? String(pull.number).startsWith(number)
      : words.every((word) => `${repoOf(pull)}#${pull.number} ${pull.title}`.toLowerCase().includes(word)),
  );
  return sortGotoResults(matches, current, query);
}
