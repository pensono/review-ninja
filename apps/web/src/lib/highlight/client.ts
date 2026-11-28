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
const KIND_CLASSES = TOKEN_KINDS.map((kind) => (kind === "plain" ? "" : `syn-${kind}`));

/** Documents larger than this are shown without colour rather than stalling the worker. */
const MAX_CHARS = 1_500_000;

let worker: Worker | null = null;
let nextId = 1;
const pending = new Map<number, (response: HighlightResponse) => void>();

function getWorker(): Worker {
  if (!worker) {
    worker = new Worker(new URL("./highlight.worker.ts", import.meta.url), { type: "module" });
    worker.onmessage = (event: MessageEvent<HighlightResponse>) => {
      pending.get(event.data.id)?.(event.data);
      pending.delete(event.data.id);
    };
  }
  return worker;
}

/** Each document's tokenized lines, or null if its language is unknown. */
function tokenize(path: string, texts: string[]): Promise<LineTokens[][] | null> {
  return new Promise((resolve) => {
    const id = nextId++;
    pending.set(id, (response) => resolve(response.results));
    getWorker().postMessage({ id, path, texts } satisfies HighlightRequest);
  });
}

const cache = new WeakMap<FileDiff, Promise<DiffHighlight | null>>();

/**
 * Tokenizes both sides of a diff. Each side is highlighted as a whole document
 * so that multi-line constructs (strings, comments) colour correctly; deleted
 * lines therefore need the old document, reassembled here from the rows.
 */
function highlightDiff(path: string, diff: FileDiff): Promise<DiffHighlight | null> {
  const cached = cache.get(diff);
  if (cached) return cached;

  const oldLines: string[] = [];
  const newLines: string[] = [];
  const oldPosition = new Int32Array(diff.rows.length).fill(-1);
  const newPosition = new Int32Array(diff.rows.length).fill(-1);
  let chars = 0;
  diff.rows.forEach((row, i) => {
    if (row.kind !== "add") {
      oldPosition[i] = oldLines.length;
      oldLines.push(row.text);
    }
    if (row.kind !== "del") {
      newPosition[i] = newLines.length;
      newLines.push(row.text);
    }
    chars += row.text.length;
  });

  const hasDeletions = diff.rows.some((row) => row.kind === "del");
  const promise: Promise<DiffHighlight | null> =
    chars > MAX_CHARS
      ? Promise.resolve(null)
      : tokenize(path, hasDeletions ? [newLines.join("\n"), oldLines.join("\n")] : [newLines.join("\n")]).then(
          (result) => {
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
          },
        );
  cache.set(diff, promise);
  return promise;
}

/** Syntax highlighting for a diff. Null until tokens are ready, or if the language is unknown. */
export function useDiffHighlight(path: string, diff: FileDiff | null): DiffHighlight | null {
  const [state, setState] = useState<{ diff: FileDiff; highlight: DiffHighlight | null } | null>(
    null,
  );

  useEffect(() => {
    if (!diff) return;
    let cancelled = false;
    highlightDiff(path, diff).then((highlight) => {
      if (!cancelled) setState({ diff, highlight });
    });
    return () => {
      cancelled = true;
    };
  }, [path, diff]);

  // Tokens for a previous diff must not be applied to the current one.
  return state && state.diff === diff ? state.highlight : null;
}
