import { splitLines } from "@/lib/diff/patch";

/** What to look for. Shared by search across the repository and find within a file. */
export interface SearchQuery {
  text: string;
  matchCase: boolean;
  wholeWord: boolean;
  regex: boolean;
}

/** `[start, end)` in UTF-16 code units. */
export type MatchRange = [start: number, end: number];

export interface SearchLine {
  /** One-based line number in the file. */
  number: number;
  /** The line, cut down around the first match when it is long and dedented with its neighbours. */
  text: string;
  /** Where `text` begins within the full line. */
  offset: number;
  /** Matches within `text`. Empty for a line shown only as context. */
  matches: MatchRange[];
}

export interface SearchFile {
  path: string;
  /** Matches in the file, including any not shown because the line was cut down. */
  matchCount: number;
  /** Matching lines with their context, in order. A jump in `number` separates groups. */
  lines: SearchLine[];
}

export interface SearchResults {
  files: SearchFile[];
  matchCount: number;
  /** The match limit was reached, so some matches are missing. */
  truncated: boolean;
  /** Files not searched because they are binary or too large. */
  skippedFiles: number;
}

export class InvalidPattern extends Error {
  constructor(message: string) {
    super(message);
    this.name = "InvalidPattern";
  }
}

export const MAX_CONTEXT_LINES = 10;
export const MAX_MATCHES = 20_000;
/** Longer lines are shown as a window around their first match. */
const PREVIEW_LENGTH = 300;
const PREVIEW_LEAD = 60;

const WORD_CHAR = /\w/;

function escapeRegExp(text: string): string {
  return text.replace(/[.*+?^${}()|[\]\\/]/g, "\\$&");
}

/**
 * Turns a query into a global regular expression. Returns null for an empty
 * query and throws `InvalidPattern` for a regular expression that does not parse.
 */
export function compileQuery(query: SearchQuery): RegExp | null {
  if (query.text === "") return null;
  let source = query.regex ? query.text : escapeRegExp(query.text);
  if (query.wholeWord) {
    if (query.regex) {
      source = `(?<!\\w)(?:${source})(?!\\w)`;
    } else {
      // A boundary only means something next to a word character: `.foo` should still find `a.foo`.
      const head = WORD_CHAR.test(query.text[0]) ? "(?<!\\w)" : "";
      const tail = WORD_CHAR.test(query.text[query.text.length - 1]) ? "(?!\\w)" : "";
      source = head + source + tail;
    }
  }
  try {
    return new RegExp(source, query.matchCase ? "gm" : "gim");
  } catch (error) {
    throw new InvalidPattern(error instanceof Error ? error.message : String(error));
  }
}

/** Every non-empty match of `re` in one line. */
export function matchesInLine(text: string, re: RegExp): MatchRange[] {
  const ranges: MatchRange[] = [];
  re.lastIndex = 0;
  let match: RegExpExecArray | null;
  while ((match = re.exec(text)) !== null) {
    if (match[0].length === 0) {
      re.lastIndex = match.index + 1;
      continue;
    }
    ranges.push([match.index, match.index + match[0].length]);
  }
  return ranges;
}

export interface FindMatch {
  /** Index of the line in the list searched. */
  line: number;
  start: number;
  end: number;
}

/** Finds every match in a list of lines, in order. */
export function findInLines(lines: readonly string[], re: RegExp): FindMatch[] {
  const found: FindMatch[] = [];
  lines.forEach((text, line) => {
    for (const [start, end] of matchesInLine(text, re)) found.push({ line, start, end });
  });
  return found;
}

function leadingWhitespace(text: string): string {
  return /^[ \t]*/.exec(text)![0];
}

/** Removes the indentation that a run of adjacent lines has in common. */
function dedent(lines: SearchLine[]): void {
  let common: string | null = null;
  for (const line of lines) {
    if (line.offset > 0 || line.text.trim() === "") continue;
    const indent = leadingWhitespace(line.text);
    if (common === null) {
      common = indent;
    } else {
      let i = 0;
      while (i < common.length && i < indent.length && common[i] === indent[i]) i++;
      common = common.slice(0, i);
    }
  }
  const cut = common?.length ?? 0;
  if (cut === 0) return;
  for (const line of lines) {
    if (line.offset > 0 || line.text.length < cut) continue;
    line.text = line.text.slice(cut);
    line.offset = cut;
    line.matches = line.matches.map(([start, end]) => [start - cut, end - cut]);
  }
}

function preview(number: number, text: string, matches: MatchRange[]): SearchLine {
  if (text.length <= PREVIEW_LENGTH) return { number, text, offset: 0, matches };
  const start = matches.length > 0 ? Math.max(0, matches[0][0] - PREVIEW_LEAD) : 0;
  const end = Math.min(text.length, start + PREVIEW_LENGTH);
  return {
    number,
    text: text.slice(start, end),
    offset: start,
    matches: matches
      .filter(([from]) => from < end)
      .map(([from, to]) => [from - start, Math.min(to, end) - start]),
  };
}

/**
 * Searches one file, taking at most `budget` matches. Returns null when there
 * are none; `cut` says whether the budget left some out.
 */
export function searchText(
  path: string,
  text: string,
  re: RegExp,
  context: number,
  budget: number,
): { file: SearchFile; cut: boolean } | null {
  re.lastIndex = 0;
  if (budget <= 0 || !re.test(text)) return null;

  const lines = splitLines(text);
  const hits = new Map<number, MatchRange[]>();
  let matchCount = 0;
  let cut = false;
  for (let i = 0; i < lines.length; i++) {
    const ranges = matchesInLine(lines[i], re);
    if (ranges.length === 0) continue;
    if (matchCount === budget) {
      cut = true;
      break;
    }
    const kept = ranges.slice(0, budget - matchCount);
    cut = kept.length < ranges.length;
    hits.set(i, kept);
    matchCount += kept.length;
    if (cut) break;
  }
  if (matchCount === 0) return null;

  const out: SearchLine[] = [];
  let group: SearchLine[] = [];
  let shownUpTo = -1;
  for (const i of hits.keys()) {
    const from = Math.max(shownUpTo + 1, i - context);
    if (from > shownUpTo + 1 && group.length > 0) {
      dedent(group);
      out.push(...group);
      group = [];
    }
    const to = Math.min(lines.length - 1, i + context);
    for (let k = from; k <= to; k++) group.push(preview(k + 1, lines[k], hits.get(k) ?? []));
    shownUpTo = Math.max(shownUpTo, to);
  }
  dedent(group);
  out.push(...group);
  return { file: { path, matchCount, lines: out }, cut };
}

/** A file to search; `text` is null when it is binary or too large to search. */
export interface SearchableFile {
  path: string;
  text: string | null;
}

/** Searches files in the order given, stopping at `maxMatches`. */
export function searchFiles(
  files: Iterable<SearchableFile>,
  query: SearchQuery,
  options: { context: number; maxMatches?: number },
): SearchResults {
  const re = compileQuery(query);
  const results: SearchResults = { files: [], matchCount: 0, truncated: false, skippedFiles: 0 };
  if (!re) return results;
  const context = Math.max(0, Math.min(MAX_CONTEXT_LINES, Math.floor(options.context)));
  const limit = options.maxMatches ?? MAX_MATCHES;

  for (const file of files) {
    if (file.text === null) {
      results.skippedFiles++;
      continue;
    }
    if (results.matchCount >= limit) {
      // Only report truncation when something further would actually have matched.
      re.lastIndex = 0;
      if (re.test(file.text)) {
        results.truncated = true;
        break;
      }
      continue;
    }
    const found = searchText(file.path, file.text, re, context, limit - results.matchCount);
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
