"use client";

import { ChevronDown, GitCommitHorizontal } from "lucide-react";
import { useRef, useState } from "react";

import { Avatar } from "@/components/ui";
import { rangeLabel, type CommitRange } from "@/lib/commits";
import type { PullCommit } from "@/lib/github/types";
import { cn, timeAgoPhrase } from "@/lib/util";

import { useDismiss } from "./pull-header";

interface CommitPickerProps {
  commits: PullCommit[];
  /** The pull request's commit count, which `commits` falls short of when it holds only the latest. */
  total: number;
  range: CommitRange | null;
  onChange: (range: CommitRange | null) => void;
}

/** Chooses whether the changes are the whole pull request's, one commit's, or a run of commits'. */
export function CommitPicker({ commits, total, range, onChange }: CommitPickerProps) {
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

  return (
    <div ref={root} className="relative">
      <button
        type="button"
        aria-expanded={open}
        aria-haspopup="listbox"
        onClick={() => setOpen((value) => !value)}
        className={cn(
          "flex h-7 w-full items-center gap-1.5 rounded-md border border-line bg-bg px-2 text-left hover:border-fg-3",
          range && "border-accent/50 bg-accent-soft",
        )}
      >
        <GitCommitHorizontal size={13} className="shrink-0 text-fg-3" />
        <span className="min-w-0 flex-1 truncate">{range ? rangeLabel(commits, range) : "All changes"}</span>
        <span className="shrink-0 text-[11px] text-fg-3 tabular-nums">
          {range ? `${range.to - range.from + 1} of ${total}` : `${total} ${total === 1 ? "commit" : "commits"}`}
        </span>
        <ChevronDown size={12} className="shrink-0 text-fg-3" />
      </button>
      {open && (
        <div className="absolute top-full left-0 z-30 mt-1 flex max-h-[60vh] w-[440px] flex-col overflow-hidden rounded-xl bg-raised text-[13px] shadow-popover">
          <div role="listbox" aria-label="Commits" aria-multiselectable className="min-h-0 overflow-y-auto p-1">
            <button
              type="button"
              role="option"
              aria-selected={range === null}
              onClick={() => {
                onChange(null);
                setAnchor(null);
                setOpen(false);
              }}
              className={cn(
                "flex h-8 w-full items-center gap-2 rounded-md px-2 text-left",
                range === null ? "bg-accent-soft" : "hover:bg-hover",
              )}
            >
              <span className="font-medium">All changes</span>
              <span className="text-fg-3">
                {total} {total === 1 ? "commit" : "commits"}
              </span>
            </button>
            {commits.length < total && (
              <div className="px-2 py-1 text-[11px] text-fg-3">
                Only the latest {commits.length} commits can be chosen.
              </div>
            )}
            {commits.map((commit, index) => {
              const selected = range !== null && index >= range.from && index <= range.to;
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
                    selected && index === range?.from && "rounded-t-md",
                    selected && index === range?.to && "rounded-b-md",
                  )}
                >
                  <code className="shrink-0 font-mono text-[11px] text-fg-3">{commit.shortOid}</code>
                  <span className="min-w-0 flex-1 truncate">{commit.headline}</span>
                  <Avatar src={commit.author?.avatarUrl} name={commit.author?.login ?? "ghost"} size={14} />
                  <span className="shrink-0 text-[11px] text-fg-3">{timeAgoPhrase(commit.at)}</span>
                </button>
              );
            })}
          </div>
          <div className="border-t border-line-soft px-3 py-1.5 text-[11px] text-fg-3">
            Click a commit to see its changes. Shift-click another to include the commits between.
          </div>
        </div>
      )}
    </div>
  );
}
