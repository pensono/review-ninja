"use client";

import { Layers } from "lucide-react";
import Link from "next/link";

import { PullStateIcon } from "@/components/ui";
import type { PullStack, PullStackEntry } from "@/lib/github/types";
import { cn, pullHref } from "@/lib/util";

/** Open pull requests below the current PR in the stack, which GitHub merges together with it. */
export function openDownstackEntries(stack: PullStack): PullStackEntry[] {
  return stack.entries.filter((entry) => entry.position < stack.position && entry.state === "OPEN");
}

interface StackRowsProps {
  stack: PullStack;
  currentNumber: number;
  owner: string;
  repo: string;
  onNavigate?: () => void;
}

function StackRows({ stack, currentNumber, owner, repo, onNavigate }: StackRowsProps) {
  return (
    <div className="flex flex-col gap-px">
      {stack.entries.map((entry) => {
        const isCurrent = entry.number === currentNumber;
        const rowInner = (
          <>
            <span className="flex w-3.5 shrink-0 items-center justify-center">
              <PullStateIcon state={entry.state} isDraft={entry.isDraft} size={12} />
            </span>
            <span
              className={cn(
                "min-w-0 flex-1 truncate",
                isCurrent ? "font-medium text-fg" : entry.state === "OPEN" ? "text-fg" : "text-fg-2",
              )}
            >
              {entry.title}
            </span>
            <span
              className={cn(
                "shrink-0 text-[11.5px] tabular-nums",
                isCurrent ? "text-fg-2" : "text-fg-3",
              )}
            >
              #{entry.number}
            </span>
          </>
        );

        if (isCurrent) {
          return (
            <div
              key={entry.number}
              aria-current="page"
              className="flex h-7 items-center gap-2 rounded-md bg-hover px-2"
            >
              {rowInner}
            </div>
          );
        }

        return (
          <Link
            key={entry.number}
            href={pullHref({ owner, repo, number: entry.number })}
            onClick={onNavigate}
            title={`#${entry.number}: ${entry.title}`}
            className="flex h-7 items-center gap-2 rounded-md px-2 transition-colors hover:bg-hover/70"
          >
            {rowInner}
          </Link>
        );
      })}
    </div>
  );
}

/** Overview sidebar card listing the pull requests in a stack in order, with direct links to siblings. */
export function StackList({
  stack,
  currentNumber,
  owner,
  repo,
  onNavigate,
}: StackRowsProps) {
  return (
    <div className="overflow-hidden rounded-lg border border-line bg-bg p-1">
      <StackRows
        stack={stack}
        currentNumber={currentNumber}
        owner={owner}
        repo={repo}
        onNavigate={onNavigate}
      />
    </div>
  );
}

/** Popover content for the toolbar stack switcher. */
export function StackPopover({
  stack,
  currentNumber,
  owner,
  repo,
  onClose,
}: {
  stack: PullStack;
  currentNumber: number;
  owner: string;
  repo: string;
  onClose: () => void;
}) {
  return (
    <div className="flex w-[320px] flex-col">
      <div className="flex items-baseline justify-between gap-2 pb-1.5">
        <span className="font-semibold">Stack</span>
        <span className="text-[12px] text-fg-2 tabular-nums">
          {stack.position} of {stack.size}
        </span>
      </div>
      <div className="-mx-1.5">
        <StackRows
          stack={stack}
          currentNumber={currentNumber}
          owner={owner}
          repo={repo}
          onNavigate={onClose}
        />
      </div>
    </div>
  );
}

/** Informational callout inside `MergePopover` shown only when merging this PR will also merge open PRs below it. */
export function StackMergeCallout({ stack }: { stack: PullStack }) {
  const downstack = openDownstackEntries(stack);
  if (downstack.length === 0) return null;
  return (
    <div className="flex items-start gap-2 rounded-lg bg-panel px-2.5 py-2 text-[12px] leading-snug">
      <Layers size={14} className="mt-0.5 shrink-0 text-fg-2" />
      <div className="min-w-0 flex-1">
        <div className="font-medium text-fg">
          Merges {downstack.length + 1} PRs into <code className="font-mono">{stack.baseRefName}</code>
        </div>
        <div className="text-[11.5px] text-fg-2">
          Also merges {downstack.map((e) => `#${e.number}`).join(", ")} below this one.
        </div>
      </div>
    </div>
  );
}
