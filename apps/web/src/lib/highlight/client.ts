import { useEffect, useState } from "react";

import type { FileDiff } from "@/lib/diff/model";

import { TOKEN_KINDS, type HighlightRequest, type HighlightResponse, type LineTokens } from "./protocol";

/** Syntax tokens for both sides of a diff, addressed by row. */
export interface DiffHighlight {
  /**
   * Tokens for the row's text: the old side for deletions, the new side
   * otherwise. Undefined if the row was not tokenized.
   */
  tokens(rowIndex: number): LineTokens | undefined;
  /** CSS classes that the row's token kinds refer to. */
  classes(rowIndex: number): string[];
}

/** The CSS class colouring each token kind, by index; see `.syn-*` in globals.css. */
export const KIND_CLASSES = TOKEN_KINDS.map((kind) => (kind === "plain" ? "" : `syn-${kind}`));

/** Documents larger than this are shown without colour rather than stalling the worker. */
const MAX_CHARS = 1_500_000;
/** Background low-priority warming skips files larger than this so they don't clog the worker ahead of active files. */
const MAX_LOW_PRIORITY_CHARS = 250_000;
/** Above this size, deleted lines are tokenized in merged ±40-line windows instead of re-tokenizing the entire old file. */
const WINDOWED_OLD_SIDE_CHARS = 200_000;

type Priority = "high" | "low";

interface QueuedJob {
  id: number;
  path: string;
  texts: string[];
  resolve: (results: LineTokens[][] | null) => void;
}

let worker: Worker | null = null;
let nextId = 1;
let inFlight: QueuedJob | null = null;
const highQueue: QueuedJob[] = [];
const lowQueue: QueuedJob[] = [];

function dispatchNext(): void {
  if (inFlight) return;
  const next = highQueue.pop() ?? lowQueue.shift();
  if (!next) return;
  inFlight = next;
  getWorker().postMessage({ id: next.id, path: next.path, texts: next.texts } satisfies HighlightRequest);
}

function getWorker(): Worker {
  if (!worker) {
    worker = new Worker(new URL("./highlight.worker.ts", import.meta.url), { type: "module" });
    worker.onmessage = (event: MessageEvent<HighlightResponse>) => {
      const active = inFlight;
      inFlight = null;
      if (active && active.id === event.data.id) {
        active.resolve(event.data.results);
      }
      dispatchNext();
    };
  }
  return worker;
}

/** Each document's tokenized lines, or null if its language is unknown. */
function tokenize(path: string, texts: string[], priority: Priority): Promise<LineTokens[][] | null> {
  return new Promise((resolve) => {
    const job: QueuedJob = { id: nextId++, path, texts, resolve };
    if (priority === "high") {
      highQueue.push(job);
    } else {
      lowQueue.push(job);
    }
    dispatchNext();
  });
}

/**
 * Tokenizes disjoint line groups (such as repository search snippets) for `path` in the worker,
 * returning one `LineTokens` array per input line in order, or null if the language is unknown.
 */
export async function highlightSnippets(path: string, groups: readonly (readonly string[])[]): Promise<LineTokens[] | null> {
  if (groups.length === 0) return [];
  const texts = groups.map((group) => group.join("\n"));
  let total = 0;
  for (const text of texts) total += text.length;
  if (total > MAX_CHARS) return null;
  const result = await tokenize(path, texts, "low");
  if (!result) return null;
  const out: LineTokens[] = [];
  for (let i = 0; i < groups.length; i++) {
    const lines = result[i];
    if (lines && lines.length === groups[i].length) {
      out.push(...lines);
    } else {
      for (let j = 0; j < groups[i].length; j++) out.push([]);
    }
  }
  return out;
}

const cache = new WeakMap<FileDiff, Promise<DiffHighlight | null>>();
/** Resolved highlights, allowing synchronous first-frame rendering without an uncolored flash or extra render. */
const resolvedCache = new WeakMap<FileDiff, DiffHighlight | null>();

/**
 * Tokenizes both sides of a diff. Each side is highlighted as a whole document
 * so that multi-line constructs (strings, comments) colour correctly; deleted
 * lines therefore need the old document, reassembled here from the rows.
 */
function highlightDiff(path: string, diff: FileDiff, priority: Priority = "high"): Promise<DiffHighlight | null> {
  const cached = cache.get(diff);
  if (cached) {
    // If a low-priority prefetch is still queued, promote it when the user opens this file.
    if (priority === "high" && !resolvedCache.has(diff)) {
      const idx = lowQueue.findIndex((job) => job.path === path);
      if (idx !== -1) {
        const [job] = lowQueue.splice(idx, 1);
        highQueue.push(job);
      }
    }
    return cached;
  }

  const oldRowIndices: number[] = [];
  const newLines: string[] = [];
  const newPosition = new Int32Array(diff.rows.length).fill(-1);
  let chars = 0;
  let oldChars = 0;
  let hasDeletions = false;
  diff.rows.forEach((row, i) => {
    if (row.kind !== "add") {
      oldRowIndices.push(i);
      oldChars += row.text.length + 1;
      if (row.kind === "del") hasDeletions = true;
    }
    if (row.kind !== "del") {
      newPosition[i] = newLines.length;
      newLines.push(row.text);
    }
    chars += row.text.length;
  });

  if (priority === "low" && chars > MAX_LOW_PRIORITY_CHARS) {
    return Promise.resolve(null);
  }

  let promise: Promise<DiffHighlight | null>;
  if (chars > MAX_CHARS) {
    promise = Promise.resolve(null);
  } else if (!hasDeletions) {
    promise = tokenize(path, [newLines.join("\n")], priority).then((result) => {
      if (!result) return null;
      const [newSide] = result;
      return {
        tokens(rowIndex) {
          return newSide?.[newPosition[rowIndex]];
        },
        classes: () => KIND_CLASSES,
      };
    });
  } else if (oldChars > WINDOWED_OLD_SIDE_CHARS) {
    // For large files, tokenize merged ±40-line windows around deletions instead of the entire old file.
    const pad = 40;
    const windows: [number, number][] = [];
    for (let pos = 0; pos < oldRowIndices.length; pos++) {
      if (diff.rows[oldRowIndices[pos]].kind !== "del") continue;
      const start = Math.max(0, pos - pad);
      const end = Math.min(oldRowIndices.length, pos + pad + 1);
      const last = windows[windows.length - 1];
      if (last && start <= last[1]) last[1] = Math.max(last[1], end);
      else windows.push([start, end]);
    }
    const texts = [
      newLines.join("\n"),
      ...windows.map(([start, end]) => {
        const lines: string[] = [];
        for (let pos = start; pos < end; pos++) lines.push(diff.rows[oldRowIndices[pos]].text);
        return lines.join("\n");
      }),
    ];
    promise = tokenize(path, texts, priority).then((result) => {
      if (!result) return null;
      const [newSide, ...windowSides] = result;
      const deletedTokens = new Map<number, LineTokens>();
      windows.forEach(([start, end], w) => {
        const tokens = windowSides[w];
        if (!tokens) return;
        for (let pos = start; pos < end; pos++) {
          const rowIndex = oldRowIndices[pos];
          if (diff.rows[rowIndex].kind === "del") {
            const lineTokens = tokens[pos - start];
            if (lineTokens) deletedTokens.set(rowIndex, lineTokens);
          }
        }
      });
      return {
        tokens(rowIndex) {
          if (diff.rows[rowIndex].kind === "del") return deletedTokens.get(rowIndex);
          return newSide?.[newPosition[rowIndex]];
        },
        classes: () => KIND_CLASSES,
      };
    });
  } else {
    const oldPosition = new Int32Array(diff.rows.length).fill(-1);
    const oldLines: string[] = [];
    for (const rowIndex of oldRowIndices) {
      oldPosition[rowIndex] = oldLines.length;
      oldLines.push(diff.rows[rowIndex].text);
    }
    promise = tokenize(path, [newLines.join("\n"), oldLines.join("\n")], priority).then((result) => {
      if (!result) return null;
      const [newSide, oldSide] = result;
      return {
        tokens(rowIndex) {
          const isDeletion = diff.rows[rowIndex].kind === "del";
          const position = (isDeletion ? oldPosition : newPosition)[rowIndex];
          return (isDeletion ? oldSide : newSide)?.[position];
        },
        classes: () => KIND_CLASSES,
      };
    });
  }
  const tracked = promise.then((value) => {
    resolvedCache.set(diff, value);
    return value;
  });
  cache.set(diff, tracked);
  return tracked;
}

/** Warms syntax highlighting for a diff in the background at low priority behind the active file. */
export function prefetchHighlight(path: string, diff: FileDiff): void {
  if (typeof Worker === "undefined") return;
  void highlightDiff(path, diff, "low");
}

/** Syntax highlighting for a diff. Immediate when already warmed, else null until tokens arrive. */
export function useDiffHighlight(path: string, diff: FileDiff | null): DiffHighlight | null {
  const ready = diff && resolvedCache.has(diff) ? (resolvedCache.get(diff) ?? null) : undefined;
  const [state, setState] = useState<{ diff: FileDiff; highlight: DiffHighlight | null } | null>(null);

  useEffect(() => {
    if (!diff || resolvedCache.has(diff)) return;
    let cancelled = false;
    highlightDiff(path, diff, "high").then((highlight) => {
      if (!cancelled) setState({ diff, highlight });
    });
    return () => {
      cancelled = true;
    };
  }, [path, diff]);

  if (ready !== undefined) return ready;
  // Tokens for a previous diff must not be applied to the current one.
  return state && state.diff === diff ? state.highlight : null;
}
