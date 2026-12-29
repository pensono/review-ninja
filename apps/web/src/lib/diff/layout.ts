import type { DiffSide, ReviewThread } from "@/lib/github/types";

import type { DiffRow, FileDiff } from "./model";

export type ViewMode = "unified" | "split";

export type CommentDisplayStyle = "floating" | "inline";

/** An open review thread displayed as a floating window over the diff. */
export interface FloatingThread {
  thread: ReviewThread;
  /** Row index in `FileDiff.rows` that the thread is anchored to, or null for outdated / whole-file threads. */
  rowIndex: number | null;
  /** Start row index for multi-line threads when available in the diff. */
  startRowIndex: number | null;
  side: DiffSide;
}

/** A row together with its index in `FileDiff.rows`. */
export interface Cell {
  row: DiffRow;
  index: number;
}

/** Where a new comment is being written: a line, or a range ending at it. */
export interface ComposerAnchor {
  /** Row the composer sits under; the last line of the commented range. */
  rowIndex: number;
  /** First row of a multi-line range. Equal to `rowIndex` for a single line. */
  startRowIndex: number;
  side: DiffSide;
}

export type DisplayItem =
  | { type: "line"; key: string; cell: Cell }
  | { type: "pair"; key: string; left: Cell | null; right: Cell | null }
  | { type: "fold"; key: string; foldId: number; count: number }
  | { type: "gap"; key: string; count: number | null }
  | {
      type: "thread";
      key: string;
      thread: ReviewThread;
      side: DiffSide;
      /** Not attached to a visible line: outdated, or about the whole file. */
      detached: boolean;
    }
  /** `anchor` is null when the new comment is about the whole file. */
  | { type: "composer"; key: string; anchor: ComposerAnchor | null };

export interface LayoutInput {
  diff: FileDiff;
  mode: ViewMode;
  /** Hide long runs of unchanged lines behind expandable folds. */
  collapseUnchanged: boolean;
  /** Folds the user has opened, identified by `foldId`. */
  expandedFolds: ReadonlySet<number>;
  threads: readonly ReviewThread[];
  /** Ids of threads shown only as a mark on their line, until opened. */
  collapsedThreads?: ReadonlySet<string>;
  /** Where a comment is being written; `"file"` for a comment on the whole file. */
  composer: ComposerAnchor | "file" | null;
  /** Render open conversations and the comment composer as floating windows instead of inline rows. */
  floatingComments?: boolean;
  /** Anchor threads by excerpt / nearest line when the diff does not match the PR head exactly. */
  approximateThreads?: boolean;
}

export interface ChangeBlock {
  first: number;
  last: number;
}

export interface ChangeBlockBounds {
  top: number;
  bottom: number;
}

export interface ChangeJumpTarget {
  index: number;
  scrollY: number;
}

export interface Layout {
  items: DisplayItem[];
  /** Index in `items` of the first line of each block of changes. */
  changeItems: number[];
  /** Inclusive index range in `items` covering each block of changes. */
  changeBlocks: ChangeBlock[];
  /** For each row, the index of the item showing it, or -1 while folded away. */
  rowToItem: Int32Array;
  /**
   * Threads that could not be placed on a line: outdated, or on the whole
   * file. They are listed first in `items`, ahead of the code.
   */
  unanchored: ReviewThread[];
  /**
   * Collapsed threads on a line, by the row they belong to. They take no item
   * of their own; the line shows a mark that opens them.
   */
  collapsedThreads: Map<number, ReviewThread[]>;
  /**
   * Expanded threads anchored to a line while floating comments are enabled.
   * They take no inline row, but their line still shows a gutter mark and ruler tick.
   */
  openRowThreads: Map<number, ReviewThread[]>;
  /** Expanded threads rendered as floating windows over the diff. */
  floatingThreads: FloatingThread[];
  /** Active comment composer rendered as a floating window when floating comments are enabled. */
  floatingComposer: ComposerAnchor | "file" | null;
}

/** Unchanged lines kept visible around each change when collapsing. */
const CONTEXT = 3;
/** Folding fewer lines than this hides too little to be worth a click. */
const MIN_FOLD = 4;

/** Finds the row a thread's line refers to. Returns -1 if it is not in the diff. */
export function threadRow(
  diff: FileDiff,
  thread: ReviewThread,
  index?: RowIndex,
  approximate = false,
): number {
  const lookup = index ?? indexRows(diff);
  if (approximate) return approximateAnchor(diff, thread, lookup)?.row ?? -1;
  if (thread.line === null || thread.subjectType === "FILE") return -1;
  const map = thread.side === "LEFT" ? lookup.byOldLine : lookup.byNewLine;
  return map.get(thread.line) ?? -1;
}

function threadStartRow(diff: FileDiff, thread: ReviewThread, index: RowIndex): number | null {
  if (thread.startLine === null || thread.subjectType === "FILE") return null;
  const side = thread.startSide ?? thread.side;
  const map = side === "LEFT" ? index.byOldLine : index.byNewLine;
  return map.get(thread.startLine) ?? null;
}

function rowLineOf(row: DiffRow, side: DiffSide): number | null {
  return side === "LEFT" ? row.oldLine : row.newLine;
}

/**
 * Best-effort row placement when the displayed diff differs from the PR head: matches the thread's code
 * excerpt (and preceding context) first so comments follow shifted or rewritten lines, then falls back to
 * the closest line number in the diff.
 */
function approximateAnchor(
  diff: FileDiff,
  thread: ReviewThread,
  index: RowIndex,
): { row: number; startRow: number | null } | null {
  const { rows } = diff;
  if (thread.subjectType === "FILE" || rows.length === 0) return null;
  const side = thread.side;
  const excerpt = thread.excerpt ?? [];
  let targetLine = thread.line;
  if (targetLine === null) {
    for (let i = excerpt.length - 1; i >= 0; i--) {
      if (excerpt[i].commented && excerpt[i].number !== null) {
        targetLine = excerpt[i].number;
        break;
      }
    }
    if (targetLine === null && excerpt.length > 0) targetLine = excerpt[excerpt.length - 1].number;
  }
  const sideRows = side === "LEFT" ? index.oldRows : index.newRows;

  if (excerpt.length > 0 && sideRows.length > 0) {
    const sideExcerpt = excerpt.filter((entry) => (side === "LEFT" ? entry.kind !== "add" : entry.kind !== "del"));
    if (sideExcerpt.length > 0) {
      // Pass 1: match the commented anchor line plus any preceding context lines.
      const anchorText = sideExcerpt[sideExcerpt.length - 1].text.trim();
      if (anchorText.length > 0) {
        let best: { pos: number; context: number; dist: number } | null = null;
        let matches = 0;
        for (let pos = 0; pos < sideRows.length; pos++) {
          if (rows[sideRows[pos]].text.trim() !== anchorText) continue;
          matches++;
          let context = 0;
          const maxBack = Math.min(sideExcerpt.length - 1, pos);
          for (let k = 1; k <= maxBack; k++) {
            const want = sideExcerpt[sideExcerpt.length - 1 - k].text.trim();
            const got = rows[sideRows[pos - k]].text.trim();
            if (want === got) {
              if (want.length > 0) context++;
            } else {
              break;
            }
          }
          const line = rowLineOf(rows[sideRows[pos]], side);
          const dist = targetLine !== null && line !== null ? Math.abs(line - targetLine) : 0;
          if (!best || context > best.context || (context === best.context && dist < best.dist)) {
            best = { pos, context, dist };
          }
        }
        if (
          best &&
          (best.context >= 1 ||
            best.dist === 0 ||
            (anchorText.length >= 4 && (matches === 1 || best.dist <= 100)))
        ) {
          const anchorRow = sideRows[best.pos];
          const startRow =
            thread.line !== null &&
            thread.startLine !== null &&
            thread.startLine <= thread.line &&
            (thread.startSide ?? side) === side
              ? sideRows[Math.max(0, best.pos - (thread.line - thread.startLine))]
              : null;
          return { row: anchorRow, startRow };
        }
      }

      // Pass 2: anchor line itself was edited — match a nearby context line above it.
      for (let offset = 1; offset < sideExcerpt.length; offset++) {
        const ctxText = sideExcerpt[sideExcerpt.length - 1 - offset].text.trim();
        if (ctxText.length < 4) continue;
        const expectedLine = targetLine !== null ? targetLine - offset : null;
        let best: { pos: number; context: number; dist: number } | null = null;
        let matches = 0;
        for (let pos = 0; pos < sideRows.length; pos++) {
          if (rows[sideRows[pos]].text.trim() !== ctxText) continue;
          matches++;
          let context = 0;
          const maxBack = Math.min(sideExcerpt.length - 1 - offset, pos);
          for (let k = 1; k <= maxBack; k++) {
            const want = sideExcerpt[sideExcerpt.length - 1 - offset - k].text.trim();
            const got = rows[sideRows[pos - k]].text.trim();
            if (want === got) {
              if (want.length > 0) context++;
            } else {
              break;
            }
          }
          const line = rowLineOf(rows[sideRows[pos]], side);
          const dist = expectedLine !== null && line !== null ? Math.abs(line - expectedLine) : 0;
          if (!best || context > best.context || (context === best.context && dist < best.dist)) {
            best = { pos, context, dist };
          }
        }
        if (best && (best.context >= 1 || matches === 1 || best.dist <= 60)) {
          const anchorPos = Math.min(best.pos + offset, sideRows.length - 1);
          return { row: sideRows[anchorPos], startRow: null };
        }
      }
    }
  }

  // Fallback: exact line if present, otherwise closest line number in the diff.
  if (targetLine === null) return null;
  const exact = (side === "LEFT" ? index.byOldLine : index.byNewLine).get(targetLine);
  if (exact !== undefined) return { row: exact, startRow: threadStartRow(diff, thread, index) };
  if (sideRows.length > 0) {
    let bestRow = sideRows[0];
    let bestDist = Infinity;
    for (const rowIndex of sideRows) {
      const line = rowLineOf(rows[rowIndex], side);
      if (line === null) continue;
      const dist = Math.abs(line - targetLine);
      if (dist < bestDist) {
        bestDist = dist;
        bestRow = rowIndex;
      }
    }
    return { row: bestRow, startRow: null };
  }
  let bestRow = 0;
  let bestDist = Infinity;
  for (let rowIndex = 0; rowIndex < rows.length; rowIndex++) {
    const line = rows[rowIndex].newLine ?? rows[rowIndex].oldLine ?? 1;
    const dist = Math.abs(line - targetLine);
    if (dist < bestDist) {
      bestDist = dist;
      bestRow = rowIndex;
    }
  }
  return { row: bestRow, startRow: null };
}

interface RowIndex {
  byOldLine: Map<number, number>;
  byNewLine: Map<number, number>;
  oldRows: number[];
  newRows: number[];
}

function indexRows(diff: FileDiff): RowIndex {
  const byOldLine = new Map<number, number>();
  const byNewLine = new Map<number, number>();
  const oldRows: number[] = [];
  const newRows: number[] = [];
  diff.rows.forEach((row, i) => {
    if (row.oldLine !== null) {
      byOldLine.set(row.oldLine, i);
      oldRows.push(i);
    }
    if (row.newLine !== null) {
      byNewLine.set(row.newLine, i);
      newRows.push(i);
    }
  });
  return { byOldLine, byNewLine, oldRows, newRows };
}

/** A unit is what occupies one visual line: one row, or a left/right pair in split view. */
interface Unit {
  left: Cell | null;
  right: Cell | null;
  context: boolean;
}

function units(rows: DiffRow[], mode: ViewMode): Unit[] {
  const out: Unit[] = [];
  let i = 0;
  while (i < rows.length) {
    const row = rows[i];
    if (row.kind === "context") {
      const cell = { row, index: i };
      out.push({ left: cell, right: cell, context: true });
      i++;
      continue;
    }
    if (mode === "unified") {
      const cell = { row, index: i };
      out.push({
        left: row.kind === "del" ? cell : null,
        right: row.kind === "add" ? cell : null,
        context: false,
      });
      i++;
      continue;
    }
    // Split view: line up the block's deletions against its additions.
    const dels: Cell[] = [];
    const adds: Cell[] = [];
    while (i < rows.length && rows[i].kind !== "context") {
      (rows[i].kind === "del" ? dels : adds).push({ row: rows[i], index: i });
      i++;
    }
    const height = Math.max(dels.length, adds.length);
    for (let k = 0; k < height; k++) {
      out.push({ left: dels[k] ?? null, right: adds[k] ?? null, context: false });
    }
  }
  return out;
}

/** Marks every row within `CONTEXT` rows of an interesting one. */
function keepAround(interesting: Uint8Array): Uint8Array {
  const keep = new Uint8Array(interesting.length);
  let last = -Infinity;
  for (let i = 0; i < interesting.length; i++) {
    if (interesting[i]) last = i;
    if (i - last <= CONTEXT) keep[i] = 1;
  }
  let next = Infinity;
  for (let i = interesting.length - 1; i >= 0; i--) {
    if (interesting[i]) next = i;
    if (next - i <= CONTEXT) keep[i] = 1;
  }
  return keep;
}

export function buildLayout(input: LayoutInput): Layout {
  const { diff, mode } = input;
  const floatingComments = input.floatingComments ?? false;
  const composer = input.composer === "file" ? null : input.composer;
  const { rows } = diff;

  // Group anchored threads by the row they follow. Only index line numbers when threads exist.
  const threadsByRow = new Map<number, ReviewThread[]>();
  const collapsedThreads = new Map<number, ReviewThread[]>();
  const openRowThreads = new Map<number, ReviewThread[]>();
  const floatingThreads: FloatingThread[] = [];
  const unanchored: ReviewThread[] = [];
  if (input.threads.length > 0) {
    const index = indexRows(diff);
    const approximate = input.approximateThreads ?? false;
    for (const thread of input.threads) {
      const placement = approximate
        ? approximateAnchor(diff, thread, index)
        : (() => {
            const exact = threadRow(diff, thread, index);
            return exact === -1 ? null : { row: exact, startRow: threadStartRow(diff, thread, index) };
          })();
      if (placement === null) {
        unanchored.push(thread);
        if (floatingComments && !input.collapsedThreads?.has(thread.id)) {
          floatingThreads.push({
            thread,
            rowIndex: null,
            startRowIndex: null,
            side: thread.side,
          });
        }
        continue;
      }
      const { row } = placement;
      if (input.collapsedThreads?.has(thread.id)) {
        const list = collapsedThreads.get(row);
        if (list) list.push(thread);
        else collapsedThreads.set(row, [thread]);
      } else if (floatingComments) {
        const list = openRowThreads.get(row);
        if (list) list.push(thread);
        else openRowThreads.set(row, [thread]);
        floatingThreads.push({
          thread,
          rowIndex: row,
          startRowIndex: placement.startRow,
          side: thread.side,
        });
      } else {
        const list = threadsByRow.get(row);
        if (list) list.push(thread);
        else threadsByRow.set(row, [thread]);
      }
    }
  }

  const floatingComposer = floatingComments ? input.composer : null;

  // Rows that must stay visible when collapsing: changes and anything with a
  // conversation attached, plus a little context around each.
  let keep: Uint8Array | null = null;
  if (input.collapseUnchanged) {
    const interesting = new Uint8Array(rows.length);
    rows.forEach((row, i) => {
      if (row.kind !== "context") interesting[i] = 1;
    });
    for (const row of threadsByRow.keys()) interesting[row] = 1;
    for (const row of collapsedThreads.keys()) interesting[row] = 1;
    for (const row of openRowThreads.keys()) interesting[row] = 1;
    if (composer) {
      for (let i = composer.startRowIndex; i <= composer.rowIndex; i++) interesting[i] = 1;
    }
    keep = keepAround(interesting);
  }

  const gapsBefore = new Map(diff.gaps.map((gap) => [gap.beforeRow, gap.count]));
  const items: DisplayItem[] = [];
  // In floating mode, collapsed unanchored threads stay listed at the top so they can be reopened;
  // expanded ones float over the diff instead of pushing code down.
  const inlineUnanchored = floatingComments
    ? unanchored.filter((thread) => input.collapsedThreads?.has(thread.id))
    : unanchored;
  for (const thread of inlineUnanchored) {
    items.push({ type: "thread", key: `thread:${thread.id}`, thread, side: thread.side, detached: true });
  }
  if (!floatingComments && input.composer === "file") {
    items.push({ type: "composer", key: "composer", anchor: null });
  }
  const rowToItem = new Int32Array(rows.length).fill(-1);
  const all = units(rows, mode);

  const pushGap = (beforeRow: number) => {
    if (gapsBefore.has(beforeRow)) {
      items.push({ type: "gap", key: `gap:${beforeRow}`, count: gapsBefore.get(beforeRow) ?? null });
    }
  };

  const emit = (unit: Unit) => {
    const first = (unit.left ?? unit.right)!;
    const itemIndex = items.length;
    if (mode === "unified") {
      items.push({ type: "line", key: `row:${first.index}`, cell: first });
    } else {
      items.push({ type: "pair", key: `row:${first.index}`, left: unit.left, right: unit.right });
    }

    // In split view a context row is one cell shown on both sides.
    const cells = unit.left === unit.right ? [unit.left!] : [unit.left, unit.right];
    for (const cell of cells) {
      if (cell) rowToItem[cell.index] = itemIndex;
    }
    if (!floatingComments) {
      for (const cell of cells) {
        if (!cell) continue;
        for (const thread of threadsByRow.get(cell.index) ?? []) {
          items.push({
            type: "thread",
            key: `thread:${thread.id}`,
            thread,
            side: thread.side,
            detached: false,
          });
        }
        if (composer && composer.rowIndex === cell.index) {
          items.push({ type: "composer", key: "composer", anchor: composer });
        }
      }
    }
  };

  let u = 0;
  while (u < all.length) {
    const unit = all[u];
    const first = (unit.left ?? unit.right)!;
    pushGap(first.index);

    if (!keep || !unit.context || keep[first.index]) {
      emit(unit);
      u++;
      continue;
    }

    // A run of unchanged rows that nothing requires to be visible.
    let end = u + 1;
    while (
      end < all.length &&
      all[end].context &&
      !keep[all[end].left!.index] &&
      // A gap marks unknown content, so a fold must not run across it.
      !gapsBefore.has(all[end].left!.index)
    ) {
      end++;
    }
    if (end - u >= MIN_FOLD && !input.expandedFolds.has(first.index)) {
      items.push({ type: "fold", key: `fold:${first.index}`, foldId: first.index, count: end - u });
    } else {
      for (let k = u; k < end; k++) emit(all[k]);
    }
    u = end;
  }
  pushGap(rows.length);

  const changeItems: number[] = [];
  const changeBlocks: ChangeBlock[] = [];
  for (const start of diff.changes) {
    let end = start;
    while (end < rows.length && rows[end].kind !== "context") end++;
    let first = Infinity;
    let last = -1;
    for (let row = start; row < end; row++) {
      const item = rowToItem[row];
      if (item === -1) continue;
      if (item < first) first = item;
      if (item > last) last = item;
    }
    if (last === -1) continue;
    const prev = changeBlocks[changeBlocks.length - 1];
    if (prev && prev.first === first) {
      prev.last = Math.max(prev.last, last);
    } else {
      changeItems.push(first);
      changeBlocks.push({ first, last });
    }
  }

  return {
    items,
    changeItems,
    changeBlocks,
    rowToItem,
    unanchored,
    collapsedThreads,
    openRowThreads,
    floatingThreads,
    floatingComposer,
  };
}

/**
 * Computes the target scroll offset for a change block:
 * - Centered in the viewport when the block fits within the middle half (`height <= viewportHeight / 2`).
 * - Top aligned a quarter of the way down the viewport (`top - viewportHeight / 4`) when it extends beyond the middle half.
 */
export function scrollOffsetForBlock(
  block: ChangeBlockBounds,
  viewportHeight: number,
  maxScrollY: number,
): number {
  const blockHeight = block.bottom - block.top;
  const raw =
    blockHeight > viewportHeight * 0.5
      ? block.top - viewportHeight * 0.25
      : (block.top + block.bottom - viewportHeight) / 2;
  return Math.min(Math.max(0, raw), Math.max(0, maxScrollY));
}

/**
 * Finds the next (`direction = 1`) or previous (`direction = -1`) change block that is not
 * fully contained inside the middle half `[viewportTop + H/4, viewportTop + 3H/4]` of the screen.
 */
export function findChangeJump(
  blocks: readonly ChangeBlockBounds[],
  viewportTop: number,
  viewportHeight: number,
  maxScrollY: number,
  direction: 1 | -1,
): ChangeJumpTarget | null {
  if (blocks.length === 0 || viewportHeight <= 0) return null;
  const eps = 1;
  const middleTop = viewportTop + viewportHeight * 0.25;
  const middleBottom = viewportTop + viewportHeight * 0.75;

  if (direction > 0) {
    for (let index = 0; index < blocks.length; index++) {
      const block = blocks[index];
      if (block.top <= middleTop + eps || block.bottom <= middleBottom + eps) continue;
      const scrollY = scrollOffsetForBlock(block, viewportHeight, maxScrollY);
      if (scrollY > viewportTop + eps) return { index, scrollY };
    }
    return null;
  }

  for (let index = blocks.length - 1; index >= 0; index--) {
    const block = blocks[index];
    if (block.top >= middleTop - eps) continue;
    const scrollY = scrollOffsetForBlock(block, viewportHeight, maxScrollY);
    if (scrollY < viewportTop - eps) return { index, scrollY };
  }
  return null;
}
