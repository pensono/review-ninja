import { diffArrays } from "diff";

import { intralineHunkRanges, type Range } from "./intraline";
import { parsePatch, splitLines, type Hunk } from "./patch";

export type RowKind = "context" | "add" | "del";

export interface DiffRow {
  kind: RowKind;
  /** Line number in the base file. Null for added lines. */
  oldLine: number | null;
  /** Line number in the head file. Null for deleted lines. */
  newLine: number | null;
  text: string;
  /**
   * GitHub accepts review comments only on lines inside a diff hunk. Lines of
   * the file outside every hunk are shown but cannot be commented on.
   */
  commentable: boolean;
  /** Character ranges that differ from the paired line on the other side. */
  changed?: Range[];
  noEol?: true;
}

/** A run of lines whose content is unknown because only the patch was available. */
export interface DiffGap {
  /** Index in `rows` that the gap precedes; `rows.length` for a trailing gap. */
  beforeRow: number;
  /** Number of hidden lines, or null when it cannot be derived. */
  count: number | null;
}

export interface FileDiff {
  rows: DiffRow[];
  /**
   * - `patch`: the whole file, with changes placed by GitHub's patch.
   * - `computed`: the whole file, diffed locally because GitHub sent no usable patch.
   * - `hunks`: only the patch's hunks; the rest of the file could not be loaded.
   * - `content`: the whole file with no change information, because GitHub sent
   *   no patch and the versions were too different to diff locally in time.
   */
  source: "patch" | "computed" | "hunks" | "content";
  gaps: DiffGap[];
  /** Row index of the first line of each contiguous block of changes. */
  changes: number[];
}

export interface DiffInput {
  status: string;
  patch: string | null;
  /** Head file text. Null when unavailable (deleted file, or failed to load). */
  headText: string | null;
  /** Base file text. Only consulted when the patch cannot be used. */
  baseText: string | null;
}

/** Lines of context GitHub includes around each change. */
const CONTEXT = 3;

/**
 * Builds the full-file view of a changed file.
 *
 * The preferred path overlays GitHub's own patch onto the head file. That
 * keeps the result consistent with what GitHub shows and, importantly, with
 * the line positions it accepts for review comments. If the patch is missing
 * or disagrees with the file content, the diff is computed locally instead.
 *
 * Returns null when there is nothing to show (no patch and no content).
 */
export function buildFileDiff(input: DiffInput): FileDiff | null {
  const hunks = input.patch ? parsePatch(input.patch) : null;
  const headLines = input.headText === null ? null : splitLines(input.headText);

  if (hunks && headLines) {
    const rows = overlay(hunks, headLines);
    if (rows) return finish(rows, "patch", []);
  }

  if (hunks && input.status === "removed") {
    const { rows, gaps } = hunksOnly(hunks);
    // A deleted file's patch normally contains every line, making the view complete.
    return finish(rows, gaps.length === 0 ? "patch" : "hunks", gaps);
  }

  const baseLines = input.baseText === null ? null : splitLines(input.baseText);
  const computed =
    headLines && (baseLines || input.status === "added")
      ? compute(baseLines ?? [], headLines)
      : baseLines && input.status === "removed"
        ? compute(baseLines, [])
        : null;
  if (computed) return finish(computed, "computed", []);

  if (hunks) {
    const { rows, gaps } = hunksOnly(hunks);
    return finish(rows, "hunks", gaps);
  }
  if (headLines) {
    return finish(
      headLines.map((text, i) => context(i + 1, i + 1, text, false)),
      "content",
      [],
    );
  }
  return null;
}

/**
 * Git numbers an empty side of a hunk by the line *before* it, so a hunk that
 * adds nothing (`+12,0`) sits after line 12 rather than at it.
 */
export function firstLine(start: number, count: number): number {
  return count === 0 ? start + 1 : start;
}

/** Places hunks into the head file. Returns null if the patch does not match the content. */
function overlay(hunks: Hunk[], headLines: string[]): DiffRow[] | null {
  const rows: DiffRow[] = [];
  let oldLine = 1;
  let newLine = 1;

  for (const hunk of hunks) {
    const newStart = firstLine(hunk.newStart, hunk.newCount);
    const oldStart = firstLine(hunk.oldStart, hunk.oldCount);
    if (newStart < newLine || newStart - 1 > headLines.length) return null;

    while (newLine < newStart) {
      rows.push(context(oldLine++, newLine, headLines[newLine - 1], false));
      newLine++;
    }
    if (oldLine !== oldStart) return null;

    for (const line of hunk.lines) {
      if (line.kind === "del") {
        rows.push({
          kind: "del",
          oldLine: oldLine++,
          newLine: null,
          text: line.text,
          commentable: true,
          ...(line.noEol ? { noEol: true as const } : {}),
        });
        continue;
      }
      if (headLines[newLine - 1] !== line.text) return null;
      if (line.kind === "add") {
        rows.push({
          kind: "add",
          oldLine: null,
          newLine: newLine++,
          text: line.text,
          commentable: true,
          ...(line.noEol ? { noEol: true as const } : {}),
        });
      } else {
        rows.push(context(oldLine++, newLine++, line.text, true));
      }
    }
  }

  while (newLine <= headLines.length) {
    rows.push(context(oldLine++, newLine, headLines[newLine - 1], false));
    newLine++;
  }
  return rows;
}

function context(oldLine: number, newLine: number, text: string, commentable: boolean): DiffRow {
  return { kind: "context", oldLine, newLine, text, commentable };
}

/** Lays out hunks alone, recording the unknown stretches between them as gaps. */
function hunksOnly(hunks: Hunk[]): { rows: DiffRow[]; gaps: DiffGap[] } {
  const rows: DiffRow[] = [];
  const gaps: DiffGap[] = [];
  let nextOld = 1;

  for (const hunk of hunks) {
    let oldLine = firstLine(hunk.oldStart, hunk.oldCount);
    let newLine = firstLine(hunk.newStart, hunk.newCount);
    if (oldLine > nextOld) gaps.push({ beforeRow: rows.length, count: oldLine - nextOld });

    for (const line of hunk.lines) {
      const noEol = line.noEol ? { noEol: true as const } : {};
      if (line.kind === "del") {
        rows.push({ kind: "del", oldLine: oldLine++, newLine: null, text: line.text, commentable: true, ...noEol });
      } else if (line.kind === "add") {
        rows.push({ kind: "add", oldLine: null, newLine: newLine++, text: line.text, commentable: true, ...noEol });
      } else {
        rows.push(context(oldLine++, newLine++, line.text, true));
      }
    }
    nextOld = oldLine;
  }

  // Whether lines follow the last hunk is unknowable from the patch alone,
  // unless the final line carries the end-of-file marker.
  const last = hunks[hunks.length - 1]?.lines.at(-1);
  if (rows.length > 0 && !last?.noEol && !endsAtFileEnd(hunks)) {
    gaps.push({ beforeRow: rows.length, count: null });
  }
  return { rows, gaps };
}

/**
 * A hunk that ends with fewer than the usual trailing context lines has
 * reached the end of the file.
 */
function endsAtFileEnd(hunks: Hunk[]): boolean {
  const lines = hunks[hunks.length - 1].lines;
  let trailing = 0;
  for (let i = lines.length - 1; i >= 0 && lines[i].kind === "context"; i--) trailing++;
  return trailing < CONTEXT;
}

/** Longest a local diff may run before the file is shown without change markers. */
const COMPUTE_TIMEOUT_MS = 1500;

/**
 * Diffs two versions of a file line by line. Returns null if the versions are
 * so different that the comparison does not finish in time.
 */
function compute(baseLines: string[], headLines: string[]): DiffRow[] | null {
  const parts = diffArrays(baseLines, headLines, { timeout: COMPUTE_TIMEOUT_MS });
  if (!parts) return null;

  const rows: DiffRow[] = [];
  let oldLine = 1;
  let newLine = 1;
  for (const part of parts) {
    for (const text of part.value) {
      if (part.added) {
        rows.push({ kind: "add", oldLine: null, newLine: newLine++, text, commentable: true });
      } else if (part.removed) {
        rows.push({ kind: "del", oldLine: oldLine++, newLine: null, text, commentable: true });
      } else {
        rows.push(context(oldLine++, newLine++, text, false));
      }
    }
  }
  // Without GitHub's hunks, assume the usual context around each change is commentable.
  let lastChange = -Infinity;
  for (let i = 0; i < rows.length; i++) {
    if (rows[i].kind !== "context") lastChange = i;
    else if (i - lastChange <= CONTEXT) rows[i].commentable = true;
  }
  let nextChange = Infinity;
  for (let i = rows.length - 1; i >= 0; i--) {
    if (rows[i].kind !== "context") nextChange = i;
    else if (nextChange - i <= CONTEXT) rows[i].commentable = true;
  }
  return rows;
}

function finish(rows: DiffRow[], source: FileDiff["source"], gaps: DiffGap[]): FileDiff {
  const changes: number[] = [];
  let i = 0;
  while (i < rows.length) {
    if (rows[i].kind === "context") {
      i++;
      continue;
    }
    const start = i;
    while (i < rows.length && rows[i].kind !== "context") i++;
    changes.push(start);
    markIntraline(rows, start, i);
  }
  return { rows, source, gaps, changes };
}

/**
 * Within one block of changes, compares all deleted and added lines together using
 * hunk-level token diffing so unchanged words that moved lines are not highlighted.
 */
function markIntraline(rows: DiffRow[], start: number, end: number) {
  const dels: DiffRow[] = [];
  const adds: DiffRow[] = [];
  for (let i = start; i < end; i++) (rows[i].kind === "del" ? dels : adds).push(rows[i]);
  if (dels.length === 0 || adds.length === 0) return;
  const ranges = intralineHunkRanges(
    dels.map((row) => row.text),
    adds.map((row) => row.text),
  );
  for (let i = 0; i < dels.length; i++) {
    if (ranges.old[i].length) dels[i].changed = ranges.old[i];
  }
  for (let i = 0; i < adds.length; i++) {
    if (ranges.new[i].length) adds[i].changed = ranges.new[i];
  }
}
