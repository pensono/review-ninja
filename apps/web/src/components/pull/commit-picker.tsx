"use client";

import { ChevronDown, FilePen, GitCommitHorizontal } from "lucide-react";
import { Fragment, useRef, useState } from "react";

import { Ago, Avatar } from "@/components/ui";
import { rangeLabel, type CommitRange } from "@/lib/commits";
import type { PullCommit, PullDetail } from "@/lib/github/types";
import { isLocalChange } from "@/lib/sessions";
import { cn } from "@/lib/util";

import { useDismiss } from "./pull-header";

export interface ChangePreset<Id extends string> {
  id: Id;
  label: string;
  title: string;
  /** Why it can't be chosen, if it can't. */
  unavailable?: string;
}

export type PullPreset = "all" | "unreviewed" | "since-review";

/** `sinceReview` is what `rangeSince` found for the viewer's last review. */
export function pullPresets(
  pull: PullDetail,
  sinceReview: CommitRange | "current" | null,
): ChangePreset<PullPreset>[] {
  let unavailable: string | undefined;
  if (!pull.viewerReviewedOid) unavailable = "You haven't reviewed this pull request yet";
  else if (sinceReview === "current") unavailable = "Nothing has been pushed since your last review";
  else if (!sinceReview) unavailable = "The commit you last reviewed is no longer among this pull request's commits";
  return [
    { id: "all", label: "All Commits", title: "Every change in the pull request" },
    { id: "unreviewed", label: "Unreviewed", title: "Files you haven't marked as viewed" },
    { id: "since-review", label: "Since my Last Review", title: "Commits pushed since your last review", unavailable },
  ];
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
  /** Where a pull request's commits end and the changes pending on this computer begin, when there are any. */
  pendingFrom?: number;
  /** Said at the end of the list. */
  note?: string | null;
}

/** Chooses which changes are shown: a preset, one commit's, or a run of commits'. */
export function CommitPicker<Preset extends string>({
  presets,
  preset,
  onPreset,
  commits,
  total,
  range,
  onChange,
  pendingFrom,
  note,
}: CommitPickerProps<Preset>) {
  const [open, setOpen] = useState(false);
  const [anchor, setAnchor] = useState<number | null>(range?.from ?? null);
  const root = useRef<HTMLDivElement>(null);
  useDismiss(open, root, () => setOpen(false));

  const pick = (index: number, extend: boolean) => {
    if (extend && anchor !== null) {
      onChange({ from: Math.min(anchor, index), to: Math.max(anchor, index) });
    } else {
      setAnchor(index);
      onChange({ from: index, to: index });
    }
  };

  const local = commits.filter((commit) => isLocalChange(commit.oid)).length;
  const firstLocal = commits.length - local;
  const divideAt = pendingFrom ?? firstLocal;
  const shown = presets.find((option) => option.id === preset);
  let summary = "";
  if (range) {
    const picked = commits.slice(range.from, range.to + 1).filter((commit) => !isLocalChange(commit.oid)).length;
    if (picked > 0) summary = `${picked} of ${total - local}`;
  }

  return (
    <div ref={root} className="relative">
      <button
        type="button"
        aria-expanded={open}
        aria-haspopup="listbox"
        onClick={() => setOpen((value) => !value)}
        className={cn(
          "flex h-7 w-full items-center gap-1.5 rounded-md border border-line bg-bg px-2 text-left hover:border-fg-3",
          preset !== presets[0]?.id && "border-accent/50 bg-accent-soft",
        )}
      >
        <GitCommitHorizontal size={13} className="shrink-0 text-fg-3" />
        <span className="min-w-0 flex-1 truncate">
          {shown?.label ?? (range ? rangeLabel(commits, range) : presets[0]?.label)}
        </span>
        {summary && <span className="shrink-0 text-[11px] text-fg-3 tabular-nums">{summary}</span>}
        <ChevronDown size={12} className="shrink-0 text-fg-3" />
      </button>
      {open && (
        <div className="absolute top-full left-0 z-30 mt-1 flex max-h-[60vh] w-[440px] flex-col overflow-hidden rounded-xl bg-raised text-[13px] shadow-popover">
          <div role="listbox" aria-label="Changes to show" aria-multiselectable className="min-h-0 overflow-y-auto p-1">
            {presets.map((option) => (
              <button
                key={option.id}
                type="button"
                role="option"
                aria-selected={preset === option.id}
                aria-disabled={option.unavailable !== undefined}
                title={option.unavailable}
                onClick={() => {
                  if (option.unavailable !== undefined) return;
                  onPreset(option.id);
                  setAnchor(null);
                  setOpen(false);
                }}
                className={cn(
                  "flex h-8 w-full items-center gap-2 rounded-md px-2 text-left",
                  preset === option.id ? "bg-accent-soft" : "hover:not-aria-disabled:bg-hover",
                  "aria-disabled:cursor-default",
                )}
              >
                <span className={cn("shrink-0 font-medium", option.unavailable !== undefined && "text-fg-3")}>
                  {option.label}
                </span>
                <span className="min-w-0 truncate text-fg-3">{option.unavailable ?? option.title}</span>
              </button>
            ))}
            {commits.length > 0 && <div role="separator" className="mx-2 my-1 h-px bg-line-soft" />}
            {firstLocal < total - local && firstLocal > 0 && (
              <div className="px-2 py-1 text-[11px] text-fg-3">Only the latest {firstLocal} commits can be chosen.</div>
            )}
            {commits.map((commit, index) => {
              const selected = range !== null && index >= range.from && index <= range.to;
              const isLocal = isLocalChange(commit.oid);
              return (
                <Fragment key={commit.oid}>
                  {index === divideAt && divideAt > 0 && (
                    <div role="separator" className="mx-2 my-1 h-px bg-line-soft" />
                  )}
                  {index === pendingFrom && (
                    <div className="px-2 pt-0.5 pb-1 text-[11px] font-medium text-fg-3">Not on GitHub yet</div>
                  )}
                  <button
                    type="button"
                    role="option"
                    aria-selected={selected}
                    onClick={(event) => pick(index, event.shiftKey)}
                    className={cn(
                      "flex h-8 w-full items-center gap-2 px-2 text-left",
                      selected ? "bg-accent-soft" : "rounded-md hover:bg-hover",
                      selected && index === range?.from && "rounded-t-md",
                      selected && index === range?.to && "rounded-b-md",
                    )}
                  >
                    {isLocal ? (
                      <FilePen size={13} className="shrink-0 text-fg-3" />
                    ) : (
                      <code className="shrink-0 font-mono text-[11px] text-fg-3">{commit.shortOid}</code>
                    )}
                    <span className="min-w-0 flex-1 truncate">{commit.headline}</span>
                    {!isLocal && (
                      <>
                        <Avatar src={commit.author?.avatarUrl} name={commit.author?.login ?? "ghost"} size={14} />
                        <span className="shrink-0 text-[11px] text-fg-3">
                          <Ago at={commit.at} phrase />
                        </span>
                      </>
                    )}
                  </button>
                </Fragment>
              );
            })}
            {note && <div className="px-2 py-1.5 text-[11px] text-fg-3">{note}</div>}
          </div>
          {commits.length > 0 && (
            <div className="border-t border-line-soft px-3 py-1.5 text-[11px] text-fg-3">
              Click a commit to see its changes. Shift-click another to include the commits between.
            </div>
          )}
        </div>
      )}
    </div>
  );
}
