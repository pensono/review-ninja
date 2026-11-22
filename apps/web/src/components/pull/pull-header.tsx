"use client";

import { ArrowRight, Columns2, FoldVertical, PanelLeft, Rows2, WrapText } from "lucide-react";

import {
  Avatar,
  Button,
  CheckIcon,
  IconButton,
  PullStateIcon,
  ReviewStateIcon,
  reviewDecisionLabel,
} from "@/components/ui";
import type { PullDetail } from "@/lib/github/types";
import { setPrefs, type Prefs } from "@/lib/prefs";
import { pendingCommentCount } from "@/lib/pull-hooks";
import { cn } from "@/lib/util";

export type PullTab = "overview" | "changes";

interface PullHeaderProps {
  pull: PullDetail;
  prefs: Prefs;
  refreshing: boolean;
  tab: PullTab;
  onShowTab: (tab: PullTab) => void;
  onReview: () => void;
}

export function PullHeader({ pull, prefs, refreshing, tab, onShowTab, onReview }: PullHeaderProps) {
  const pending = pendingCommentCount(pull);
  const passing = pull.checks.filter((check) => check.state === "SUCCESS").length;
  const decision = reviewDecisionLabel(pull.reviewDecision);

  return (
    <header className="flex h-[52px] shrink-0 items-center gap-3 border-b border-line bg-panel pr-3 pl-2">
      {!prefs.sidebarOpen && (
        <IconButton label="Show pull requests ([)" onClick={() => setPrefs({ sidebarOpen: true })}>
          <PanelLeft size={15} />
        </IconButton>
      )}

      <div className={cn("min-w-0 flex-1", prefs.sidebarOpen && "pl-1.5")}>
        <div className="flex items-center gap-1.5">
          <PullStateIcon state={pull.state} isDraft={pull.isDraft} />
          <h1 className="selectable truncate text-sm font-semibold">{pull.title}</h1>
          <span className="shrink-0 text-sm text-fg-3">#{pull.number}</span>
          {refreshing && <span className="size-1.5 shrink-0 rounded-full bg-accent" title="Refreshing" />}
        </div>
        <div className="mt-px flex items-center gap-1.5 text-[11px] text-fg-2">
          <span className="shrink-0">
            {pull.owner}/{pull.repo}
          </span>
          <span className="text-fg-3">·</span>
          {pull.author && <Avatar src={pull.author.avatarUrl} name={pull.author.login} size={12} />}
          <span className="shrink-0">{pull.author?.login ?? "ghost"}</span>
          <span className="text-fg-3">·</span>
          <span className="truncate font-mono">{pull.headLabel}</span>
          <ArrowRight size={10} className="shrink-0 text-fg-3" />
          <span className="shrink-0 font-mono">{pull.baseRefName}</span>
        </div>
      </div>

      <div className="flex shrink-0 items-center gap-1">
        <div className="flex rounded-md bg-active p-0.5" role="group" aria-label="Show">
          {(
            [
              { id: "overview", label: "Overview", count: null },
              { id: "changes", label: "Changes", count: pull.changedFiles },
            ] as const
          ).map(({ id, label, count }) => (
            <button
              key={id}
              type="button"
              aria-pressed={tab === id}
              title={`${label} (G)`}
              disabled={id === "changes" && pull.files.length === 0}
              onClick={() => onShowTab(id)}
              className={cn(
                "flex h-6 items-center gap-1.5 rounded px-2.5 text-xs font-medium disabled:opacity-50",
                tab === id ? "bg-raised text-fg shadow-[0_1px_2px_rgb(0_0_0/0.12)]" : "text-fg-2 enabled:hover:text-fg",
              )}
            >
              {label}
              {count !== null && <span className="text-fg-3 tabular-nums">{count}</span>}
            </button>
          ))}
        </div>

        <div className="mx-1.5 h-4 w-px bg-line" />

        {pull.checks.length > 0 && (
          <Button variant="ghost" size="sm" onClick={() => onShowTab("overview")} title="Checks">
            <CheckIcon state={pull.checkState} />
            <span className="tabular-nums">
              {passing}/{pull.checks.length}
            </span>
          </Button>
        )}
        {decision && (
          <Button variant="ghost" size="sm" onClick={() => onShowTab("overview")} title="Review status">
            <ReviewStateIcon state={pull.reviewDecision} />
            {decision}
          </Button>
        )}

        <div className="mx-1.5 h-4 w-px bg-line" />

        <div className="flex rounded-md bg-active p-0.5" role="group" aria-label="Diff layout">
          {(
            [
              { mode: "unified", label: "Unified", icon: Rows2 },
              { mode: "split", label: "Split", icon: Columns2 },
            ] as const
          ).map(({ mode, label, icon: Icon }) => (
            <button
              key={mode}
              type="button"
              aria-pressed={prefs.viewMode === mode}
              title={`${label} view (S)`}
              onClick={() => setPrefs({ viewMode: mode })}
              className={cn(
                "flex h-6 items-center gap-1 rounded px-2 text-xs font-medium",
                prefs.viewMode === mode
                  ? "bg-raised text-fg shadow-[0_1px_2px_rgb(0_0_0/0.12)]"
                  : "text-fg-2 hover:text-fg",
              )}
            >
              <Icon size={13} />
              {label}
            </button>
          ))}
        </div>

        <IconButton
          label={prefs.collapseUnchanged ? "Show whole files (E)" : "Show changes only (E)"}
          active={prefs.collapseUnchanged}
          onClick={() => setPrefs({ collapseUnchanged: !prefs.collapseUnchanged })}
        >
          <FoldVertical size={15} />
        </IconButton>
        <IconButton
          label={
            prefs.viewMode === "split"
              ? "Lines always wrap in split view"
              : prefs.wrapLines
                ? "Stop wrapping lines (W)"
                : "Wrap long lines (W)"
          }
          active={prefs.wrapLines || prefs.viewMode === "split"}
          disabled={prefs.viewMode === "split"}
          onClick={() => setPrefs({ wrapLines: !prefs.wrapLines })}
        >
          <WrapText size={15} />
        </IconButton>

        <div className="mx-1.5 h-4 w-px bg-line" />

        <Button variant="primary" onClick={onReview} title="Finish your review (R)">
          Review
          {pending > 0 && (
            <span className="rounded-full bg-white/25 px-1.5 text-[11px] leading-4 tabular-nums">{pending}</span>
          )}
        </Button>
      </div>
    </header>
  );
}
