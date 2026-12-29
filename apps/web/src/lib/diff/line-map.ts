import type { ChangedFile, ReviewThread } from "@/lib/github/types";

import { firstLine, type FileDiff } from "./model";
import { parsePatch, type Hunk } from "./patch";

/** Follows a file's lines through a patch, from the version before it to the version after, and back. */
export class LineMap {
  /** The map of a file the patch leaves alone. */
  static readonly unchanged = new LineMap([]);

  private constructor(private readonly hunks: readonly Hunk[]) {}

  /** Null when the patch is not usable. */
  static of(patch: string): LineMap | null {
    const hunks = parsePatch(patch);
    return hunks ? new LineMap(hunks) : null;
  }

  /** Where a line before the patch is after it. Null when the patch changes it. */
  forward(line: number): number | null {
    return this.follow(line, true);
  }

  /** Where a line after the patch was before it. Null when the patch changes it. */
  backward(line: number): number | null {
    return this.follow(line, false);
  }

  /** Nearest line before the patch corresponding to a line after it, even when the patch added or changed it. */
  backwardNearest(line: number): number {
    let shift = 0;
    for (const hunk of this.hunks) {
      let from = firstLine(hunk.newStart, hunk.newCount);
      let to = firstLine(hunk.oldStart, hunk.oldCount);
      if (line < from) return Math.max(1, line + shift);
      for (const hunkLine of hunk.lines) {
        if (hunkLine.kind === "context") {
          if (from === line) return Math.max(1, to);
          from++;
          to++;
        } else if (hunkLine.kind === "add") {
          if (from === line) return Math.max(1, to);
          from++;
        } else {
          to++;
        }
      }
      shift = to - from;
    }
    return Math.max(1, line + shift);
  }

  private follow(line: number, forward: boolean): number | null {
    let shift = 0;
    for (const hunk of this.hunks) {
      let from = forward ? firstLine(hunk.oldStart, hunk.oldCount) : firstLine(hunk.newStart, hunk.newCount);
      let to = forward ? firstLine(hunk.newStart, hunk.newCount) : firstLine(hunk.oldStart, hunk.oldCount);
      if (line < from) return line + shift;
      for (const hunkLine of hunk.lines) {
        if (hunkLine.kind === "context") {
          if (from === line) return to;
          from++;
          to++;
        } else if ((hunkLine.kind === "del") === forward) {
          if (from === line) return null;
          from++;
        } else {
          to++;
        }
      }
      shift = to - from;
    }
    return line + shift;
  }
}

/** The lines of a file's head version that its patch in a pull request takes comments on. */
export function commentableHeadLines(patch: string): Set<number> | null {
  const hunks = parsePatch(patch);
  if (!hunks) return null;
  const lines = new Set<number>();
  for (const hunk of hunks) {
    let line = firstLine(hunk.newStart, hunk.newCount);
    for (const hunkLine of hunk.lines) if (hunkLine.kind !== "del") lines.add(line++);
  }
  return lines;
}

/**
 * Carries comments between a run of commits' diff of a file and the pull
 * request's. GitHub places every comment on the pull request's head, so a new
 * line of the run takes one only while later commits leave it alone, and only
 * where the pull request's diff reaches.
 */
export class RunLines {
  constructor(
    /** The file's path at the pull request's head. */
    readonly headPath: string,
    private readonly toHead: LineMap,
    private readonly commentable: ReadonlySet<number>,
  ) {}

  /** The pull request's head line that a line of the run's head is, when it takes comments. */
  headLine(line: number): number | null {
    const head = this.toHead.forward(line);
    return head !== null && this.commentable.has(head) ? head : null;
  }

  /** A conversation moved onto the run's lines. Null when its lines are not in the run's head. */
  place(thread: ReviewThread): ReviewThread | null {
    if (thread.subjectType === "FILE") return thread;
    if (thread.side !== "RIGHT" || thread.line === null) return null;
    const line = this.toHead.backward(thread.line);
    if (line === null) return null;
    const startLine =
      thread.startSide === "LEFT" || thread.startLine === null ? null : this.toHead.backward(thread.startLine);
    return { ...thread, line, startLine };
  }

  /** A conversation moved onto the run's nearest lines so it stays visible even if later commits edited it. */
  placeApproximate(thread: ReviewThread): ReviewThread {
    if (thread.subjectType === "FILE") return thread;
    if (thread.side !== "RIGHT" || thread.line === null) return thread;
    const line = this.toHead.backwardNearest(thread.line);
    let startLine: number | null = null;
    if (thread.startSide !== "LEFT" && thread.startLine !== null) {
      const mappedStart = this.toHead.backwardNearest(thread.startLine);
      startLine = mappedStart <= line ? mappedStart : null;
    }
    return { ...thread, line, startLine };
  }
}

/**
 * How a run of commits' version of a file lines up with the pull request's head.
 * `later` lists the files changed after the run, up to the pull request's head,
 * and is null when the run ends there. Returns null when the file is not at the
 * head or its lines cannot be followed there.
 */
export function runLines(
  path: string,
  pullFiles: readonly ChangedFile[],
  later: readonly ChangedFile[] | null,
  laterComplete: boolean,
): RunLines | null {
  let headPath = path;
  let toHead = LineMap.unchanged;
  if (later) {
    const changed = later.find(
      (file) => file.previousPath === path || (file.path === path && file.previousPath === null),
    );
    if (changed) {
      if (changed.status === "removed") return null;
      headPath = changed.path;
      if (changed.patch !== null) {
        const map = LineMap.of(changed.patch);
        if (!map) return null;
        toHead = map;
      } else if (changed.additions + changed.deletions > 0) {
        return null;
      }
    } else if (!laterComplete) {
      return null;
    }
  }
  const patch = pullFiles.find((file) => file.path === headPath)?.patch;
  const commentable = patch ? commentableHeadLines(patch) : null;
  return commentable ? new RunLines(headPath, toHead, commentable) : null;
}

/** A run's diff of a file, taking comments only on the lines that carry over to the pull request's head. */
export function withRunComments(diff: FileDiff, run: RunLines | null): FileDiff {
  return {
    ...diff,
    rows: diff.rows.map((row) => {
      const commentable = run !== null && row.newLine !== null && run.headLine(row.newLine) !== null;
      return commentable === row.commentable ? row : { ...row, commentable };
    }),
  };
}
