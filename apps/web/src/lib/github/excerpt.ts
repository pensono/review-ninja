import type { DiffSide, ExcerptLine } from "./types";

/** Lines shown before the commented ones, and at most how many lines are shown. */
const CONTEXT = 3;
const MOST = 12;

interface HunkLine {
  kind: ExcerptLine["kind"];
  old: number | null;
  new: number | null;
  text: string;
}

function parse(hunk: string): HunkLine[] {
  const [first, ...rest] = hunk.replace(/\n$/, "").split("\n");
  const header = /^@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@/.exec(first ?? "");
  if (!header) return [];
  let old = Number(header[1]);
  let next = Number(header[2]);
  const lines: HunkLine[] = [];
  for (const raw of rest) {
    if (raw.startsWith("\\")) continue;
    const text = raw.slice(1);
    if (raw.startsWith("+")) lines.push({ kind: "add", old: null, new: next++, text });
    else if (raw.startsWith("-")) lines.push({ kind: "del", old: old++, new: null, text });
    else lines.push({ kind: "context", old: old++, new: next++, text });
  }
  return lines;
}

function numberOn(line: HunkLine, side: DiffSide): number | null {
  return side === "LEFT" ? line.old : line.new;
}

/**
 * The code a review thread was left on, from the diff GitHub keeps with its first comment: the commented lines,
 * which end the hunk, and a few before them. The line numbers are those of the commit the thread was started on.
 */
export function threadExcerpt(
  hunk: string,
  side: DiffSide,
  startSide: DiffSide | null,
  line: number | null,
  startLine: number | null,
): ExcerptLine[] {
  const lines = parse(hunk);
  if (lines.length === 0) return [];
  const found = line === null ? -1 : lines.findLastIndex((each) => numberOn(each, side) === line);
  const end = found === -1 ? lines.length - 1 : found;
  let start = end;
  if (startLine !== null) {
    const from = lines.slice(0, end + 1).findLastIndex((each) => numberOn(each, startSide ?? side) === startLine);
    if (from !== -1) start = from;
  }
  const first = Math.max(0, start - CONTEXT, end + 1 - MOST);
  return lines.slice(first, end + 1).map((each, index) => ({
    kind: each.kind,
    number: each.kind === "context" ? numberOn(each, side) : (each.old ?? each.new),
    text: each.text,
    commented: first + index >= start,
  }));
}
