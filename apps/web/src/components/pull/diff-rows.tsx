"use client";

import { Plus } from "lucide-react";
import { memo, type ReactNode } from "react";

import type { Range } from "@/lib/diff/intraline";
import type { Cell } from "@/lib/diff/layout";
import type { DiffRow } from "@/lib/diff/model";
import type { DiffSide } from "@/lib/github/types";
import type { LineTokens } from "@/lib/highlight/protocol";

/** The side of the diff a row's comments attach to. */
export function rowSide(row: DiffRow): DiffSide {
  return row.kind === "del" ? "LEFT" : "RIGHT";
}

/**
 * Renders a line as spans, combining syntax colours with the ranges that
 * changed within the line. Either input may be absent.
 */
function renderCode(
  text: string,
  tokens: LineTokens | undefined,
  classes: string[],
  changed: Range[] | undefined,
): ReactNode {
  if (!tokens && !changed) return text;

  const spans: ReactNode[] = [];
  let changedIndex = 0;

  /** Emits `[start, end)` in one style, split wherever a changed range begins or ends. */
  const emit = (start: number, end: number, className: string | undefined) => {
    let at = start;
    while (at < end) {
      while (changed && changedIndex < changed.length && changed[changedIndex][1] <= at) {
        changedIndex++;
      }
      const range = changed?.[changedIndex];
      let stop = end;
      let isChanged = false;
      if (range && range[0] < end) {
        if (range[0] > at) {
          stop = range[0];
        } else {
          stop = Math.min(end, range[1]);
          isChanged = true;
        }
      }
      const cls = isChanged ? (className ? `${className} chg` : "chg") : className;
      spans.push(
        <span key={at} className={cls}>
          {text.slice(at, stop)}
        </span>,
      );
      at = stop;
    }
  };

  let position = 0;
  if (tokens) {
    for (let i = 0; i < tokens.length && position < text.length; i += 2) {
      const end = Math.min(text.length, position + tokens[i]);
      emit(position, end, classes[tokens[i + 1]]);
      position = end;
    }
  }
  if (position < text.length) emit(position, text.length, undefined);
  return spans;
}

export type SelectHandler = (rowIndex: number, side: DiffSide, extend: boolean) => void;
export type CommentHandler = (rowIndex: number, side: DiffSide) => void;

interface CodeCellProps {
  cell: Cell;
  /** Which line numbers to show: both for unified view, one for each half of split view. */
  numbers: "both" | "old" | "new";
  /** Whether this cell can be selected and commented on. */
  interactive: boolean;
  tokens: LineTokens | undefined;
  classes: string[];
  selected: boolean;
  onSelect: SelectHandler;
  onComment: CommentHandler;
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
  tokens,
  classes,
  selected,
  onSelect,
  onComment,
}: CodeCellProps) {
  const { row, index } = cell;
  const side = rowSide(row);
  const canComment = interactive && row.commentable;
  const select = canComment
    ? (event: React.MouseEvent) => onSelect(index, side, event.shiftKey)
    : undefined;

  return (
    <div
      className="diff-cell"
      role="group"
      aria-label={lineLabel(row, numbers)}
      data-kind={row.kind}
      data-selected={selected || undefined}
    >
      <div className="diff-gutter">
        {numbers !== "new" && (
          <span className="diff-ln" data-clickable={canComment || undefined} onClick={select}>
            {row.oldLine}
          </span>
        )}
        {numbers !== "old" && (
          <span className="diff-ln" data-clickable={canComment || undefined} onClick={select}>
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
              title="Comment on this line"
              onClick={() => onComment(index, side)}
            >
              <Plus size={13} strokeWidth={2.5} />
            </button>
          )}
        </span>
      </div>
      <span className="diff-code">
        {renderCode(row.text, tokens, classes, row.changed)}
        {row.noEol && <span className="no-eol font-sans text-[11px]">no newline at end of file</span>}
      </span>
    </div>
  );
}

interface LineRowProps {
  cell: Cell;
  tokens: LineTokens | undefined;
  classes: string[];
  selected: boolean;
  active: boolean;
  onSelect: SelectHandler;
  onComment: CommentHandler;
}

/** One line of the unified view. */
export const LineRow = memo(function LineRow({ active, ...cell }: LineRowProps) {
  return (
    <div className="diff-row" data-active={active || undefined}>
      <CodeCell numbers="both" interactive {...cell} />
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
  leftSelected: boolean;
  rightSelected: boolean;
  active: boolean;
  onSelect: SelectHandler;
  onComment: CommentHandler;
}

/** One line of the split view: the old file on the left, the new file on the right. */
export const PairRow = memo(function PairRow({
  left,
  right,
  leftTokens,
  rightTokens,
  leftClasses,
  rightClasses,
  leftSelected,
  rightSelected,
  active,
  onSelect,
  onComment,
}: PairRowProps) {
  // An unchanged line appears on both sides but is one line of the new file,
  // so only its right half takes comments.
  const isContext = left !== null && left === right;
  return (
    <div className="diff-row" data-active={active || undefined}>
      {left ? (
        <CodeCell
          cell={left}
          numbers="old"
          interactive={!isContext}
          tokens={leftTokens}
          classes={leftClasses}
          selected={leftSelected}
          onSelect={onSelect}
          onComment={onComment}
        />
      ) : (
        <div className="diff-cell" data-kind="empty" />
      )}
      {right ? (
        <CodeCell
          cell={right}
          numbers="new"
          interactive
          tokens={rightTokens}
          classes={rightClasses}
          selected={rightSelected}
          onSelect={onSelect}
          onComment={onComment}
        />
      ) : (
        <div className="diff-cell" data-kind="empty" />
      )}
    </div>
  );
});
