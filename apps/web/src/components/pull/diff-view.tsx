"use client";

import { useVirtualizer } from "@tanstack/react-virtual";
import { ChevronsUpDown } from "lucide-react";
import {
  memo,
  useCallback,
  useEffect,
  useImperativeHandle,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  type ReactNode,
  type Ref,
} from "react";

import { EMPTY_QUERY } from "@/components/query-input";
import { sendToCursorChat, type CursorChatTarget } from "@/lib/cursor-chat";
import { changeRows, firstChangeToShow } from "@/lib/diff/first-change";
import type { Range } from "@/lib/diff/intraline";
import {
  buildLayout,
  threadRow,
  type ComposerAnchor,
  type DisplayItem,
  type ViewMode,
} from "@/lib/diff/layout";
import type { RunLines } from "@/lib/diff/line-map";
import type { DiffRow, FileDiff } from "@/lib/diff/model";
import {
  activeStickyHeader,
  clampStickyMaxLines,
  computeStickyScopes,
  type StickyHeaderState,
  type StickyRowRect,
} from "@/lib/diff/sticky-scopes";
import type { DiffSide, PullDetail, PullRef, ReviewThread } from "@/lib/github/types";
import { useDiffHighlight } from "@/lib/highlight/client";
import { setPrefs, usePrefs } from "@/lib/prefs";
import type { PullActions } from "@/lib/pull-hooks";
import { compileQuery, findInLines, type SearchQuery } from "@/lib/search";
import type { CursorSession } from "@/lib/sessions";
import { showToast } from "@/lib/toast";
import { cn } from "@/lib/util";

import { useDefinitionLink, type DefinitionClickRequest } from "./definition-link";
import { LineRow, PairRow, renderCode, rowSide, type FoundInLine } from "./diff-rows";
import { FindBar } from "./find-bar";
import { FLOATING_COMPOSER_ID, FloatingCommentsLayer } from "./floating-comments";
import { useSameTextHighlight } from "./same-text";
import { Composer, ThreadCard } from "./thread";

const ROW_HEIGHT = 20;
const BAND_HEIGHT = 28;
/** Space kept above a line that navigation scrolls to, so it has context. */
const SCROLL_PADDING = 60;
const LINE_NUMBER_WIDTH = 48;
const MARK_WIDTH = 20;
const CODE_PADDING = 16;
/** Height kept clear for the find bar when deciding whether a match is in view. */
const FIND_BAR_CLEARANCE = 44;
const MAX_FIND_MATCHES = 10_000;

/** A line of the head file to show, optionally making a find match on it current. */
export interface RevealTarget {
  /** One-based line number in the head file. */
  line: number;
  find?: { query: SearchQuery; start: number };
}

export type InitialPosition = "first-change" | "last-change" | { threadId: string } | RevealTarget | null;

interface FindAt {
  row: number;
  start: number;
}

interface FindState {
  query: SearchQuery;
  /** Where the current match is: the first match at or after this position. */
  at: FindAt;
}

/** The last query used in any file, to start the next find with. */
let lastFindQuery: SearchQuery = EMPTY_QUERY;
/** Last measured diff viewport & character width, avoiding a layout double-render on every file switch. */
let lastViewport = { width: 0, height: 0 };
let lastCharWidth = 7.2;

function rowForLine(rows: DiffRow[], line: number): number {
  return Math.max(0, rows.findIndex((row) => row.newLine === line));
}

function initialFind(rows: DiffRow[], position: InitialPosition): FindState | null {
  if (!position || typeof position !== "object" || !("line" in position) || !position.find) return null;
  return { query: position.find.query, at: { row: rowForLine(rows, position.line), start: position.find.start } };
}

export interface DiffViewHandle {
  /**
   * Scrolls to the next or previous block of changes. Returns false when
   * there is none in that direction, so the caller can move to another file.
   */
  goToChange(direction: 1 | -1): boolean;
  /** Opens the comment box for the selected lines. Returns false if nothing is selected. */
  commentOnSelection(): boolean;
  commentOnFile(): void;
  /** Clears the line selection. Returns false if there was none. */
  clearSelection(): boolean;
  /** Opens find in this file, searching for `text` when given. */
  openFind(text: string | null): void;
  /** Moves to the next or previous find match. Returns false when find is closed. */
  findNext(direction: 1 | -1): boolean;
  /** Scrolls to a line, making a find match on it current when given. */
  reveal(target: RevealTarget): void;
  revealThread(threadId: string): void;
}

interface Selection {
  side: DiffSide;
  start: number;
  end: number;
}

interface DiffViewProps {
  ref?: Ref<DiffViewHandle>;
  path: string;
  diff: FileDiff;
  /** True while showing an instant patch-only preview before full file content arrives. */
  isPreview?: boolean;
  threads: readonly ReviewThread[];
  /** The pull request the file is in, which takes its comments; without one the file takes none. */
  pull?: PullDetail;
  pullRef?: PullRef;
  actions?: PullActions;
  /** The Cursor session to send highlighted diff replies to, when available. */
  cursorSession?: CursorSession | null;
  mode: ViewMode;
  wrap: boolean;
  collapseUnchanged: boolean;
  /** Where to start: at a particular change, a conversation, or a line. */
  initialPosition: InitialPosition;
  /** Remembers the scroll offset between visits to the same file. */
  scrollMemory: Map<string, number>;
  /**
   * For a run of commits, how its lines carry over to the pull request's head,
   * where comments go; its rows say which lines do. Null when none do.
   */
  run?: RunLines | null;
  /** Called when the user Command/Ctrl-clicks an identifier or import path in the code. */
  onGoToDefinition?: (request: DefinitionClickRequest) => void;
}

function lineOf(row: DiffRow, side: DiffSide): number | null {
  return side === "LEFT" ? row.oldLine : row.newLine;
}

/** Whether a row takes part in a selection on the given side. */
function onSide(row: DiffRow, side: DiffSide): boolean {
  return side === "LEFT" ? row.kind !== "add" : row.kind !== "del";
}

/**
 * GitHub accepts a multi-line comment only when every line of the range is
 * part of the diff. When `allowAllLines` is set (for Cursor replies), any line on `side` qualifies.
 */
function validRange(rows: DiffRow[], side: DiffSide, a: number, b: number, allowAllLines: boolean): Selection {
  const start = Math.min(a, b);
  const end = Math.max(a, b);
  if (!allowAllLines) {
    for (let i = start; i <= end; i++) {
      if (onSide(rows[i], side) && !rows[i].commentable) return { side, start: b, end: b };
    }
  }
  // The range must begin and end on lines that exist on this side.
  if (!onSide(rows[start], side) || !onSide(rows[end], side)) return { side, start: b, end: b };
  return { side, start, end };
}

/** Columns a line occupies, counting a tab as up to the tab size. */
function visualLength(text: string): number {
  const firstTab = text.indexOf("\t");
  if (firstTab === -1) return text.length;
  let columns = firstTab;
  for (let i = firstTab; i < text.length; i++) {
    columns += text.charCodeAt(i) === 9 ? 4 - (columns % 4) : 1;
  }
  return columns;
}

const visualLengthsCache = new WeakMap<FileDiff, { lengths: Uint32Array; max: number }>();

/** Precomputed per-row visual widths and max width for a diff, cached by `FileDiff` identity. */
function getVisualLengths(diff: FileDiff): { lengths: Uint32Array; max: number } {
  const hit = visualLengthsCache.get(diff);
  if (hit) return hit;
  const rows = diff.rows;
  const lengths = new Uint32Array(rows.length);
  let max = 0;
  for (let i = 0; i < rows.length; i++) {
    const len = visualLength(rows[i].text);
    lengths[i] = len;
    if (len > max) max = len;
  }
  const value = { lengths, max };
  visualLengthsCache.set(diff, value);
  return value;
}

export function DiffView({
  ref,
  path,
  diff,
  isPreview = false,
  threads,
  pull,
  pullRef,
  actions,
  cursorSession,
  mode,
  wrap,
  collapseUnchanged,
  initialPosition,
  scrollMemory,
  run,
  onGoToDefinition,
}: DiffViewProps) {
  const githubReadOnly = run === null || !pull || !actions;
  const allowAllLines = Boolean(cursorSession);
  const readOnly = githubReadOnly && !cursorSession;
  const scroller = useRef<HTMLDivElement>(null);
  const [viewport, setViewport] = useState(lastViewport);
  const [charWidth, setCharWidth] = useState(lastCharWidth);
  const probe = useRef<HTMLSpanElement>(null);

  const [expandedFolds, setExpandedFolds] = useState<ReadonlySet<number>>(() => new Set());
  const [selection, setSelection] = useState<Selection | null>(null);
  const [composer, setComposer] = useState<ComposerAnchor | "file" | null>(null);
  const [activeItem, setActiveItem] = useState<number | null>(null);
  const [find, setFind] = useState<FindState | null>(() => initialFind(diff.rows, initialPosition));
  const [findFocus, setFindFocus] = useState(0);
  const [scrollTop, setScrollTop] = useState(() => scrollMemory.get(path) ?? 0);

  const highlight = useDiffHighlight(path, diff);
  useSameTextHighlight(scroller, diff.rows);
  useDefinitionLink(scroller, diff.rows, onGoToDefinition);
  // Split view always wraps: each half is too narrow to scroll sideways usefully.
  const wrapping = wrap || mode === "split";

  const {
    splitRatio,
    skipImports,
    stickySignatures,
    stickyModel,
    stickyMaxLines,
    stickyScrollWithEditor,
    commentDisplayStyle,
  } = usePrefs();
  const floatingComments = commentDisplayStyle === "floating";

  const [focusedFloatingId, setFocusedFloatingId] = useState<string | null>(null);
  const [hoveredFloatingId, setHoveredFloatingId] = useState<string | null>(null);
  const [floatingMaxBottom, setFloatingMaxBottom] = useState(0);

  // Conversations start as a mark in the gutter in inline mode, or floating open when unresolved in floating mode.
  // Whatever the user opens or hides sticks.
  const [threadOpen, setThreadOpen] = useState<ReadonlyMap<string, boolean>>(() =>
    initialPosition && typeof initialPosition === "object" && "threadId" in initialPosition
      ? new Map([[initialPosition.threadId, true]])
      : new Map(),
  );
  const [initialThreads] = useState(() => new Set(threads.map((thread) => thread.id)));
  const isOpen = useCallback(
    (thread: ReviewThread) =>
      threadOpen.get(thread.id) ?? (floatingComments ? !thread.isResolved : !initialThreads.has(thread.id)),
    [threadOpen, floatingComments, initialThreads],
  );
  const setOpen = useCallback((threadId: string, open: boolean) => {
    setThreadOpen((current) => new Map(current).set(threadId, open));
    if (open) setFocusedFloatingId(threadId);
  }, []);
  const openThreads = useCallback((list: readonly ReviewThread[]) => {
    setThreadOpen((current) => {
      const next = new Map(current);
      for (const thread of list) next.set(thread.id, true);
      return next;
    });
    if (list[0]) setFocusedFloatingId(list[0].id);
  }, []);
  const hideThreads = useCallback((list: readonly ReviewThread[]) => {
    setThreadOpen((current) => {
      const next = new Map(current);
      for (const thread of list) next.set(thread.id, false);
      return next;
    });
  }, []);
  const collapsedThreads = useMemo(
    () => new Set(threads.filter((thread) => !isOpen(thread)).map((thread) => thread.id)),
    [threads, isOpen],
  );

  const layout = useMemo(
    () =>
      buildLayout({
        diff,
        mode,
        collapseUnchanged,
        expandedFolds,
        threads,
        collapsedThreads,
        composer,
        floatingComments,
      }),
    [diff, mode, collapseUnchanged, expandedFolds, threads, collapsedThreads, composer, floatingComments],
  );
  const { items } = layout;
  const collapsedBySide = useMemo(() => {
    const bySide = { LEFT: new Map<number, ReviewThread[]>(), RIGHT: new Map<number, ReviewThread[]>() };
    for (const [row, list] of layout.collapsedThreads) {
      for (const side of ["LEFT", "RIGHT"] as const) {
        const onSide = list.filter((thread) => thread.side === side);
        if (onSide.length > 0) bySide[side].set(row, onSide);
      }
    }
    return bySide;
  }, [layout.collapsedThreads]);
  const openBySide = useMemo(() => {
    const bySide = { LEFT: new Map<number, ReviewThread[]>(), RIGHT: new Map<number, ReviewThread[]>() };
    for (const [row, list] of layout.openRowThreads) {
      for (const side of ["LEFT", "RIGHT"] as const) {
        const onSide = list.filter((thread) => thread.side === side);
        if (onSide.length > 0) bySide[side].set(row, onSide);
      }
    }
    return bySide;
  }, [layout.openRowThreads]);

  const activeFloatingAnchor = useMemo<{ start: number; end: number; side: DiffSide } | null>(() => {
    if (!floatingComments) return null;
    const activeId = hoveredFloatingId ?? focusedFloatingId;
    if (!activeId) return null;
    if (activeId === FLOATING_COMPOSER_ID) {
      if (layout.floatingComposer && layout.floatingComposer !== "file") {
        return {
          start: Math.min(layout.floatingComposer.startRowIndex, layout.floatingComposer.rowIndex),
          end: Math.max(layout.floatingComposer.startRowIndex, layout.floatingComposer.rowIndex),
          side: layout.floatingComposer.side,
        };
      }
      return null;
    }
    const entry = layout.floatingThreads.find((candidate) => candidate.thread.id === activeId);
    if (!entry || entry.rowIndex === null) return null;
    const start = entry.startRowIndex ?? entry.rowIndex;
    return {
      start: Math.min(start, entry.rowIndex),
      end: Math.max(start, entry.rowIndex),
      side: entry.side,
    };
  }, [floatingComments, hoveredFloatingId, focusedFloatingId, layout.floatingComposer, layout.floatingThreads]);

  const isThreadHighlighted = (rowIndex: number, side: DiffSide) =>
    activeFloatingAnchor !== null &&
    activeFloatingAnchor.side === side &&
    rowIndex >= activeFloatingAnchor.start &&
    rowIndex <= activeFloatingAnchor.end;

  useLayoutEffect(() => {
    const element = scroller.current;
    if (!element) return;
    const measure = () => {
      const width = element.clientWidth;
      const height = element.clientHeight;
      lastViewport = { width, height };
      setViewport((prev) => (prev.width === width && prev.height === height ? prev : { width, height }));
    };
    measure();
    const observer = new ResizeObserver(measure);
    observer.observe(element);
    if (probe.current) {
      const next = probe.current.getBoundingClientRect().width / 100;
      if (next > 0) {
        lastCharWidth = next;
        setCharWidth((prev) => (prev === next ? prev : next));
      }
    }
    return () => observer.disconnect();
  }, []);

  const stickyScopes = useMemo(
    () => (stickySignatures ? computeStickyScopes(diff, path, stickyModel) : { old: [], new: [] }),
    [diff, path, stickySignatures, stickyModel],
  );
  const maxStickyLines = clampStickyMaxLines(stickyMaxLines);
  const allDeleted = useMemo(() => diff.rows.length > 0 && diff.rows.every((r) => r.kind === "del"), [diff.rows]);
  const hasStickyScopes = stickyScopes.new.length > 0 || stickyScopes.old.length > 0;

  const visualMetrics = useMemo(() => getVisualLengths(diff), [diff]);

  const foldedRowToVisual = useMemo(() => {
    let hasFolds = false;
    for (let i = 0; i < items.length; i++) {
      if (items[i].type === "fold") {
        hasFolds = true;
        break;
      }
    }
    if (!hasFolds) return null;
    const out: Array<{ itemIndex: number; folded: boolean } | undefined> = new Array(diff.rows.length);
    for (let i = 0; i < diff.rows.length; i++) {
      const item = layout.rowToItem[i];
      if (item !== -1) out[i] = { itemIndex: item, folded: false };
    }
    for (let itemIndex = 0; itemIndex < items.length; itemIndex++) {
      const item = items[itemIndex];
      if (item.type !== "fold") continue;
      const end = Math.min(diff.rows.length, item.foldId + item.count);
      for (let r = item.foldId; r < end; r++) {
        if (!out[r]) out[r] = { itemIndex, folded: true };
      }
    }
    return out;
  }, [diff.rows.length, layout.rowToItem, items]);

  /** Characters that fit on one visual line of code, used to predict wrapped heights. */
  const columns = useMemo(() => {
    const fit = (cell: number, gutter: number) => Math.max(20, Math.floor((cell - gutter - CODE_PADDING) / charWidth));
    if (mode !== "split") {
      const unified = fit(viewport.width, LINE_NUMBER_WIDTH * 2 + MARK_WIDTH);
      return { left: unified, right: unified };
    }
    const gutter = LINE_NUMBER_WIDTH + MARK_WIDTH;
    return {
      left: fit(viewport.width * splitRatio, gutter),
      right: fit(viewport.width * (1 - splitRatio), gutter),
    };
  }, [mode, viewport.width, charWidth, splitRatio]);

  const layoutKey = `${mode}:${wrapping ? "wrap" : "nowrap"}`;

  const estimateSize = useCallback(
    (index: number) => {
      const item = items[index];
      switch (item.type) {
        case "line":
          return wrapping
            ? Math.max(1, Math.ceil(visualMetrics.lengths[item.cell.index] / columns.right)) * ROW_HEIGHT
            : ROW_HEIGHT;
        case "pair": {
          const lines = Math.max(
            item.left ? Math.ceil(visualMetrics.lengths[item.left.index] / columns.left) : 0,
            item.right ? Math.ceil(visualMetrics.lengths[item.right.index] / columns.right) : 0,
          );
          return Math.max(1, lines) * ROW_HEIGHT;
        }
        case "fold":
        case "gap":
          return BAND_HEIGHT;
        case "thread":
          return 150;
        case "composer":
          return 170;
      }
    },
    [items, wrapping, columns, visualMetrics],
  );

  // TanStack Virtual keeps its instance stable while returning fresh values each render.
  // eslint-disable-next-line react-hooks/incompatible-library
  const virtualizer = useVirtualizer({
    count: items.length,
    getScrollElement: () => scroller.current,
    estimateSize,
    // Measured heights are cached by key. Including the layout in the key keeps a
    // height measured in one layout from being reused in another, and remounts
    // the rows so that each is measured afresh.
    getItemKey: (index) => `${layoutKey}:${items[index].key}`,
    overscan: 16,
    scrollPaddingStart: SCROLL_PADDING,
    initialOffset: () => scrollMemory.get(path) ?? 0,
  });
  // Brings the virtualizer's measurements up to date, which the ruler reads.
  const contentHeight = virtualizer.getTotalSize();
  // Half a viewport of empty space below the last line so the end of the file can scroll up to center.
  const scrollContentHeight = Math.max(
    contentHeight > 0 ? contentHeight + Math.round(viewport.height / 2) : 0,
    floatingComments ? floatingMaxBottom : 0,
  );

  // The width to scroll sideways through when lines do not wrap.
  const contentWidth = useMemo(() => {
    if (wrapping) return undefined;
    return LINE_NUMBER_WIDTH * 2 + MARK_WIDTH + CODE_PADDING + Math.ceil(visualMetrics.max * charWidth) + 8;
  }, [wrapping, visualMetrics, charWidth]);

  // ---- Navigation ---------------------------------------------------------

  /**
   * The change last jumped to. It is trusted only until the user scrolls by
   * hand; after that the next jump is worked out from what is on screen.
   */
  const cursor = useRef<number | null>(null);
  /**
   * The change the file opened centered on, by its index in the diff's changes. It stays centered while the view
   * settles, as the page around it finishes laying out, until anything else scrolls the view.
   */
  const centered = useRef<number | null>(null);

  const jumpTo = useCallback(
    (changeIndex: number) => {
      const item = layout.changeItems[changeIndex];
      centered.current = null;
      virtualizer.scrollToIndex(item, { align: "start" });
      cursor.current = changeIndex;
      setActiveItem(item);
    },
    [layout.changeItems, virtualizer],
  );

  const goToChange = useCallback(
    (direction: 1 | -1): boolean => {
      const changes = layout.changeItems;
      const element = scroller.current;
      if (!element || changes.length === 0) return false;

      let target: number;
      if (cursor.current !== null) {
        target = cursor.current + direction;
      } else {
        const line = element.scrollTop + SCROLL_PADDING;
        const startOf = (item: number) =>
          virtualizer.measurementsCache[item]?.start ?? item * ROW_HEIGHT;
        if (direction === 1) {
          target = changes.findIndex((item) => startOf(item) > line + 1);
          if (target === -1) target = changes.length;
        } else {
          target = changes.findLastIndex((item) => startOf(item) < line - 1);
        }
      }
      if (target < 0 || target >= changes.length) return false;
      jumpTo(target);
      return true;
    },
    [layout.changeItems, virtualizer, jumpTo],
  );

  // ---- Revealing a row ----------------------------------------------------

  /** A row waiting to be scrolled into view, perhaps once its fold has opened. */
  const pendingReveal = useRef<{ row: number; start: number | null } | null>(null);

  /**
   * Scrolls a row into view if it is not already, and sideways to `start`.
   * Returns false when the row was folded away: the fold is opened instead.
   */
  const showRow = useCallback(
    (row: number, start: number | null): boolean => {
      const element = scroller.current;
      if (!element) return false;
      const item = layout.rowToItem[row];
      if (item === -1) {
        const fold = items.find(
          (candidate) =>
            candidate.type === "fold" && row >= candidate.foldId && row < candidate.foldId + candidate.count,
        );
        if (fold?.type !== "fold") return true;
        setExpandedFolds((folds) => new Set(folds).add(fold.foldId));
        return false;
      }
      const measured = virtualizer.measurementsCache[item];
      const top = measured?.start ?? item * ROW_HEIGHT;
      const bottom = top + (measured?.size ?? ROW_HEIGHT);
      centered.current = null;
      if (top < element.scrollTop + FIND_BAR_CLEARANCE || bottom > element.scrollTop + element.clientHeight) {
        virtualizer.scrollToIndex(item, { align: "center" });
      }
      if (start !== null && !wrapping) {
        const gutter = LINE_NUMBER_WIDTH * 2 + MARK_WIDTH;
        const x = gutter + visualLength(diff.rows[row].text.slice(0, start)) * charWidth;
        if (x < element.scrollLeft + gutter || x > element.scrollLeft + element.clientWidth - 48) {
          element.scrollLeft = Math.max(0, x - gutter - 80);
        }
      }
      return true;
    },
    [layout.rowToItem, items, virtualizer, wrapping, diff.rows, charWidth],
  );

  const flushReveal = useCallback(() => {
    const pending = pendingReveal.current;
    if (!pending || viewport.height === 0) return;
    if (showRow(pending.row, pending.start)) pendingReveal.current = null;
  }, [showRow, viewport.height]);

  // Runs again once a fold opened by `showRow` is laid out.
  useEffect(() => flushReveal(), [flushReveal]);

  const revealRow = useCallback(
    (row: number, start: number | null) => {
      pendingReveal.current = { row, start };
      flushReveal();
    },
    [flushReveal],
  );

  /**
   * Scrolls a block of changes, by its index in the diff's changes, to the middle of the view, or to the top when
   * it is too tall to fit.
   */
  const centerChange = useCallback(
    (change: number) => {
      const [start, end] = changeRows(diff, change);
      let first = Infinity;
      let last = -1;
      for (let row = start; row < end; row++) {
        const item = layout.rowToItem[row];
        if (item === -1) continue;
        first = Math.min(first, item);
        last = Math.max(last, item);
      }
      if (last === -1) return;
      const top = virtualizer.measurementsCache[first]?.start ?? first * ROW_HEIGHT;
      const bottom = virtualizer.measurementsCache[last]?.end ?? (last + 1) * ROW_HEIGHT;
      const height = viewport.height;
      const offset = bottom - top > height - SCROLL_PADDING * 2 ? top - SCROLL_PADDING : (top + bottom - height) / 2;
      virtualizer.scrollToOffset(Math.max(0, Math.round(offset)));
      const index = layout.changeItems.indexOf(first);
      cursor.current = index === -1 ? null : index;
    },
    [diff, layout.rowToItem, layout.changeItems, virtualizer, viewport.height],
  );

  // Position the view once per file: where the user left it, else at a
  // requested conversation, line or change, else with its first change in the middle.
  // When upgrading from an instant patch preview to the full diff, reposition once more on the full file.
  const positioned = useRef<"none" | "preview" | "full">("none");
  useEffect(() => {
    const targetStage = isPreview ? "preview" : "full";
    if (positioned.current === targetStage || positioned.current === "full" || viewport.height === 0) return;
    positioned.current = targetStage;

    if (initialPosition && typeof initialPosition === "object") {
      if ("threadId" in initialPosition) {
        if (floatingComments) {
          setFocusedFloatingId(initialPosition.threadId);
          const targetThread = threads.find((t) => t.id === initialPosition.threadId);
          const row = targetThread ? threadRow(diff, targetThread) : -1;
          if (row !== -1) revealRow(row, null);
          else virtualizer.scrollToOffset(0);
        } else {
          const index = items.findIndex(
            (item) => item.type === "thread" && item.thread.id === initialPosition.threadId,
          );
          if (index !== -1) virtualizer.scrollToIndex(index, { align: "center" });
        }
      } else if (!initialPosition.find) {
        // With a find match, revealing the current match takes care of it.
        revealRow(rowForLine(diff.rows, initialPosition.line), null);
      }
      return;
    }
    const changes = layout.changeItems;
    if (changes.length === 0) return;
    if (initialPosition === "last-change") return jumpTo(changes.length - 1);
    if (initialPosition === "first-change") return jumpTo(0);
    if (scrollMemory.has(path)) return;
    centered.current = firstChangeToShow(diff, skipImports);
    if (centered.current !== null) centerChange(centered.current);
  }, [
    isPreview,
    viewport.height,
    initialPosition,
    items,
    layout.changeItems,
    virtualizer,
    jumpTo,
    scrollMemory,
    path,
    revealRow,
    diff,
    skipImports,
    centerChange,
    floatingComments,
    threads,
  ]);

  // Rows above the change are estimated until drawn, and move it when measured.
  useEffect(() => {
    if (centered.current !== null) centerChange(centered.current);
  }, [centerChange, contentHeight]);

  // A conversation revealed while collapsed is scrolled to once it has been laid out.
  const pendingThread = useRef<string | null>(null);
  useEffect(() => {
    const threadId = pendingThread.current;
    if (threadId === null) return;
    const index = items.findIndex((item) => item.type === "thread" && item.thread.id === threadId);
    if (index === -1) return;
    pendingThread.current = null;
    centered.current = null;
    virtualizer.scrollToIndex(index, { align: "center" });
  }, [items, virtualizer]);

  const forgetCursor = useCallback(() => {
    cursor.current = null;
    centered.current = null;
  }, []);

  // ---- Find in file -------------------------------------------------------

  const findQuery = find?.query ?? null;
  const compiled = useMemo(() => {
    if (!findQuery) return { re: null, error: null };
    try {
      return { re: compileQuery(findQuery), error: null };
    } catch (error) {
      return { re: null, error: error instanceof Error ? error.message : String(error) };
    }
  }, [findQuery]);

  const matches = useMemo(
    () => (compiled.re ? findInLines(diff.rows.map((row) => row.text), compiled.re).slice(0, MAX_FIND_MATCHES) : []),
    [compiled.re, diff.rows],
  );

  const findAt = find?.at ?? null;
  const currentMatch = useMemo(() => {
    if (!findAt || matches.length === 0) return -1;
    const index = matches.findIndex(
      (match) => match.line > findAt.row || (match.line === findAt.row && match.start >= findAt.start),
    );
    return index === -1 ? 0 : index;
  }, [findAt, matches]);

  const foundByRow = useMemo(() => {
    const ranges = new Map<number, Range[]>();
    for (const match of matches) {
      const list = ranges.get(match.line);
      if (list) list.push([match.start, match.end]);
      else ranges.set(match.line, [[match.start, match.end]]);
    }
    const found = new Map<number, FoundInLine>();
    for (const [row, list] of ranges) found.set(row, { ranges: list, current: null });
    if (currentMatch !== -1) {
      const match = matches[currentMatch];
      found.set(match.line, { ranges: ranges.get(match.line)!, current: [match.start, match.end] });
    }
    return found;
  }, [matches, currentMatch]);

  // Scroll to the current match whenever it moves, by stepping or by typing.
  const revealedMatch = useRef<{ at: FindAt; line: number; start: number } | null>(null);
  useEffect(() => {
    if (!findAt || currentMatch === -1) return;
    const match = matches[currentMatch];
    const last = revealedMatch.current;
    if (last && last.at === findAt && last.line === match.line && last.start === match.start) return;
    revealedMatch.current = { at: findAt, line: match.line, start: match.start };
    revealRow(match.line, match.start);
  }, [findAt, currentMatch, matches, revealRow]);

  const stepFind = useCallback(
    (direction: 1 | -1) => {
      if (!find || matches.length === 0) return;
      const next = matches[(currentMatch + direction + matches.length) % matches.length];
      setFind({ query: find.query, at: { row: next.line, start: next.start } });
    },
    [find, matches, currentMatch],
  );

  /** The first line at the top of the view, where a new find starts looking. */
  const topVisible = useCallback((): FindAt => {
    const top = scroller.current?.scrollTop ?? 0;
    for (const virtual of virtualizer.getVirtualItems()) {
      if (virtual.end <= top) continue;
      const item = items[virtual.index];
      const cell = item.type === "line" ? item.cell : item.type === "pair" ? (item.right ?? item.left) : null;
      if (cell) return { row: cell.index, start: 0 };
    }
    return { row: 0, start: 0 };
  }, [virtualizer, items]);

  const closeFind = useCallback(() => {
    setFind(null);
    setFindFocus(0);
    scroller.current?.focus();
  }, []);

  // ---- Selection and commenting ------------------------------------------

  const rows = diff.rows;

  // The click that ends a drag over lines is not a click on the line it ends on.
  const draggedLines = useRef(false);

  const select = useCallback(
    (rowIndex: number, side: DiffSide, extend: boolean) => {
      if (draggedLines.current) return;
      setSelection((current) => {
        if (extend && current && current.side === side) {
          // Extend from whichever end is farther from the click.
          const anchor =
            Math.abs(rowIndex - current.start) >= Math.abs(rowIndex - current.end)
              ? current.start
              : current.end;
          return validRange(rows, side, anchor, rowIndex, allowAllLines);
        }
        if (current && current.side === side && current.start === rowIndex && current.end === rowIndex) {
          return null;
        }
        return { side, start: rowIndex, end: rowIndex };
      });
    },
    [rows, allowAllLines],
  );

  const selectionRef = useRef(selection);
  useEffect(() => {
    selectionRef.current = selection;
  }, [selection]);

  const openComposer = useCallback((rowIndex: number, side: DiffSide) => {
    if (draggedLines.current) return;
    const current = selectionRef.current;
    const inSelection =
      current && current.side === side && rowIndex >= current.start && rowIndex <= current.end;
    const range = inSelection ? current : { side, start: rowIndex, end: rowIndex };
    setSelection(range);
    setComposer({ side, startRowIndex: range.start, rowIndex: range.end });
    setFocusedFloatingId(FLOATING_COMPOSER_ID);
  }, []);

  const endLineDrag = useRef<(() => void) | null>(null);
  useEffect(() => () => endLineDrag.current?.(), []);

  /**
   * Follows a press on a line number or comment button across lines, selecting
   * those one comment can span. A drag from the button comments on them.
   */
  const startLineDrag = useCallback(
    (anchor: number, side: DiffSide, comment: boolean) => {
      endLineDrag.current?.();
      let range: Selection | null = null;
      const move = (event: PointerEvent) => {
        const view = scroller.current;
        if (view) {
          const box = view.getBoundingClientRect();
          if (event.clientY < box.top + 24) view.scrollBy(0, -20);
          else if (event.clientY > box.bottom - 24) view.scrollBy(0, 20);
        }
        const cell = document.elementFromPoint(event.clientX, event.clientY)?.closest<HTMLElement>("[data-row]");
        if (!cell) return;
        const index = Number(cell.dataset.row);
        // Until it leaves its line, a drag is a click, which keeps the selection it was on.
        if ((range === null && index === anchor) || !rows[index] || !onSide(rows[index], side)) return;
        const next = validRange(rows, side, anchor, index, allowAllLines);
        if (next.start !== Math.min(anchor, index) || next.end !== Math.max(anchor, index)) return;
        range = next;
        setSelection(next);
      };
      const end = () => {
        window.removeEventListener("pointermove", move);
        window.removeEventListener("pointerup", up);
        window.removeEventListener("pointercancel", end);
        endLineDrag.current = null;
      };
      const up = () => {
        end();
        if (!range) return;
        draggedLines.current = true;
        setTimeout(() => (draggedLines.current = false));
        if (comment) setComposer({ side, startRowIndex: range.start, rowIndex: range.end });
      };
      window.addEventListener("pointermove", move);
      window.addEventListener("pointerup", up);
      window.addEventListener("pointercancel", end);
      endLineDrag.current = end;
    },
    [rows, allowAllLines],
  );

  useImperativeHandle(
    ref,
    () => ({
      goToChange,
      commentOnSelection() {
        const current = selectionRef.current;
        if (!current || readOnly) return false;
        setComposer({ side: current.side, startRowIndex: current.start, rowIndex: current.end });
        setFocusedFloatingId(FLOATING_COMPOSER_ID);
        return true;
      },
      commentOnFile() {
        if (readOnly) return;
        setComposer("file");
        setFocusedFloatingId(FLOATING_COMPOSER_ID);
        centered.current = null;
        virtualizer.scrollToOffset(0);
      },
      clearSelection() {
        if (!selectionRef.current) return false;
        setSelection(null);
        return true;
      },
      openFind(text) {
        const base = find?.query ?? lastFindQuery;
        const query = text === null ? base : { ...base, text };
        lastFindQuery = query;
        setFind({ query, at: find?.at ?? topVisible() });
        setFindFocus((count) => count + 1);
      },
      findNext(direction) {
        if (!find) return false;
        stepFind(direction);
        return true;
      },
      reveal(target) {
        const row = rowForLine(diff.rows, target.line);
        if (target.find) {
          lastFindQuery = target.find.query;
          setFindFocus(0);
          setFind({ query: target.find.query, at: { row, start: target.find.start } });
        } else {
          revealRow(row, null);
        }
      },
      revealThread(threadId) {
        centered.current = null;
        if (floatingComments) {
          setOpen(threadId, true);
          setFocusedFloatingId(threadId);
          const targetThread = threads.find((t) => t.id === threadId);
          const row = targetThread ? threadRow(diff, targetThread) : -1;
          if (row !== -1) revealRow(row, null);
          else virtualizer.scrollToOffset(0);
          return;
        }
        const index = items.findIndex((item) => item.type === "thread" && item.thread.id === threadId);
        if (index !== -1) {
          virtualizer.scrollToIndex(index, { align: "center" });
        } else {
          pendingThread.current = threadId;
          setOpen(threadId, true);
        }
      },
    }),
    [
      goToChange,
      virtualizer,
      find,
      topVisible,
      stepFind,
      diff,
      revealRow,
      items,
      readOnly,
      setOpen,
      floatingComments,
      threads,
    ],
  );

  const closeComposer = useCallback(() => {
    setComposer(null);
    setSelection(null);
  }, []);

  const submitComment = useCallback(
    (body: string, publish: boolean) => {
      if (composer === null || run === null || !actions) return Promise.resolve();
      const headPath = run?.headPath ?? path;
      let request: Promise<void>;
      if (composer === "file") {
        request = actions.addThread({ path: headPath, body, publish });
      } else {
        const { side, startRowIndex, rowIndex } = composer;
        const headLine = (index: number) => {
          const line = lineOf(rows[index], side);
          return line !== null && run ? run.headLine(line) : line;
        };
        const line = headLine(rowIndex);
        const startLine = headLine(startRowIndex);
        if (line === null) return Promise.resolve();
        request = actions.addThread({
          path: headPath,
          body,
          publish,
          line,
          side,
          ...(startLine !== null && startLine !== line ? { startLine, startSide: side } : {}),
        });
      }
      closeComposer();
      return request;
    },
    [composer, actions, path, rows, run, closeComposer],
  );

  const submitToCursor = useCallback(
    async (body: string) => {
      if (composer === null || !cursorSession) return;
      let target: CursorChatTarget;
      if (composer === "file") {
        target = { type: "file" };
      } else {
        const { side, startRowIndex, rowIndex } = composer;
        const end = lineOf(rows[rowIndex], side);
        if (end === null) return;
        const start = lineOf(rows[startRowIndex], side) ?? end;
        const lines: string[] = [];
        for (let i = startRowIndex; i <= rowIndex; i++) {
          if (rows[i] && onSide(rows[i], side)) lines.push(rows[i].text);
        }
        target = { type: "lines", start, end, side, lines };
      }
      try {
        const result = await sendToCursorChat(cursorSession.id, {
          path,
          target,
          reply: body,
          pull: pullRef ?? null,
        });
        closeComposer();
        showToast(
          result.delivery === "steered"
            ? "Sent to Grok Build (steered)"
            : result.delivery === "queued"
              ? "Queued in Grok Build"
              : "Sent to Grok Build",
        );
      } catch (error) {
        showToast(error instanceof Error ? error.message : "Could not send to Grok Build");
        throw error;
      }
    },
    [composer, cursorSession, path, rows, pullRef, closeComposer],
  );

  const canPostToGitHub = useMemo(() => {
    if (githubReadOnly || composer === null) return false;
    if (composer === "file") return true;
    const { side, startRowIndex, rowIndex } = composer;
    for (let i = startRowIndex; i <= rowIndex; i++) {
      if (rows[i] && onSide(rows[i], side) && !rows[i].commentable) return false;
    }
    return true;
  }, [githubReadOnly, composer, rows]);

  const isSelected = (rowIndex: number, side: DiffSide) =>
    selection !== null &&
    selection.side === side &&
    rowIndex >= selection.start &&
    rowIndex <= selection.end &&
    onSide(rows[rowIndex], side);

  const hasPendingReview = (pull?.pendingReviewId ?? null) !== null;

  // ---- Rendering ----------------------------------------------------------

  /** Places non-code content beside the code column, on the correct half in split view. */
  const aside = (side: DiffSide, detached: boolean, children: ReactNode) => {
    const card = <div className="max-w-[760px]">{children}</div>;
    const sticky = wrapping ? undefined : { width: viewport.width };
    if (mode === "split" && !detached) {
      return (
        <div className="flex border-y border-line-soft bg-panel">
          <div className="min-w-0 shrink-0 basis-(--split) py-2 pr-3 pl-[68px]">{side === "LEFT" && card}</div>
          <div className="min-w-0 flex-1 border-l border-line py-2 pr-3 pl-[68px]">
            {side === "RIGHT" && card}
          </div>
        </div>
      );
    }
    return (
      <div className="sticky left-0 border-y border-line-soft bg-panel py-2 pr-4 pl-[116px]" style={sticky}>
        {card}
      </div>
    );
  };

  const band = (children: ReactNode) => (
    <div
      className="sticky left-0 flex items-center gap-2 border-y border-line-soft bg-panel pl-[116px] font-sans text-xs text-fg-2"
      style={{ height: BAND_HEIGHT, width: wrapping ? undefined : viewport.width }}
    >
      {children}
    </div>
  );

  const renderItem = (item: DisplayItem, index: number) => {
    switch (item.type) {
      case "line": {
        const side = rowSide(item.cell.row);
        return (
          <LineRow
            cell={item.cell}
            tokens={highlight?.tokens(item.cell.index)}
            classes={highlight?.classes(item.cell.index) ?? NO_CLASSES}
            found={foundByRow.get(item.cell.index)}
            selected={isSelected(item.cell.index, side)}
            collapsed={layout.collapsedThreads.get(item.cell.index)}
            openFloating={floatingComments ? layout.openRowThreads.get(item.cell.index) : undefined}
            threadHighlight={isThreadHighlighted(item.cell.index, side)}
            active={activeItem === index}
            readOnly={readOnly}
            allowAllLines={allowAllLines}
            onSelect={select}
            onComment={openComposer}
            onLineDrag={startLineDrag}
            onOpenThreads={openThreads}
            onToggleFloatingThreads={hideThreads}
          />
        );
      }
      case "pair":
        return (
          <PairRow
            left={item.left}
            right={item.right}
            leftTokens={item.left ? highlight?.tokens(item.left.index) : undefined}
            rightTokens={item.right ? highlight?.tokens(item.right.index) : undefined}
            leftClasses={(item.left && highlight?.classes(item.left.index)) || NO_CLASSES}
            rightClasses={(item.right && highlight?.classes(item.right.index)) || NO_CLASSES}
            leftFound={item.left ? foundByRow.get(item.left.index) : undefined}
            rightFound={item.right ? foundByRow.get(item.right.index) : undefined}
            leftSelected={item.left !== null && item.left !== item.right && isSelected(item.left.index, "LEFT")}
            rightSelected={item.right !== null && isSelected(item.right.index, "RIGHT")}
            leftCollapsed={item.left ? collapsedBySide.LEFT.get(item.left.index) : undefined}
            rightCollapsed={item.right ? collapsedBySide.RIGHT.get(item.right.index) : undefined}
            leftOpenFloating={floatingComments && item.left ? openBySide.LEFT.get(item.left.index) : undefined}
            rightOpenFloating={floatingComments && item.right ? openBySide.RIGHT.get(item.right.index) : undefined}
            leftThreadHighlight={item.left !== null && isThreadHighlighted(item.left.index, "LEFT")}
            rightThreadHighlight={item.right !== null && isThreadHighlighted(item.right.index, "RIGHT")}
            active={activeItem === index}
            readOnly={readOnly}
            allowAllLines={allowAllLines}
            onSelect={select}
            onComment={openComposer}
            onLineDrag={startLineDrag}
            onOpenThreads={openThreads}
            onToggleFloatingThreads={hideThreads}
          />
        );
      case "fold":
        return band(
          <button
            type="button"
            className="flex h-full items-center gap-1.5 hover:text-fg"
            onClick={() => setExpandedFolds((folds) => new Set(folds).add(item.foldId))}
          >
            <ChevronsUpDown size={13} />
            Show {item.count} unchanged lines
          </button>,
        );
      case "gap":
        return band(
          <span className="text-fg-3">
            {item.count === null ? "More of the file is not shown" : `${item.count} lines not shown`}
          </span>,
        );
      case "thread":
        if (!actions) return null;
        return aside(
          item.side,
          item.detached,
          <ThreadCard
            thread={item.thread}
            hasPendingReview={hasPendingReview}
            actions={actions}
            location={item.detached && item.thread.subjectType === "FILE" ? "Whole file" : undefined}
            expanded={isOpen(item.thread)}
            onExpandedChange={setOpen}
          />,
        );
      case "composer": {
        const anchor = item.anchor;
        const prefix = cursorSession ? "Reply on" : "Commenting on";
        let target = `${prefix} this file`;
        if (anchor) {
          const end = lineOf(rows[anchor.rowIndex], anchor.side);
          const start = lineOf(rows[anchor.startRowIndex], anchor.side);
          target = start !== null && start !== end ? `${prefix} lines ${start}–${end}` : `${prefix} line ${end}`;
        }
        return aside(
          anchor?.side ?? "RIGHT",
          anchor === null,
          <div className="rounded-lg border border-line bg-raised p-3 shadow-[0_1px_2px_rgb(0_0_0/0.04)]">
            <div className="mb-2 flex items-center gap-1.5 font-sans text-[11px] text-fg-3">
              <span>{target}</span>
              {cursorSession && (
                <>
                  <span className="opacity-50">·</span>
                  <span className="truncate">{cursorSession.name}</span>
                </>
              )}
            </div>
            <Composer
              draftKey={`new:${pull?.id ?? cursorSession?.id ?? "local"}:${path}`}
              placeholder={cursorSession ? "Send a reply to Grok Build" : "Leave a comment"}
              hasPendingReview={hasPendingReview}
              onSubmit={submitComment}
              onCancel={closeComposer}
              onSendToCursor={cursorSession ? submitToCursor : undefined}
              canPostToGitHub={canPostToGitHub}
            />
          </div>,
        );
      }
    }
  };
  const pendingStickyJump = useRef<{ row: number; slotIndex: number } | null>(null);
  const jumpToStickyRow = useCallback(
    (row: number, slotIndex: number) => {
      const item = layout.rowToItem[row];
      if (item === -1) {
        const fold = items.find(
          (candidate) =>
            candidate.type === "fold" && row >= candidate.foldId && row < candidate.foldId + candidate.count,
        );
        if (fold?.type === "fold") {
          pendingStickyJump.current = { row, slotIndex };
          setExpandedFolds((folds) => new Set(folds).add(fold.foldId));
        }
        return;
      }
      const measured = virtualizer.measurementsCache[item];
      const top = measured?.start ?? item * ROW_HEIGHT;
      forgetCursor();
      virtualizer.scrollToOffset(Math.max(0, Math.round(top - slotIndex * ROW_HEIGHT)));
    },
    [layout.rowToItem, items, virtualizer, forgetCursor],
  );
  useEffect(() => {
    const target = pendingStickyJump.current;
    if (!target) return;
    if (layout.rowToItem[target.row] === -1) return;
    pendingStickyJump.current = null;
    jumpToStickyRow(target.row, target.slotIndex);
  }, [layout.rowToItem, jumpToStickyRow]);

  const rectForRow = (rowIndex: number): StickyRowRect | null => {
    let itemIndex: number;
    let folded: boolean;
    if (foldedRowToVisual) {
      const entry = foldedRowToVisual[rowIndex];
      if (!entry) return null;
      itemIndex = entry.itemIndex;
      folded = entry.folded;
    } else {
      itemIndex = layout.rowToItem[rowIndex] ?? -1;
      if (itemIndex === -1) return null;
      folded = false;
    }
    const measured = virtualizer.measurementsCache[itemIndex];
    if (measured) {
      return { top: measured.start, bottom: measured.end, itemIndex, folded };
    }
    const top = itemIndex * ROW_HEIGHT;
    return {
      top,
      bottom: top + (folded ? BAND_HEIGHT : ROW_HEIGHT),
      itemIndex,
      folded,
    };
  };

  const unifiedSticky: StickyHeaderState =
    mode === "unified" && hasStickyScopes
      ? activeStickyHeader(
          allDeleted ? stickyScopes.old : stickyScopes.new,
          scrollTop,
          ROW_HEIGHT,
          rectForRow,
          maxStickyLines,
        )
      : EMPTY_STICKY;
  const splitLeftSticky: StickyHeaderState =
    mode === "split" && hasStickyScopes
      ? activeStickyHeader(stickyScopes.old, scrollTop, ROW_HEIGHT, rectForRow, maxStickyLines)
      : EMPTY_STICKY;
  const splitRightSticky: StickyHeaderState =
    mode === "split" && hasStickyScopes
      ? activeStickyHeader(stickyScopes.new, scrollTop, ROW_HEIGHT, rectForRow, maxStickyLines)
      : EMPTY_STICKY;

  const stickyFrameHeight =
    mode === "unified"
      ? unifiedSticky.scopes.length > 0
        ? Math.max(0, unifiedSticky.scopes.length * ROW_HEIGHT + unifiedSticky.lastLineOffset)
        : 0
      : Math.max(
          splitLeftSticky.scopes.length > 0
            ? Math.max(0, splitLeftSticky.scopes.length * ROW_HEIGHT + splitLeftSticky.lastLineOffset)
            : 0,
          splitRightSticky.scopes.length > 0
            ? Math.max(0, splitRightSticky.scopes.length * ROW_HEIGHT + splitRightSticky.lastLineOffset)
            : 0,
        );

  const renderStickyStack = (state: StickyHeaderState, numbers: "both" | "old" | "new") =>
    state.scopes.map((scope, slotIndex) => {
      const row = diff.rows[scope.headerRow];
      if (!row) return null;
      const isLast = slotIndex === state.scopes.length - 1;
      const top = slotIndex * ROW_HEIGHT + (isLast ? state.lastLineOffset : 0);
      const lineNum = numbers === "old" ? row.oldLine : numbers === "new" ? row.newLine : (row.newLine ?? row.oldLine);
      return (
        <div
          key={scope.headerRow}
          role="button"
          tabIndex={-1}
          className="diff-sticky-row"
          data-kind={row.kind}
          style={{ top, zIndex: state.scopes.length - slotIndex }}
          title={lineNum != null ? `Jump to line ${lineNum}` : "Jump to signature"}
          onClick={() => jumpToStickyRow(scope.headerRow, slotIndex)}
        >
          <div className="diff-gutter">
            {numbers !== "new" && <span className="diff-ln">{row.oldLine}</span>}
            {numbers !== "old" && <span className="diff-ln">{row.newLine}</span>}
            <span className="diff-mark">{row.kind === "add" ? "+" : row.kind === "del" ? "−" : ""}</span>
          </div>
          <div className="diff-sticky-code">
            {renderCode(
              row.text,
              highlight?.tokens(scope.headerRow),
              highlight?.classes(scope.headerRow) ?? NO_CLASSES,
              NO_LAYERS,
            )}
          </div>
        </div>
      );
    });

  return (
    <div className="relative flex min-h-0 flex-1">
      <div
        ref={scroller}
        className="diff min-w-0 flex-1 overflow-auto bg-bg outline-none"
        style={{ "--split": `${splitRatio * 100}%` } as React.CSSProperties}
        data-wrap={wrapping}
        tabIndex={-1}
        onWheel={forgetCursor}
        onPointerDown={forgetCursor}
        onKeyDown={(event) => {
          if (SCROLL_KEYS.has(event.key)) forgetCursor();
        }}
        onScroll={(event) => {
          const top = event.currentTarget.scrollTop;
          if (!isPreview) scrollMemory.set(path, top);
          if (hasStickyScopes) setScrollTop(top);
        }}
      >
        <span ref={probe} aria-hidden className="pointer-events-none invisible absolute whitespace-pre">
          {"0".repeat(100)}
        </span>
        <div
          className="relative"
          style={{
            height: scrollContentHeight,
            minWidth: contentWidth ?? "100%",
          }}
        >
          {stickyFrameHeight > 0 && (
            <div className="diff-sticky" aria-label="Enclosing signatures">
              <div
                className="diff-sticky-frame"
                style={
                  !stickyScrollWithEditor && !wrapping && viewport.width > 0
                    ? { height: stickyFrameHeight, position: "sticky", left: 0, width: viewport.width }
                    : { height: stickyFrameHeight }
                }
              >
                {mode === "unified" ? (
                  renderStickyStack(unifiedSticky, "both")
                ) : (
                  <div className="diff-sticky-split">
                    <div className="diff-sticky-half">{renderStickyStack(splitLeftSticky, "old")}</div>
                    <div className="diff-sticky-half">{renderStickyStack(splitRightSticky, "new")}</div>
                  </div>
                )}
              </div>
            </div>
          )}
          {floatingComments && (layout.floatingThreads.length > 0 || layout.floatingComposer !== null) && (
            <FloatingCommentsLayer
              key={path}
              path={path}
              floatingThreads={layout.floatingThreads}
              floatingComposer={layout.floatingComposer}
              rowToItem={layout.rowToItem}
              measurements={virtualizer.measurementsCache}
              viewportWidth={viewport.width}
              contentHeight={contentHeight}
              viewportHeight={viewport.height}
              mode={mode}
              splitRatio={splitRatio}
              gutterWidth={mode === "split" ? LINE_NUMBER_WIDTH + MARK_WIDTH : LINE_NUMBER_WIDTH * 2 + MARK_WIDTH}
              pull={pull}
              actions={actions}
              cursorSession={cursorSession}
              hasPendingReview={hasPendingReview}
              canPostToGitHub={canPostToGitHub}
              focusedId={focusedFloatingId}
              hoveredId={hoveredFloatingId}
              onFocusWindow={setFocusedFloatingId}
              onHoverWindow={setHoveredFloatingId}
              onExpandedChange={setOpen}
              onSubmitComment={submitComment}
              onSubmitToCursor={submitToCursor}
              onCloseComposer={closeComposer}
              onMaxBottomChange={setFloatingMaxBottom}
            />
          )}
          {virtualizer.getVirtualItems().map((virtual) => {
            const item = items[virtual.index];
            // Lines have a known height unless they wrap; everything else is measured.
            const measured = wrapping || (item.type !== "line" && item.type !== "pair");
            return (
              <div
                key={virtual.key}
                data-index={virtual.index}
                ref={measured ? virtualizer.measureElement : undefined}
                className="absolute left-0 w-full"
                style={{ top: virtual.start }}
              >
                {renderItem(item, virtual.index)}
              </div>
            );
          })}
        </div>
      </div>
      {mode === "split" && viewport.width > 0 && <SplitHandle ratio={splitRatio} width={viewport.width} />}
      <OverviewRuler
        items={items}
        hiddenThreads={layout.collapsedThreads}
        openThreads={layout.openRowThreads}
        total={scrollContentHeight}
        measurements={virtualizer.measurementsCache}
        onJump={(offset) => {
          const clamped = Math.min(Math.max(0, contentHeight - 1), offset);
          const target = virtualizer.getVirtualItemForOffset(clamped);
          if (!target) return;
          forgetCursor();
          virtualizer.scrollToIndex(target.index, { align: "center" });
        }}
      />
      {find && (
        <FindBar
          query={find.query}
          onChange={(query) => {
            lastFindQuery = query;
            setFind({ query, at: find.at });
          }}
          current={currentMatch}
          total={matches.length}
          error={compiled.error}
          focusRequest={findFocus}
          onStep={stepFind}
          onClose={closeFind}
        />
      )}
    </div>
  );
}

const NO_CLASSES: string[] = [];
const NO_LAYERS: { ranges: readonly Range[]; className: string }[] = [];
const EMPTY_STICKY: StickyHeaderState = { scopes: [], lastLineOffset: 0 };

const MIN_SPLIT = 0.2;
const MAX_SPLIT = 0.8;

const clampSplit = (ratio: number) => Math.min(MAX_SPLIT, Math.max(MIN_SPLIT, ratio));

/** Drags the line between the halves of split view. Double-click puts it back in the middle. */
const SPLIT_HOVER_DELAY_MS = 200;

function SplitHandle({ ratio, width }: { ratio: number; width: number }) {
  const pressed = useRef(false);
  const hoverTimer = useRef<ReturnType<typeof setTimeout> | null>(null);
  const [dragging, setDragging] = useState(false);
  const [hovered, setHovered] = useState(false);
  const clearHoverTimer = useCallback(() => {
    if (hoverTimer.current !== null) {
      clearTimeout(hoverTimer.current);
      hoverTimer.current = null;
    }
  }, []);
  useEffect(() => clearHoverTimer, [clearHoverTimer]);
  const active = dragging || hovered;
  return (
    <div
      role="separator"
      aria-orientation="vertical"
      aria-label="Resize split view"
      aria-valuemin={MIN_SPLIT * 100}
      aria-valuemax={MAX_SPLIT * 100}
      aria-valuenow={Math.round(ratio * 100)}
      tabIndex={0}
      title="Drag to resize. Double-click to center."
      className={cn(
        "absolute inset-y-0 z-[5] w-[7px] -translate-x-[3px] outline-none",
        active && "cursor-col-resize",
      )}
      style={{ left: Math.round(width * ratio) }}
      onPointerEnter={(event) => {
        if (event.pointerType === "touch" || pressed.current) return;
        clearHoverTimer();
        hoverTimer.current = setTimeout(() => {
          hoverTimer.current = null;
          setHovered(true);
        }, SPLIT_HOVER_DELAY_MS);
      }}
      onPointerLeave={() => {
        clearHoverTimer();
        if (!pressed.current) setHovered(false);
      }}
      onPointerDown={(event) => {
        event.preventDefault();
        clearHoverTimer();
        event.currentTarget.setPointerCapture(event.pointerId);
        pressed.current = true;
        setDragging(true);
      }}
      onPointerMove={(event) => {
        const container = event.currentTarget.parentElement;
        if (!pressed.current || !container) return;
        const left = container.getBoundingClientRect().left;
        setPrefs({ splitRatio: clampSplit((event.clientX - left) / width) });
      }}
      onPointerUp={(event) => {
        pressed.current = false;
        setDragging(false);
        const rect = event.currentTarget.getBoundingClientRect();
        const inside =
          event.pointerType !== "touch" &&
          event.clientX >= rect.left &&
          event.clientX <= rect.right &&
          event.clientY >= rect.top &&
          event.clientY <= rect.bottom;
        setHovered(inside);
      }}
      onPointerCancel={() => {
        clearHoverTimer();
        pressed.current = false;
        setDragging(false);
        setHovered(false);
      }}
      onDoubleClick={() => {
        clearHoverTimer();
        setHovered(false);
        setPrefs({ splitRatio: 0.5 });
      }}
      onKeyDown={(event) => {
        if (event.key !== "ArrowLeft" && event.key !== "ArrowRight") return;
        event.preventDefault();
        setPrefs({ splitRatio: clampSplit(ratio + (event.key === "ArrowLeft" ? -0.02 : 0.02)) });
      }}
    >
      <div className={cn("mx-auto h-full w-px", active && "bg-drag")} />
    </div>
  );
}

/** Keys with which the browser scrolls a focused scroll container. Space marks the file viewed instead. */
const SCROLL_KEYS = new Set(["ArrowUp", "ArrowDown", "PageUp", "PageDown", "Home", "End"]);

type Mark = "add" | "del" | "both" | "thread";

/**
 * A map of the whole file beside the scrollbar: where the changes and
 * conversations are, however long the file is. Marks sit where their rows are
 * in the scrolled content, as the scrollbar measures it, so they line up with
 * its thumb. Clicking jumps there.
 */
const OverviewRuler = memo(function OverviewRuler({
  items,
  hiddenThreads,
  openThreads,
  measurements,
  total,
  onJump,
}: {
  items: DisplayItem[];
  /** Conversations shown only as a gutter mark, by row. */
  hiddenThreads: ReadonlyMap<number, unknown>;
  /** Conversations open in floating windows, by row. */
  openThreads: ReadonlyMap<number, unknown>;
  /** Where each item starts and ends in the scrolled content, measured or estimated. */
  measurements: readonly { start: number; end: number }[];
  /** The height of the scrolled content. */
  total: number;
  /** Called with the place in the scrolled content that was clicked. */
  onJump: (offset: number) => void;
}) {
  const runs = useMemo(() => {
    const out: { start: number; end: number; mark: Mark }[] = [];
    let run: { start: number; end: number; mark: Mark } | null = null;
    const flush = () => {
      if (run) out.push(run);
      run = null;
    };
    const hasRowThread = (row: number) => hiddenThreads.has(row) || openThreads.has(row);
    items.forEach((item, index) => {
      let mark: Mark | null = null;
      if (item.type === "thread") mark = "thread";
      else if (item.type === "line" && hasRowThread(item.cell.index)) mark = "thread";
      else if (
        item.type === "pair" &&
        ((item.left && hasRowThread(item.left.index)) || (item.right && hasRowThread(item.right.index)))
      ) {
        mark = "thread";
      } else if (item.type === "line" && item.cell.row.kind !== "context") mark = item.cell.row.kind;
      else if (item.type === "pair" && item.left !== item.right) {
        mark = item.left && item.right ? "both" : item.left ? "del" : "add";
      }
      if (run && mark === run.mark) {
        run.end = index + 1;
      } else {
        flush();
        if (mark) run = { start: index, end: index + 1, mark };
      }
    });
    flush();
    return out;
  }, [items, hiddenThreads, openThreads]);

  const marks = useMemo(() => {
    if (total <= 0) return [];
    const out: { top: number; height: number; mark: Mark }[] = [];
    const coalesce = runs.length > 300;
    for (const run of runs) {
      const first = measurements[run.start];
      const last = measurements[run.end - 1];
      if (!first || !last) continue;
      const top = (first.start / total) * 100;
      const height = ((last.end - first.start) / total) * 100;
      const prev = out[out.length - 1];
      if (coalesce && run.mark !== "thread" && prev && prev.mark === run.mark && top - (prev.top + prev.height) < 0.15) {
        prev.height = Math.max(prev.height, top + height - prev.top);
      } else {
        out.push({ top, height, mark: run.mark });
      }
    }
    return out;
  }, [runs, measurements, total]);

  return (
    <div
      className="relative w-3 shrink-0 border-l border-line-soft bg-panel"
      onMouseDown={(event) => {
        const box = event.currentTarget.getBoundingClientRect();
        const fraction = (event.clientY - box.top) / box.height;
        onJump(Math.min(total - 1, Math.max(0, fraction * total)));
      }}
    >
      {marks.map((mark) => (
        <div
          key={`${mark.top}:${mark.mark}`}
          className="absolute"
          style={{
            top: `${mark.top}%`,
            height: `max(2px, ${mark.height}%)`,
            ...RULER_STYLE[mark.mark],
          }}
        />
      ))}
    </div>
  );
});

const RULER_STYLE: Record<Mark, React.CSSProperties> = {
  add: { left: 3, right: 3, background: "var(--add)" },
  del: { left: 3, right: 3, background: "var(--del)" },
  both: { left: 3, right: 3, background: "linear-gradient(90deg, var(--del) 50%, var(--add) 50%)" },
  thread: { left: 1, right: 1, background: "var(--accent)", borderRadius: 2 },
};
