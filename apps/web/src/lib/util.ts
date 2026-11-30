import type { PullRef } from "@/lib/github/types";

export function cn(...parts: (string | false | null | undefined)[]): string {
  return parts.filter(Boolean).join(" ");
}

const UNITS: [limit: number, seconds: number, suffix: string][] = [
  [60, 1, "s"],
  [3600, 60, "m"],
  [86400, 3600, "h"],
  [86400 * 30, 86400, "d"],
  [86400 * 365, 86400 * 30, "mo"],
  [Infinity, 86400 * 365, "y"],
];

/** Compact relative time: `3h`, `2d`, `5mo`. */
export function timeAgo(iso: string, now = Date.now()): string {
  const seconds = Math.max(0, Math.round((now - new Date(iso).getTime()) / 1000));
  if (seconds < 10) return "now";
  for (const [limit, size, suffix] of UNITS) {
    if (seconds < limit) return `${Math.floor(seconds / size)}${suffix}`;
  }
  return "";
}

/** When `timeAgo(iso)` next reads differently, as a timestamp after `now`. */
export function nextTimeAgoChange(iso: string, now = Date.now()): number {
  const at = new Date(iso).getTime();
  const seconds = Math.max(0, Math.round((now - at) / 1000));
  let next = 10;
  if (seconds >= 10) {
    const [limit, size] = UNITS.find(([limit]) => seconds < limit) ?? UNITS[UNITS.length - 1];
    next = Math.min((Math.floor(seconds / size) + 1) * size, limit);
  }
  // `timeAgo` rounds to the nearest second, so the count goes up half a second early.
  return at + (next - 0.5) * 1000;
}

/** Relative time as a phrase: `3h ago`, `just now`. */
export function timeAgoPhrase(iso: string, now = Date.now()): string {
  const short = timeAgo(iso, now);
  return short === "now" ? "just now" : `${short} ago`;
}

export function pullHref(ref: PullRef): string {
  return `/${ref.owner}/${ref.repo}/pull/${ref.number}`;
}

const PULL_URL = /github\.com\/([\w.-]+)\/([\w.-]+)\/pull\/(\d+)/;
const PULL_SHORT = /^([\w.-]+)\/([\w.-]+)#(\d+)$/;
const STRICT_PULL_URL = /^https?:\/\/(?:www\.)?github\.com\/([\w.-]+)\/([\w.-]+)\/pull\/(\d+)\/?$/i;

/** Recognizes a pull request URL or an `owner/repo#123` reference. */
export function parsePullRef(input: string): PullRef | null {
  const text = input.trim();
  const match = PULL_URL.exec(text) ?? PULL_SHORT.exec(text);
  return match ? { owner: match[1], repo: match[2], number: Number(match[3]) } : null;
}

/**
 * Matches a direct GitHub pull request URL (`https://github.com/owner/repo/pull/123`),
 * excluding sub-pages like `/commits/<sha>` and comment anchors like `#discussion_r...`.
 */
export function parsePullLink(href: string): PullRef | null {
  const match = STRICT_PULL_URL.exec(href.trim());
  if (!match) return null;
  const number = Number(match[3]);
  return number > 0 ? { owner: match[1], repo: match[2], number } : null;
}

/**
 * Scores how well `query` matches `text` as a subsequence. Higher is better;
 * null means no match. Consecutive characters and matches at the start of a
 * path segment or word score higher, which favours `dv` → `DiffView`.
 */
export function fuzzyScore(query: string, text: string): number | null {
  if (query === "") return 0;
  const q = query.toLowerCase();
  const t = text.toLowerCase();
  let score = 0;
  let qi = 0;
  let previous = -2;
  for (let ti = 0; ti < t.length && qi < q.length; ti++) {
    if (t[ti] !== q[qi]) continue;
    const boundary = ti === 0 || /[/\\._\- ]/.test(t[ti - 1]) || (text[ti] !== t[ti] && text[ti - 1] === t[ti - 1]);
    score += 1 + (previous === ti - 1 ? 4 : 0) + (boundary ? 6 : 0);
    previous = ti;
    qi++;
  }
  if (qi < q.length) return null;
  // Prefer matches in shorter strings, and those nearer the file name than the directory.
  return score - t.length * 0.01 + (t.lastIndexOf("/") < previous ? 3 : 0);
}

export function basename(path: string): string {
  return path.slice(path.lastIndexOf("/") + 1);
}

export function dirname(path: string): string {
  const slash = path.lastIndexOf("/");
  return slash === -1 ? "" : path.slice(0, slash);
}

/** The selected text, when it is something to search for: on one line and not blank. */
export function selectedText(): string | null {
  const text = window.getSelection()?.toString() ?? "";
  return text.trim() !== "" && !text.includes("\n") ? text : null;
}

/** True when a keyboard event originates from a text field, where shortcuts must not fire. */
export function isTyping(event: KeyboardEvent): boolean {
  const el = event.target as HTMLElement | null;
  if (!el) return false;
  return el.tagName === "INPUT" || el.tagName === "TEXTAREA" || el.isContentEditable;
}
