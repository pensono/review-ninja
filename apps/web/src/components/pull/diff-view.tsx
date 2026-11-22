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

import {
  buildLayout,
  type ComposerAnchor,
  type DisplayItem,
  type ViewMode,
} from "@/lib/diff/layout";
import type { DiffRow, FileDiff } from "@/lib/diff/model";
import type { DiffSide, PullDetail, ReviewThread } from "@/lib/github/types";
import { useDiffHighlight } from "@/lib/highlight/client";
import type { PullActions } from "@/lib/pull-hooks";

import { LineRow, PairRow, rowSide } from "./diff-rows";
import { Composer, ThreadCard } from "./thread";

const ROW_HEIGHT = 20;
const BAND_HEIGHT = 28;
/** Space kept above a line that navigation scrolls to, so it has context. */
const SCROLL_PADDING = 60;
const LINE_NUMBER_WIDTH = 48;
const MARK_WIDTH = 20;
const CODE_PADDING = 16;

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
  threads: readonly ReviewThread[];
  pull: PullDetail;
  actions: PullActions;
  mode: ViewMode;
  wrap: boolean;
  collapseUnchanged: boolean;
  /** Where to start: at a particular change, or at a conversation. */
  initialPosition: "first-change" | "last-change" | { threadId: string } | null;
  /** Remembers the scroll offset between visits to the same file. */
  scrollMemory: Map<string, number>;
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
 * part of the diff. Returns the range if it qualifies, otherwise just its end.
 */
function validRange(rows: DiffRow[], side: DiffSide, a: number, b: number): Selection {
  const start = Math.min(a, b);
  const end = Math.max(a, b);
  for (let i = start; i <= end; i++) {
    if (onSide(rows[i], side) && !rows[i].commentable) return { side, start: b, end: b };
  }
  // The range must begin and end on lines that exist on this side.
  if (!onSide(rows[start], side) || !onSide(rows[end], side)) return { side, start: b, end: b };
  return { side, start, end };
}

/** Columns a line occupies, counting a tab as up to the tab size. */
function visualLength(text: string): number {
  if (!text.includes("\t")) return text.length;
  let columns = 0;
  for (const char of text) columns += char === "\t" ? 4 - (columns % 4) : 1;
  return columns;
}

export function DiffView({
  ref,
  path,
  diff,
  threads,
  pull,
  actions,
  mode,
  wrap,
  collapseUnchanged,
  initialPosition,
  scrollMemory,
}: DiffViewProps) {
  const scroller = useRef<HTMLDivElement>(null);
  const [viewport, setViewport] = useState({ width: 0, height: 0 });
  const [charWidth, setCharWidth] = useState(7.2);
  const probe = useRef<HTMLSpanElement>(null);

  const [expandedFolds, setExpandedFolds] = useState<ReadonlySet<number>>(() => new Set());
  const [selection, setSelection] = useState<Selection | null>(null);
  const [composer, setComposer] = useState<ComposerAnchor | "file" | null>(null);
  const [activeItem, setActiveItem] = useState<number | null>(null);

  const highlight = useDiffHighlight(path, diff);
  // Split view always wraps: each half is too narrow to scroll sideways usefully.
  const wrapping = wrap || mode === "split";

  const layout = useMemo(
    () => buildLayout({ diff, mode, collapseUnchanged, expandedFolds, threads, composer }),
    [diff, mode, collapseUnchanged, expandedFolds, threads, composer],
  );
  const { items } = layout;

  useLayoutEffect(() => {
    const element = scroller.current;
    if (!element) return;
    const measure = () => setViewport({ width: element.clientWidth, height: element.clientHeight });
    measure();
    const observer = new ResizeObserver(measure);
    observer.observe(element);
    if (probe.current) setCharWidth(probe.current.getBoundingClientRect().width / 100);
    return () => observer.disconnect();
  }, []);

  /** Characters that fit on one visual line of code, used to predict wrapped heights. */
  const columns = useMemo(() => {
    const gutter =
      mode === "split" ? LINE_NUMBER_WIDTH + MARK_WIDTH : LINE_NUMBER_WIDTH * 2 + MARK_WIDTH;
    const cell = mode === "split" ? viewport.width / 2 : viewport.width;
    return Math.max(20, Math.floor((cell - gutter - CODE_PADDING) / charWidth));
  }, [mode, viewport.width, charWidth]);

  const layoutKey = `${mode}:${wrapping ? "wrap" : "nowrap"}`;

  const estimateSize = useCallback(
    (index: number) => {
      const item = items[index];
      switch (item.type) {
        case "line":
          return wrapping
            ? Math.max(1, Math.ceil(visualLength(item.cell.row.text) / columns)) * ROW_HEIGHT
            : ROW_HEIGHT;
        case "pair": {
          const longest = Math.max(
            item.left ? visualLength(item.left.row.text) : 0,
            item.right ? visualLength(item.right.row.text) : 0,
          );
          return Math.max(1, Math.ceil(longest / columns)) * ROW_HEIGHT;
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
    [items, wrapping, columns],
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

  // The width to scroll sideways through when lines do not wrap.
  const contentWidth = useMemo(() => {
    if (wrapping) return undefined;
    let longest = 0;
    for (const row of diff.rows) longest = Math.max(longest, visualLength(row.text));
    return LINE_NUMBER_WIDTH * 2 + MARK_WIDTH + CODE_PADDING + Math.ceil(longest * charWidth) + 8;
  }, [wrapping, diff, charWidth]);

  // ---- Navigation ---------------------------------------------------------

  /**
   * The change last jumped to. It is trusted only until the user scrolls by
   * hand; after that the next jump is worked out from what is on screen.
   */
  const cursor = useRef<number | null>(null);

  const jumpTo = useCallback(
    (changeIndex: number) => {
      const item = layout.changeItems[changeIndex];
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

  // Position the view once per file: where the user left it, else at a
  // requested conversation or change, else at the first change if it is out of sight.
  const positioned = useRef(false);
  useEffect(() => {
    if (positioned.current || viewport.height === 0) return;
    positioned.current = true;

    if (initialPosition && typeof initialPosition === "object") {
      const index = items.findIndex(
        (item) => item.type === "thread" && item.thread.id === initialPosition.threadId,
      );
      if (index !== -1) virtualizer.scrollToIndex(index, { align: "center" });
      return;
    }
    const changes = layout.changeItems;
    if (changes.length === 0) return;
    if (initialPosition === "last-change") return jumpTo(changes.length - 1);
    if (initialPosition === "first-change") return jumpTo(0);
    if (scrollMemory.has(path)) return;

    const first = virtualizer.measurementsCache[changes[0]]?.start ?? changes[0] * ROW_HEIGHT;
    if (first > viewport.height * 0.6) {
      virtualizer.scrollToOffset(first - Math.round(viewport.height / 3));
      cursor.current = 0;
    }
  }, [viewport.height, initialPosition, items, layout.changeItems, virtualizer, jumpTo, scrollMemory, path]);

  const forgetCursor = useCallback(() => {
    cursor.current = null;
  }, []);

  // ---- Selection and commenting ------------------------------------------

  const rows = diff.rows;

  const select = useCallback(
    (rowIndex: number, side: DiffSide, extend: boolean) => {
      setSelection((current) => {
        if (extend && current && current.side === side) {
          // Extend from whichever end is farther from the click.
          const anchor =
            Math.abs(rowIndex - current.start) >= Math.abs(rowIndex - current.end)
              ? current.start
              : current.end;
          return validRange(rows, side, anchor, rowIndex);
        }
        if (current && current.side === side && current.start === rowIndex && current.end === rowIndex) {
          return null;
        }
        return { side, start: rowIndex, end: rowIndex };
      });
    },
    [rows],
  );

  const selectionRef = useRef(selection);
  useEffect(() => {
    selectionRef.current = selection;
  }, [selection]);

  const openComposer = useCallback((rowIndex: number, side: DiffSide) => {
    const current = selectionRef.current;
    const inSelection =
      current && current.side === side && rowIndex >= current.start && rowIndex <= current.end;
    const range = inSelection ? current : { side, start: rowIndex, end: rowIndex };
    setSelection(range);
    setComposer({ side, startRowIndex: range.start, rowIndex: range.end });
  }, []);

  useImperativeHandle(
    ref,
    () => ({
      goToChange,
      commentOnSelection() {
        const current = selectionRef.current;
        if (!current) return false;
        setComposer({ side: current.side, startRowIndex: current.start, rowIndex: current.end });
        return true;
      },
      commentOnFile() {
        setComposer("file");
        virtualizer.scrollToOffset(0);
      },
      clearSelection() {
        if (!selectionRef.current) return false;
        setSelection(null);
        return true;
      },
    }),
    [goToChange, virtualizer],
  );

  const closeComposer = useCallback(() => {
    setComposer(null);
    setSelection(null);
  }, []);

  const submitComment = useCallback(
    async (body: string, publish: boolean) => {
      if (composer === null) return;
      if (composer === "file") {
        await actions.addThread({ path, body, publish });
      } else {
        const { side, startRowIndex, rowIndex } = composer;
        const line = lineOf(rows[rowIndex], side);
        const startLine = lineOf(rows[startRowIndex], side);
        if (line === null) return;
        await actions.addThread({
          path,
          body,
          publish,
          line,
          side,
          ...(startLine !== null && startLine !== line ? { startLine, startSide: side } : {}),
        });
      }
      closeComposer();
    },
    [composer, actions, path, rows, closeComposer],
  );

  const isSelected = (rowIndex: number, side: DiffSide) =>
    selection !== null &&
    selection.side === side &&
    rowIndex >= selection.start &&
    rowIndex <= selection.end &&
    onSide(rows[rowIndex], side);

  const hasPendingReview = pull.pendingReviewId !== null;

  // ---- Rendering ----------------------------------------------------------

  /** Places non-code content beside the code column, on the correct half in split view. */
  const aside = (side: DiffSide, detached: boolean, children: ReactNode) => {
    const card = <div className="max-w-[760px]">{children}</div>;
    const sticky = wrapping ? undefined : { width: viewport.width };
    if (mode === "split" && !detached) {
      return (
        <div className="flex border-y border-line-soft bg-panel">
          <div className="w-1/2 min-w-0 py-2 pr-3 pl-[68px]">{side === "LEFT" && card}</div>
          <div className="w-1/2 min-w-0 border-l border-line py-2 pr-3 pl-[68px]">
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
      case "line":
        return (
          <LineRow
            cell={item.cell}
            tokens={highlight?.tokens(item.cell.index)}
            classes={highlight?.classes(item.cell.index) ?? NO_CLASSES}
            selected={isSelected(item.cell.index, rowSide(item.cell.row))}
            active={activeItem === index}
            onSelect={select}
            onComment={openComposer}
          />
        );
      case "pair":
        return (
          <PairRow
            left={item.left}
            right={item.right}
            leftTokens={item.left ? highlight?.tokens(item.left.index) : undefined}
            rightTokens={item.right ? highlight?.tokens(item.right.index) : undefined}
            leftClasses={(item.left && highlight?.classes(item.left.index)) || NO_CLASSES}
            rightClasses={(item.right && highlight?.classes(item.right.index)) || NO_CLASSES}
            leftSelected={item.left !== null && item.left !== item.right && isSelected(item.left.index, "LEFT")}
            rightSelected={item.right !== null && isSelected(item.right.index, "RIGHT")}
            active={activeItem === index}
            onSelect={select}
            onComment={openComposer}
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
        return aside(
          item.side,
          item.detached,
          <ThreadCard
            thread={item.thread}
            hasPendingReview={hasPendingReview}
            actions={actions}
            location={item.detached && item.thread.subjectType === "FILE" ? "Whole file" : undefined}
          />,
        );
      case "composer": {
        const anchor = item.anchor;
        let target = "Commenting on this file";
        if (anchor) {
          const end = lineOf(rows[anchor.rowIndex], anchor.side);
          const start = lineOf(rows[anchor.startRowIndex], anchor.side);
          target = start !== null && start !== end ? `Commenting on lines ${start}–${end}` : `Commenting on line ${end}`;
        }
        return aside(
          anchor?.side ?? "RIGHT",
          anchor === null,
          <div className="rounded-lg border border-line bg-raised p-3 shadow-[0_1px_2px_rgb(0_0_0/0.04)]">
            <div className="mb-2 font-sans text-[11px] text-fg-3">{target}</div>
            <Composer
              draftKey={`new:${pull.id}:${path}`}
              placeholder="Leave a comment"
              hasPendingReview={hasPendingReview}
              onSubmit={submitComment}
              onCancel={closeComposer}
            />
          </div>,
        );
      }
    }
  };

  return (
    <div className="relative flex min-h-0 flex-1">
      <div
        ref={scroller}
        className="diff min-w-0 flex-1 overflow-auto bg-bg outline-none"
        data-wrap={wrapping}
        tabIndex={-1}
        onWheel={forgetCursor}
        onPointerDown={forgetCursor}
        onKeyDown={(event) => {
          if (SCROLL_KEYS.has(event.key)) forgetCursor();
        }}
        onScroll={(event) => scrollMemory.set(path, event.currentTarget.scrollTop)}
      >
        <span ref={probe} aria-hidden className="pointer-events-none invisible absolute whitespace-pre">
          {"0".repeat(100)}
        </span>
        <div
          className="relative"
          style={{ height: virtualizer.getTotalSize(), minWidth: contentWidth ?? "100%" }}
        >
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
      <OverviewRuler
        items={items}
        onJump={(index) => {
          forgetCursor();
          virtualizer.scrollToIndex(index, { align: "center" });
        }}
      />
    </div>
  );
}

const NO_CLASSES: string[] = [];

/** Keys with which the browser scrolls a focused scroll container. */
const SCROLL_KEYS = new Set(["ArrowUp", "ArrowDown", "PageUp", "PageDown", "Home", "End", " "]);

type Mark = "add" | "del" | "both" | "thread";

/**
 * A map of the whole file beside the scrollbar: where the changes and
 * conversations are, however long the file is. Clicking jumps there.
 */
const OverviewRuler = memo(function OverviewRuler({
  items,
  onJump,
}: {
  items: DisplayItem[];
  onJump: (index: number) => void;
}) {
  const marks = useMemo(() => {
    const total = items.length;
    const out: { top: number; height: number; mark: Mark }[] = [];
    let run: { start: number; end: number; mark: Mark } | null = null;
    const flush = () => {
      if (run) {
        out.push({
          top: (run.start / total) * 100,
          height: ((run.end - run.start) / total) * 100,
          mark: run.mark,
        });
      }
      run = null;
    };
    items.forEach((item, index) => {
      let mark: Mark | null = null;
      if (item.type === "thread") mark = "thread";
      else if (item.type === "line" && item.cell.row.kind !== "context") mark = item.cell.row.kind;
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
  }, [items]);

  return (
    <div
      className="relative w-3 shrink-0 border-l border-line-soft bg-panel"
      onMouseDown={(event) => {
        const box = event.currentTarget.getBoundingClientRect();
        const fraction = (event.clientY - box.top) / box.height;
        onJump(Math.min(items.length - 1, Math.max(0, Math.floor(fraction * items.length))));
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
