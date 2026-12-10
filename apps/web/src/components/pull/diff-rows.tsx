"use client";

import { MessageSquareCheck, MessageSquareText, Plus } from "lucide-react";
import { memo, type ReactNode } from "react";

import type { Range } from "@/lib/diff/intraline";
import type { Cell } from "@/lib/diff/layout";
import type { DiffRow } from "@/lib/diff/model";
import type { DiffSide, ReviewThread } from "@/lib/github/types";
import type { LineTokens } from "@/lib/highlight/protocol";

/** The side of the diff a row's comments attach to. */
export function rowSide(row: DiffRow): DiffSide {
  return row.kind === "del" ? "LEFT" : "RIGHT";
}

/** Sorted, non-overlapping ranges drawn with one class. */
interface Layer {
  ranges: readonly Range[];
  className: string;
}

/**
 * Renders a line as spans, combining syntax colours with layers of ranges:
 * what changed within the line, and find matches. Any input may be absent.
 */
export function renderCode(
  text: string,
  tokens: LineTokens | undefined,
  classes: string[],
  layers: Layer[],
): ReactNode {
  const used = layers.filter((layer) => layer.ranges.length > 0);
  if (!tokens && used.length === 0) return text;

  // Token runs as [start, class], and every position where some style changes.
  const runs: [number, string | undefined][] = [];
  const cuts = [0, text.length];
  let position = 0;
  if (tokens) {
    for (let i = 0; i < tokens.length && position < text.length; i += 2) {
      runs.push([position, classes[tokens[i + 1]]]);
      cuts.push(position);
      position = Math.min(text.length, position + tokens[i]);
    }
  }
  const tokenEnd = position;
  for (const layer of used) {
    for (const [start, end] of layer.ranges) cuts.push(start, end);
  }
  const points = [...new Set(cuts)].filter((p) => p >= 0 && p <= text.length).sort((a, b) => a - b);

  const spans: ReactNode[] = [];
  let run = 0;
  const cursors = used.map(() => 0);
  for (let k = 0; k + 1 < points.length; k++) {
    const start = points[k];
    const end = points[k + 1];
    while (run + 1 < runs.length && runs[run + 1][0] <= start) run++;
    const names: string[] = [];
    const token = start < tokenEnd ? runs[run]?.[1] : undefined;
    if (token) names.push(token);
    used.forEach((layer, j) => {
      while (cursors[j] < layer.ranges.length && layer.ranges[cursors[j]][1] <= start) cursors[j]++;
      const range = layer.ranges[cursors[j]];
      if (range && range[0] <= start) names.push(layer.className);
    });
    spans.push(
      <span key={start} className={names.length > 0 ? names.join(" ") : undefined}>
        {text.slice(start, end)}
      </span>,
    );
  }
  return spans;
}

/** Find matches within one line, and the one that is current if it is on this line. */
export interface FoundInLine {
  ranges: readonly Range[];
  current: Range | null;
}

function layersFor(changed: Range[] | undefined, found: FoundInLine | undefined): Layer[] {
  const layers: Layer[] = [];
  if (changed) layers.push({ ranges: changed, className: "chg" });
  if (found) {
    layers.push({ ranges: found.ranges, className: "find-hit" });
    if (found.current) layers.push({ ranges: [found.current], className: "find-current" });
  }
  return layers;
}

export type SelectHandler = (rowIndex: number, side: DiffSide, extend: boolean) => void;
export type CommentHandler = (rowIndex: number, side: DiffSide) => void;
/** A press on a line number, or on its comment button with `comment`, which a drag extends over more lines. */
export type LineDragHandler = (rowIndex: number, side: DiffSide, comment: boolean) => void;
export type OpenThreadsHandler = (threads: readonly ReviewThread[]) => void;

function conversations(threads: readonly ReviewThread[]): string {
  const resolved = threads.filter((thread) => thread.isResolved).length;
  const count = threads.length === 1 ? "1 conversation" : `${threads.length} conversations`;
  if (resolved === 0) return count;
  if (resolved === threads.length) return threads.length === 1 ? "1 resolved conversation" : `${count}, resolved`;
  return `${count}, ${resolved} resolved`;
}

interface CodeCellProps {
  cell: Cell;
  /** Which line numbers to show: both for unified view, one for each half of split view. */
  numbers: "both" | "old" | "new";
  /** Whether this cell can be selected and commented on. */
  interactive: boolean;
  /** Allows selecting unchanged lines outside diff hunks (e.g. for sending to Cursor). */
  allowAllLines: boolean;
  tokens: LineTokens | undefined;
  classes: string[];
  found: FoundInLine | undefined;
  selected: boolean;
  /** Hidden conversations on this line, marked in the gutter. */
  collapsed: readonly ReviewThread[] | undefined;
  /** Open floating conversations anchored to this line, marked in the gutter. */
  openFloating?: readonly ReviewThread[] | undefined;
  /** Soft highlight when the floating window anchored to this line is hovered or focused. */
  threadHighlight?: boolean;
  onSelect: SelectHandler;
  onComment: CommentHandler;
  onLineDrag: LineDragHandler;
  onOpenThreads: OpenThreadsHandler;
  onToggleFloatingThreads?: OpenThreadsHandler;
}

const MARKS = { add: "+", del: "−", context: "" } as const;
const KINDS = { add: "Added line", del: "Removed line", context: "Line" } as const;

/** What a line is to someone who cannot see its colour: its kind and number. */
function lineLabel(row: DiffRow, numbers: CodeCellProps["numbers"]): string {
  const number =
    numbers === "old" ? row.oldLine : numbers === "new" ? row.newLine : (row.newLine ?? row.oldLine);
  return number == null ? KINDS[row.kind] : `${KINDS[row.kind]} ${number}`;
}

function CodeCell({
  cell,
  numbers,
  interactive,
  allowAllLines,
  tokens,
  classes,
  found,
  selected,
  collapsed,
  openFloating,
  threadHighlight,
  onSelect,
  onComment,
  onLineDrag,
  onOpenThreads,
  onToggleFloatingThreads,
}: CodeCellProps) {
  const { row, index } = cell;
  const side = rowSide(row);
  const canComment = interactive && (allowAllLines || row.commentable);
  const select = canComment
    ? (event: React.MouseEvent) => onSelect(index, side, event.shiftKey)
    : undefined;
  const drag = (comment: boolean) =>
    canComment
      ? (event: React.PointerEvent) => {
          if (event.button !== 0) return;
          // Keeps the press from starting a text selection.
          event.preventDefault();
          onLineDrag(index, side, comment);
        }
      : undefined;

  const hasCollapsed = Boolean(collapsed && collapsed.length > 0);
  const hasOpenFloating = Boolean(openFloating && openFloating.length > 0);
  const markThreads = hasCollapsed && hasOpenFloating
    ? [...openFloating!, ...collapsed!]
    : hasCollapsed
      ? collapsed
      : hasOpenFloating
        ? openFloating
        : undefined;
  const allOpenFloating = hasOpenFloating && !hasCollapsed;

  return (
    <div
      className="diff-cell"
      data-row={index}
      role="group"
      aria-label={lineLabel(row, numbers)}
      data-kind={row.kind}
      data-selected={selected || undefined}
      data-thread-highlight={threadHighlight || undefined}
    >
      <div className="diff-gutter">
        {markThreads && (
          <button
            type="button"
            className="diff-thread-mark"
            data-open={markThreads.some((thread) => !thread.isResolved) || undefined}
            data-floating-open={allOpenFloating || undefined}
            aria-label={allOpenFloating ? `Hide ${conversations(markThreads)}` : `Show ${conversations(markThreads)}`}
            title={
              allOpenFloating
                ? `${conversations(markThreads)}. Click to hide.`
                : `${conversations(markThreads)}. Click to show.`
            }
            onClick={() => {
              if (hasCollapsed) onOpenThreads(collapsed!);
              else if (openFloating && onToggleFloatingThreads) onToggleFloatingThreads(openFloating);
            }}
          >
            {markThreads.some((thread) => !thread.isResolved) ? (
              <MessageSquareText size={12} />
            ) : (
              <MessageSquareCheck size={12} />
            )}
          </button>
        )}
        {numbers !== "new" && (
          <span
            className="diff-ln"
            data-clickable={canComment || undefined}
            onClick={select}
            onPointerDown={drag(false)}
          >
            {row.oldLine}
          </span>
        )}
        {numbers !== "old" && (
          <span
            className="diff-ln"
            data-clickable={canComment || undefined}
            onClick={select}
            onPointerDown={drag(false)}
          >
            {row.newLine}
          </span>
        )}
        <span className="diff-mark">
          {MARKS[row.kind]}
          {canComment && (
            <button
              type="button"
              className="diff-add-comment"
              aria-label="Comment on this line"
              title="Comment on this line. Drag to comment on several."
              onClick={() => onComment(index, side)}
              onPointerDown={drag(true)}
            >
              <Plus size={13} strokeWidth={2.5} />
            </button>
          )}
        </span>
      </div>
      <span className="diff-code">
        {renderCode(row.text, tokens, classes, layersFor(row.changed, found))}
        {row.noEol && <span className="no-eol font-sans text-[11px]">no newline at end of file</span>}
      </span>
    </div>
  );
}

interface LineRowProps {
  cell: Cell;
  tokens: LineTokens | undefined;
  classes: string[];
  found: FoundInLine | undefined;
  selected: boolean;
  collapsed: readonly ReviewThread[] | undefined;
  openFloating?: readonly ReviewThread[] | undefined;
  threadHighlight?: boolean;
  active: boolean;
  /** No selecting or commenting. */
  readOnly: boolean;
  allowAllLines: boolean;
  onSelect: SelectHandler;
  onComment: CommentHandler;
  onLineDrag: LineDragHandler;
  onOpenThreads: OpenThreadsHandler;
  onToggleFloatingThreads?: OpenThreadsHandler;
}

/** One line of the unified view. */
export const LineRow = memo(function LineRow({ active, readOnly, ...cell }: LineRowProps) {
  return (
    <div className="diff-row" data-active={active || undefined}>
      <CodeCell numbers="both" interactive={!readOnly} {...cell} />
    </div>
  );
});

interface PairRowProps {
  left: Cell | null;
  right: Cell | null;
  leftTokens: LineTokens | undefined;
  rightTokens: LineTokens | undefined;
  leftClasses: string[];
  rightClasses: string[];
  leftFound: FoundInLine | undefined;
  rightFound: FoundInLine | undefined;
  leftSelected: boolean;
  rightSelected: boolean;
  leftCollapsed: readonly ReviewThread[] | undefined;
  rightCollapsed: readonly ReviewThread[] | undefined;
  leftOpenFloating?: readonly ReviewThread[] | undefined;
  rightOpenFloating?: readonly ReviewThread[] | undefined;
  leftThreadHighlight?: boolean;
  rightThreadHighlight?: boolean;
  active: boolean;
  readOnly: boolean;
  allowAllLines: boolean;
  onSelect: SelectHandler;
  onComment: CommentHandler;
  onLineDrag: LineDragHandler;
  onOpenThreads: OpenThreadsHandler;
  onToggleFloatingThreads?: OpenThreadsHandler;
}

/** One line of the split view: the old file on the left, the new file on the right. */
export const PairRow = memo(function PairRow({
  left,
  right,
  leftTokens,
  rightTokens,
  leftClasses,
  rightClasses,
  leftFound,
  rightFound,
  leftSelected,
  rightSelected,
  leftCollapsed,
  rightCollapsed,
  leftOpenFloating,
  rightOpenFloating,
  leftThreadHighlight,
  rightThreadHighlight,
  active,
  readOnly,
  allowAllLines,
  onSelect,
  onComment,
  onLineDrag,
  onOpenThreads,
  onToggleFloatingThreads,
}: PairRowProps) {
  // An unchanged line appears on both sides but is one line of the new file,
  // so only its right half takes comments.
  const isContext = left !== null && left === right;
  return (
    <div className="diff-row diff-pair" data-active={active || undefined}>
      {left ? (
        <CodeCell
          cell={left}
          numbers="old"
          interactive={!readOnly && !isContext}
          allowAllLines={allowAllLines}
          tokens={leftTokens}
          classes={leftClasses}
          found={leftFound}
          selected={leftSelected}
          collapsed={leftCollapsed}
          openFloating={leftOpenFloating}
          threadHighlight={leftThreadHighlight}
          onSelect={onSelect}
          onComment={onComment}
          onLineDrag={onLineDrag}
          onOpenThreads={onOpenThreads}
          onToggleFloatingThreads={onToggleFloatingThreads}
        />
      ) : (
        <div className="diff-cell" data-kind="empty" />
      )}
      {right ? (
        <CodeCell
          cell={right}
          numbers="new"
          interactive={!readOnly}
          allowAllLines={allowAllLines}
          tokens={rightTokens}
          classes={rightClasses}
          found={rightFound}
          selected={rightSelected}
          collapsed={rightCollapsed}
          openFloating={rightOpenFloating}
          threadHighlight={rightThreadHighlight}
          onSelect={onSelect}
          onComment={onComment}
          onLineDrag={onLineDrag}
          onOpenThreads={onOpenThreads}
          onToggleFloatingThreads={onToggleFloatingThreads}
        />
      ) : (
        <div className="diff-cell" data-kind="empty" />
      )}
    </div>
  );
});
