"use client";

import { ChevronDown, CircleDot } from "lucide-react";
import { Fragment, useRef, useState } from "react";

import { Ago, Avatar } from "@/components/ui";
import { rangeLabel, type CommitRange } from "@/lib/commits";
import type { PullCommit, PullDetail } from "@/lib/github/types";
import {
  STAGED,
  UNSTAGED,
  isLocalChange,
  turnRangeLabel,
  type CursorTurn,
  type TurnRange,
} from "@/lib/sessions";
import { cn } from "@/lib/util";

import { useDismiss } from "./pull-header";

export interface ChangePreset<Id extends string> {
  id: Id;
  label: string;
  title: string;
  /** Why it can't be chosen, if it can't. */
  unavailable?: string;
}

export const lastAgentTurnPreset: ChangePreset<"last-agent-turn"> = {
  id: "last-agent-turn",
  label: "Last agent turn",
  title: "Latest agent turn that changed files",
};

export type PullPreset = "all" | "pr-commits" | "unreviewed" | "since-review" | "last-agent-turn";

/** `sinceReview` is what `rangeSince` found for the viewer's last review. */
export function pullPresets(
  pull: PullDetail,
  sinceReview: CommitRange | "current" | null,
  hasLocalCheckout = false,
  hasTurns = false,
): ChangePreset<PullPreset>[] {
  let unavailable: string | undefined;
  if (!pull.viewerReviewedOid) unavailable = "You haven't reviewed this pull request yet";
  else if (sinceReview === "current") unavailable = "Nothing has been pushed since your last review";
  else if (!sinceReview) unavailable = "The commit you last reviewed is no longer among this pull request's commits";
  return [
    {
      id: "all",
      label: "All Changes",
      title: hasLocalCheckout ? "Every change, including local work" : "Every change in the pull request",
    },
    { id: "pr-commits", label: "Pushed Commits", title: "Only commits pushed to GitHub" },
    { id: "unreviewed", label: "Unreviewed", title: "Files you haven't marked as viewed" },
    { id: "since-review", label: "Since my last review", title: "Commits pushed since your last review", unavailable },
    ...(hasTurns ? [lastAgentTurnPreset] : []),
  ];
}

export interface UncommittedCounts {
  total: number;
  staged: number;
  unstaged: number;
}

interface CommitPickerProps<Preset extends string> {
  presets: readonly ChangePreset<Preset>[];
  /** The preset on show; null for a run of commits chosen here. */
  preset: Preset | null;
  onPreset: (preset: Preset) => void;
  /** Oldest first. A session's end with stand-ins for its staged and unstaged changes. */
  commits: PullCommit[];
  /** The length `commits` would have with every commit, more when it holds only the latest. */
  total: number;
  range: CommitRange | null;
  onChange: (range: CommitRange) => void;
  /** Index into `commits` where commits made locally but not yet pushed start, when there are any. */
  unpushedFrom?: number | null;
  /** Section heading for already-pushed commits when unpushed or uncommitted items also appear. */
  pushedLabel?: string;
  /** Head commit SHA when the viewer last submitted a review, if any. */
  reviewedOid?: string | null;
  /** ISO timestamp when the viewer last submitted that review. */
  reviewedAt?: string | null;
  /** Called when clicking the last-reviewed marker while newer commits follow it. */
  onSelectSinceReview?: () => void;
  /** File counts for uncommitted / staged / unstaged when a local checkout is attached. */
  uncommittedCounts?: UncommittedCounts | null;
  /** Whether all uncommitted changes (both staged and unstaged) are currently selected. */
  uncommittedSelected?: boolean;
  /** Called when clicking the parent Uncommitted row (without Shift). */
  onSelectUncommitted?: () => void;
  /** Cursor turns with file changes, oldest first, when a Cursor session is attached. */
  turns?: readonly CursorTurn[];
  /** Index into `turns` where turns for not-yet-pushed work begin (defaults to 0). */
  unpushedTurnsFrom?: number;
  /** Selected range of turns (indices into `turns`), if turns are shown instead of commits/presets. */
  turnRange?: TurnRange | null;
  /** Called when selecting one turn or Shift-clicking a range of turns. */
  onTurnRange?: (range: TurnRange) => void;
  /** Said at the end of the list. */
  note?: string | null;
}

function fileCountText(count: number, emptyLabel: string): string {
  if (count === 0) return emptyLabel;
  return `${count} ${count === 1 ? "file" : "files"}`;
}

/** Chooses which changes are shown: presets, pushed commits, unpushed local commits, uncommitted, or Cursor turns. */
export function CommitPicker<Preset extends string>({
  presets,
  preset,
  onPreset,
  commits,
  total,
  range,
  onChange,
  unpushedFrom,
  pushedLabel = "In pull request",
  reviewedOid,
  reviewedAt,
  onSelectSinceReview,
  uncommittedCounts,
  uncommittedSelected,
  onSelectUncommitted,
  turns = [],
  unpushedTurnsFrom = 0,
  turnRange = null,
  onTurnRange,
  note,
}: CommitPickerProps<Preset>) {
  const [open, setOpen] = useState(false);
  const [anchor, setAnchor] = useState<number | null>(range?.from ?? null);
  const [turnAnchor, setTurnAnchor] = useState<number | null>(turnRange?.from ?? null);
  const [showAllTurns, setShowAllTurns] = useState(false);
  const root = useRef<HTMLDivElement>(null);
  useDismiss(open, root, () => setOpen(false));

  const pick = (index: number, extend: boolean) => {
    setTurnAnchor(null);
    if (extend && anchor !== null) {
      onChange({ from: Math.min(anchor, index), to: Math.max(anchor, index) });
    } else {
      setAnchor(index);
      onChange({ from: index, to: index });
    }
  };

  const pickTurn = (index: number, extend: boolean) => {
    if (!onTurnRange) return;
    setAnchor(null);
    if (extend && turnAnchor !== null) {
      onTurnRange({ from: Math.min(turnAnchor, index), to: Math.max(turnAnchor, index) });
    } else {
      setTurnAnchor(index);
      onTurnRange({ from: index, to: index });
    }
  };

  const local = commits.filter((commit) => isLocalChange(commit.oid)).length;
  const firstLocal = commits.length - local;
  const stagedIndex = commits.findIndex((commit) => commit.oid === STAGED);
  const unstagedIndex = commits.findIndex((commit) => commit.oid === UNSTAGED);
  const hasUncommitted = stagedIndex !== -1 && unstagedIndex !== -1;

  const hasUnpushed = unpushedFrom !== null && unpushedFrom !== undefined && unpushedFrom < firstLocal;
  const unpushedStart = hasUnpushed ? unpushedFrom : firstLocal;
  const unpushedCount = hasUnpushed ? firstLocal - unpushedStart : 0;
  const pushedEnd = unpushedStart;
  const reviewedIndex = reviewedOid ? commits.slice(0, pushedEnd).findIndex((commit) => commit.oid === reviewedOid) : -1;

  const allUncommittedSelected =
    Boolean(uncommittedSelected) ||
    (hasUncommitted && range !== null && range.from === stagedIndex && range.to === unstagedIndex);

  const hasTurns = turns.length > 0 && onTurnRange !== undefined;
  const clampedUnpushedTurnsFrom = Math.min(Math.max(unpushedTurnsFrom, 0), turns.length);
  const earlierTurnsCount = clampedUnpushedTurnsFrom;
  const unpushedTurnsCount = turns.length - clampedUnpushedTurnsFrom;
  const shown = presets.find((option) => option.id === preset);
  const isDefaultAll = preset === presets[0]?.id && !allUncommittedSelected && !turnRange;

  let buttonText = shown?.label ?? presets[0]?.label ?? "All Changes";
  if (!shown && turnRange && turns.length > 0) {
    buttonText = turnRangeLabel(turns, turnRange);
  } else if (allUncommittedSelected) {
    buttonText = "Uncommitted";
  } else if (!shown && range) {
    if (range.from === range.to && range.from === stagedIndex) buttonText = "Staged";
    else if (range.from === range.to && range.from === unstagedIndex) buttonText = "Unstaged";
    else if (hasUnpushed && unpushedCount > 1 && range.from === unpushedStart && range.to === firstLocal - 1) {
      buttonText = `Not yet pushed (${unpushedCount})`;
    } else {
      buttonText = rangeLabel(commits, range);
    }
  }

  let summary = "";
  if (turnRange && turns.length > 0) {
    const picked = turnRange.to - turnRange.from + 1;
    if (picked > 0) summary = `${picked} of ${turns.length}`;
  } else if (range) {
    const picked = commits.slice(range.from, range.to + 1).filter((commit) => !isLocalChange(commit.oid)).length;
    if (picked > 0) summary = `${picked} of ${total - local}`;
  }

  const renderCommitRow = (commit: PullCommit, index: number) => {
    const selected = range !== null && index >= range.from && index <= range.to;
    const splitAbove = reviewedIndex !== -1 && index === reviewedIndex + 1;
    const splitBelow = index === reviewedIndex;
    return (
      <button
        key={commit.oid}
        type="button"
        role="option"
        aria-selected={selected}
        onClick={(event) => pick(index, event.shiftKey)}
        className={cn(
          "flex h-8 w-full items-center gap-2 px-2 text-left",
          selected ? "bg-accent-soft" : "rounded-md hover:bg-hover",
          selected && (index === range?.from || splitAbove) && "rounded-t-md",
          selected && (index === range?.to || splitBelow) && "rounded-b-md",
        )}
      >
        <code className="shrink-0 font-mono text-[11px] text-fg-3">{commit.shortOid}</code>
        <Avatar src={commit.author?.avatarUrl} name={commit.author?.login ?? "ghost"} size={14} />
        <span className="min-w-0 flex-1 truncate">{commit.headline}</span>
        <span className="shrink-0 text-[11px] whitespace-nowrap text-fg-3 tabular-nums">
          <Ago at={commit.at} phrase />
        </span>
      </button>
    );
  };

  const renderLastReviewedMarker = (hasNewer: boolean) => {
    const label = (
      <>
        <span className="h-px flex-1 bg-accent/30" />
        <span className="shrink-0 text-[11px] font-medium whitespace-nowrap text-accent">
          Last reviewed
          {reviewedAt && (
            <>
              {" "}
              <Ago at={reviewedAt} phrase />
            </>
          )}
        </span>
        <span className="h-px flex-1 bg-accent/30" />
      </>
    );

    if (hasNewer && onSelectSinceReview) {
      return (
        <button
          type="button"
          title="Show commits since your last review"
          onClick={() => {
            onSelectSinceReview();
            setAnchor(null);
            setOpen(false);
          }}
          className="flex w-full items-center gap-1.5 rounded-md px-2 py-1 hover:bg-hover"
        >
          {label}
        </button>
      );
    }

    return <div className="flex items-center gap-1.5 px-2 py-1">{label}</div>;
  };

  const renderTurnRow = (turn: CursorTurn, index: number) => {
    const selected = turnRange !== null && index >= turnRange.from && index <= turnRange.to;
    const splitAbove = earlierTurnsCount > 0 && index === clampedUnpushedTurnsFrom;
    const splitBelow = earlierTurnsCount > 0 && index === earlierTurnsCount - 1;
    return (
      <button
        key={turn.id}
        type="button"
        role="option"
        aria-selected={selected}
        onClick={(event) => pickTurn(index, event.shiftKey)}
        className={cn(
          "flex h-8 w-full items-center gap-2 px-2 text-left",
          selected ? "bg-accent-soft" : "rounded-md hover:bg-hover",
          selected && (index === turnRange?.from || splitAbove) && "rounded-t-md",
          selected && (index === turnRange?.to || splitBelow) && "rounded-b-md",
        )}
      >
        <code className="shrink-0 font-mono text-[11px] text-fg-3 tabular-nums">#{turn.number}</code>
        <span className="min-w-0 flex-1 truncate">{turn.headline}</span>
        <span className="shrink-0 text-[11px] text-fg-3 tabular-nums">
          {fileCountText(turn.changedFiles, "0 files")}
        </span>
        {turn.at && (
          <span className="shrink-0 text-[11px] whitespace-nowrap text-fg-3 tabular-nums">
            <Ago at={turn.at} phrase />
          </span>
        )}
      </button>
    );
  };

  const stagedSelected =
    !allUncommittedSelected && range !== null && stagedIndex >= range.from && stagedIndex <= range.to;
  const unstagedSelected =
    !allUncommittedSelected && range !== null && unstagedIndex >= range.from && unstagedIndex <= range.to;
  const showUncommittedBreakdown =
    (uncommittedCounts?.total ?? 1) > 0 || stagedSelected || unstagedSelected;

  return (
    <div ref={root} className="relative">
      <button
        type="button"
        aria-expanded={open}
        aria-haspopup="listbox"
        onClick={() =>
          setOpen((value) => {
            const next = !value;
            if (next) {
              setShowAllTurns(Boolean(turnRange && turnRange.from < clampedUnpushedTurnsFrom));
            }
            return next;
          })
        }
        className={cn(
          "flex h-7 w-full items-center gap-1.5 rounded-md border border-line bg-bg px-2 text-left hover:border-fg-3",
          !isDefaultAll && "border-accent/50 bg-accent-soft",
        )}
      >
        <CircleDot size={13} className="shrink-0 text-fg-3" />
        <span className="min-w-0 flex-1 truncate">{buttonText}</span>
        {summary && <span className="shrink-0 text-[11px] text-fg-3 tabular-nums">{summary}</span>}
        <ChevronDown size={12} className="shrink-0 text-fg-3" />
      </button>
      {open && (
        <div className="absolute top-full left-0 z-30 mt-1 flex max-h-[65vh] w-[456px] flex-col overflow-hidden rounded-xl bg-raised text-[13px] shadow-popover">
          <div role="listbox" aria-label="Changes to show" aria-multiselectable className="min-h-0 overflow-y-auto p-1">
            {presets.map((option) => (
              <button
                key={option.id}
                type="button"
                role="option"
                aria-selected={preset === option.id && !allUncommittedSelected}
                aria-disabled={option.unavailable !== undefined}
                title={option.unavailable}
                onClick={() => {
                  if (option.unavailable !== undefined) return;
                  onPreset(option.id);
                  setAnchor(null);
                  setTurnAnchor(null);
                  setOpen(false);
                }}
                className={cn(
                  "flex h-8 w-full items-center gap-2 rounded-md px-2 text-left",
                  preset === option.id && !allUncommittedSelected
                    ? "bg-accent-soft"
                    : "hover:not-aria-disabled:bg-hover",
                  "aria-disabled:cursor-default",
                )}
              >
                <span className={cn("shrink-0 font-medium", option.unavailable !== undefined && "text-fg-3")}>
                  {option.label}
                </span>
                <span className="min-w-0 truncate text-fg-3">{option.unavailable ?? option.title}</span>
              </button>
            ))}

            {pushedEnd > 0 && (
              <>
                <div role="separator" className="mx-2 my-1 h-px bg-line-soft" />
                {(hasUnpushed || hasUncommitted || hasTurns) && (
                  <div className="flex items-center gap-1.5 px-2 pt-0.5 pb-1 text-[11px] font-semibold text-fg-3">
                    <span>{pushedLabel}</span>
                    <span className="rounded-full bg-active px-1.5 py-px text-[10.5px] font-medium tabular-nums">
                      {pushedEnd}
                    </span>
                  </div>
                )}
                {firstLocal < total - local && firstLocal > 0 && (
                  <div className="px-2 py-1 text-[11px] text-fg-3">
                    Only the latest {firstLocal} commits can be chosen.
                  </div>
                )}
                {commits.slice(0, pushedEnd).map((commit, index) => (
                  <Fragment key={commit.oid}>
                    {renderCommitRow(commit, index)}
                    {index === reviewedIndex && renderLastReviewedMarker(index + 1 < pushedEnd)}
                  </Fragment>
                ))}
              </>
            )}

            {hasUnpushed && (
              <>
                <div role="separator" className="mx-2 my-1 h-px bg-line-soft" />
                <div className="flex items-center justify-between gap-2 px-2 pt-0.5 pb-1">
                  <div className="flex items-center gap-1.5 text-[11px] font-semibold text-fg-3">
                    <span>Not yet pushed</span>
                    <span className="rounded-full bg-active px-1.5 py-px text-[10.5px] font-medium tabular-nums">
                      {unpushedCount}
                    </span>
                  </div>
                  {unpushedCount > 1 && (
                    <button
                      type="button"
                      onClick={() => {
                        setAnchor(unpushedStart);
                        onChange({ from: unpushedStart, to: firstLocal - 1 });
                        setOpen(false);
                      }}
                      className="text-[11px] font-medium text-accent hover:underline"
                    >
                      Select all
                    </button>
                  )}
                </div>
                {commits
                  .slice(unpushedStart, firstLocal)
                  .map((commit, offset) => renderCommitRow(commit, unpushedStart + offset))}
              </>
            )}

            {(hasUncommitted || (hasTurns && unpushedTurnsCount > 0)) && (
              <>
                <div role="separator" className="mx-2 my-1 h-px bg-line-soft" />
                <div className="flex items-center gap-1.5 px-2 pt-0.5 pb-1 text-[11px] font-semibold text-fg-3">
                  <span>Local session</span>
                </div>
                {hasUncommitted && (
                  <>
                    <button
                      type="button"
                      role="option"
                      aria-selected={allUncommittedSelected}
                      onClick={(event) => {
                        if (event.shiftKey && anchor !== null) {
                          onChange({ from: Math.min(anchor, unstagedIndex), to: Math.max(anchor, unstagedIndex) });
                        } else {
                          setAnchor(stagedIndex);
                          if (onSelectUncommitted) {
                            onSelectUncommitted();
                          } else {
                            onChange({ from: stagedIndex, to: unstagedIndex });
                          }
                          setOpen(false);
                        }
                      }}
                      className={cn(
                        "flex h-8 w-full items-center gap-2 rounded-md px-2 text-left",
                        allUncommittedSelected ? "bg-accent-soft" : "hover:bg-hover",
                      )}
                    >
                      <span className="font-medium">Uncommitted</span>
                      {uncommittedCounts && (
                        <span
                          className={cn(
                            "ml-auto shrink-0 text-[11px] tabular-nums",
                            uncommittedCounts.total === 0 ? "text-fg-3/70" : "text-fg-3",
                          )}
                        >
                          {fileCountText(uncommittedCounts.total, "Clean")}
                        </span>
                      )}
                    </button>

                    {showUncommittedBreakdown && (
                      <div className="relative ml-2 border-l border-line-soft pl-2">
                        <button
                          type="button"
                          role="option"
                          aria-selected={stagedSelected}
                          onClick={(event) => pick(stagedIndex, event.shiftKey)}
                          className={cn(
                            "flex h-8 w-full items-center gap-2 px-2 text-left",
                            stagedSelected ? "bg-accent-soft" : "rounded-md hover:bg-hover",
                            stagedSelected && (stagedIndex === range?.from || !unstagedSelected) && "rounded-t-md",
                            stagedSelected && (stagedIndex === range?.to || !unstagedSelected) && "rounded-b-md",
                          )}
                        >
                          <span className="min-w-0 flex-1 truncate">Staged</span>
                          {uncommittedCounts && (
                            <span
                              className={cn(
                                "shrink-0 text-[11px] tabular-nums",
                                uncommittedCounts.staged === 0 ? "text-fg-3/70" : "text-fg-3",
                              )}
                            >
                              {fileCountText(uncommittedCounts.staged, "None")}
                            </span>
                          )}
                        </button>

                        <button
                          type="button"
                          role="option"
                          aria-selected={unstagedSelected}
                          onClick={(event) => pick(unstagedIndex, event.shiftKey)}
                          className={cn(
                            "flex h-8 w-full items-center gap-2 px-2 text-left",
                            unstagedSelected ? "bg-accent-soft" : "rounded-md hover:bg-hover",
                            unstagedSelected && (unstagedIndex === range?.from || !stagedSelected) && "rounded-t-md",
                            unstagedSelected && (unstagedIndex === range?.to || !stagedSelected) && "rounded-b-md",
                          )}
                        >
                          <span className="min-w-0 flex-1 truncate">Unstaged</span>
                          {uncommittedCounts && (
                            <span
                              className={cn(
                                "shrink-0 text-[11px] tabular-nums",
                                uncommittedCounts.unstaged === 0 ? "text-fg-3/70" : "text-fg-3",
                              )}
                            >
                              {fileCountText(uncommittedCounts.unstaged, "None")}
                            </span>
                          )}
                        </button>
                      </div>
                    )}
                  </>
                )}

                {hasTurns && unpushedTurnsCount > 0 && (
                  <div className={cn(hasUncommitted && "pt-1.5")}>
                    <div className="flex items-center gap-1.5 px-2 pt-0.5 pb-1 text-[11px] font-medium text-fg-3">
                      <span>Grok Build turns</span>
                      <span className="rounded-full bg-active px-1.5 py-px text-[10.5px] font-medium tabular-nums">
                        {unpushedTurnsCount}
                      </span>
                    </div>
                    {turns
                      .slice(clampedUnpushedTurnsFrom)
                      .map((turn, offset) => renderTurnRow(turn, clampedUnpushedTurnsFrom + offset))}
                  </div>
                )}
              </>
            )}

            {hasTurns && earlierTurnsCount > 0 && (
              <>
                <div role="separator" className="mx-2 my-1 h-px bg-line-soft" />
                <button
                  type="button"
                  aria-expanded={showAllTurns}
                  onClick={() => setShowAllTurns((value) => !value)}
                  className="flex h-8 w-full items-center gap-2 rounded-md px-2 text-left hover:bg-hover"
                >
                  <span className="font-medium">{showAllTurns ? "Hide Grok Build Turns" : "Show Grok Build Turns"}</span>
                  <span className="ml-auto shrink-0 text-[11px] text-fg-3 tabular-nums">
                    {earlierTurnsCount} {earlierTurnsCount === 1 ? "turn" : "turns"}
                  </span>
                </button>
                {showAllTurns && turns.slice(0, earlierTurnsCount).map((turn, index) => renderTurnRow(turn, index))}
              </>
            )}

            {note && <div className="px-2 py-1.5 text-[11px] text-fg-3">{note}</div>}
          </div>
          {(commits.length > 0 || hasTurns) && (
            <div className="border-t border-line-soft px-3 py-1.5 text-[11px] text-fg-3">
              Click to view changes. Shift-click another row to select a range.
            </div>
          )}
        </div>
      )}
    </div>
  );
}
