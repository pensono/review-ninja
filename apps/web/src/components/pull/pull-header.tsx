"use client";

import {
  ArrowRight,
  Beaker,
  ClipboardList,
  Columns2,
  Ellipsis,
  FoldVertical,
  Layers,
  PanelLeft,
  Pin,
  Rows2,
  WrapText,
} from "lucide-react";
import { useEffect, useLayoutEffect, useRef, useState } from "react";

import { GitMergeIcon } from "@/components/git-icons";
import { BOT_LOGOS } from "@/components/logos";
import {
  Avatar,
  Button,
  ContextMenu,
  IconButton,
  type MenuItem,
  PullStateIcon,
  reviewDecisionLabel,
  SlowSwap,
  Spinner,
  useAnchoredMenu,
} from "@/components/ui";
import { headerAction, MERGE_METHOD_ACTION, showsMergeInPopover, type MergeButton } from "@/lib/github/merge";
import type { PullDetail } from "@/lib/github/types";
import { setPrefs, type Prefs } from "@/lib/prefs";
import { pendingCommentCount } from "@/lib/pull-hooks";
import { togglePin } from "@/lib/saved-pulls";
import { featuredReviewers, type FeaturedReviewers } from "@/lib/review";
import { useDelayed } from "@/lib/use-delayed";
import { cn } from "@/lib/util";

import { MERGE_ACTIVITY_LABEL, type MergeActivity } from "./merge-popover";
import { StackPopover } from "./stack";
import { BotDetail, BotFace, ChecksList, passingChecks, PREVIEWABLE_BOTS, REVIEWING_BOTS, ReviewsDetail } from "./status";

export type PullTab = "overview" | "changes" | "comments" | "preview";

interface PullHeaderProps {
  pull: PullDetail;
  /** Closing it or changing whether it is a draft is slow to reach GitHub. */
  stateSlow: boolean;
  prefs: Prefs;
  refreshing: boolean;
  pinned: boolean;
  tab: PullTab;
  hasPreview?: boolean;
  /** Preview-specific toolbar group shown in the header when `tab === "preview"`. */
  previewActions?: React.ReactNode;
  onShowTab: (tab: PullTab) => void;
  onOpenInPreview?: (url: string) => void;
  /** The status item whose popover is showing: `"checks"` or a bot's name. */
  statusOpen: string | null;
  onStatusOpenChange: (item: string | null) => void;
  reviewOpen: boolean;
  onReviewOpenChange: (open: boolean) => void;
  /** What the review button opens. */
  review: React.ReactNode;
  /** What the merge button, shown instead on the viewer's own open pull request, opens. */
  merge: React.ReactNode;
  /** What the merge button says and looks like: merge, auto-merge, auto-merging, or conflicts. */
  mergeState: MergeButton;
  /** In-flight merge action, rendered inline inside the main toolbar button. */
  mergeActivity?: MergeActivity | null;
  /** Changes to the pull request itself, such as closing it; no menu without any. */
  more: MenuItem[];
  onRequestReviewer?: (login: string, isTeam?: boolean) => Promise<void>;
  onRemoveReviewer?: (login: string, isTeam?: boolean) => Promise<void>;
}

/** How diffs are laid out: unified or split, whole files or changes only, wrapped or not. */
export function DiffControls({ prefs }: { prefs: Prefs }) {
  return (
    <>
      <IconButton
        label={prefs.collapseUnchanged ? "Show whole files (E)" : "Show changes only (E)"}
        aria-pressed={prefs.collapseUnchanged}
        className={prefs.collapseUnchanged ? "text-accent enabled:hover:text-accent" : "text-fg-3"}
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
        aria-pressed={prefs.wrapLines || prefs.viewMode === "split"}
        className={
          prefs.wrapLines || prefs.viewMode === "split"
            ? "text-accent enabled:hover:text-accent"
            : "text-fg-3"
        }
        disabled={prefs.viewMode === "split"}
        onClick={() => setPrefs({ wrapLines: !prefs.wrapLines })}
      >
        <WrapText size={15} />
      </IconButton>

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
    </>
  );
}

/** Closes a popover on Escape or a click outside `root`. */
export function useDismiss(open: boolean, root: React.RefObject<HTMLElement | null>, onClose: () => void) {
  useEffect(() => {
    if (!open) return;
    const onKey = (event: KeyboardEvent) => {
      if (event.key === "Escape") {
        if (document.querySelector('[role="menu"]')) return;
        event.stopPropagation();
        onClose();
      }
    };
    const onPointer = (event: PointerEvent) => {
      if (event.target instanceof Element && event.target.closest('[role="menu"]')) return;
      if (!root.current?.contains(event.target as Node)) onClose();
    };
    window.addEventListener("keydown", onKey, true);
    window.addEventListener("pointerdown", onPointer, true);
    return () => {
      window.removeEventListener("keydown", onKey, true);
      window.removeEventListener("pointerdown", onPointer, true);
    };
  }, [open, root, onClose]);
}

/** A header button whose details open in a popover, so the diff stays in view. */
function StatusItem({
  label,
  title,
  open,
  onOpenChange,
  button,
  children,
}: {
  label: string;
  title: string;
  open: boolean;
  onOpenChange: (open: boolean) => void;
  button: React.ReactNode;
  children: React.ReactNode;
}) {
  const root = useRef<HTMLDivElement>(null);
  useDismiss(open, root, () => onOpenChange(false));

  return (
    <div ref={root} className="relative">
      <Button
        variant="ghost"
        size="sm"
        aria-expanded={open}
        aria-haspopup="dialog"
        aria-label={label}
        title={title}
        className={cn("gap-1", open && "bg-active text-fg")}
        onClick={() => onOpenChange(!open)}
      >
        {button}
      </Button>
      {open && (
        <div
          role="dialog"
          aria-label={title}
          className="absolute top-full right-0 z-30 mt-1.5 max-h-[70vh] overflow-y-auto rounded-xl bg-raised p-3 text-[13px] shadow-popover"
        >
          {children}
        </div>
      )}
    </div>
  );
}

type Tone = "failure" | "warning" | "success";

/** Marks an icon's corner with a colored dot, holding a count when there is one. */
function CornerBadge({ tone, count, children }: { tone: Tone | null; count?: number; children: React.ReactNode }) {
  const color = tone === "failure" ? "bg-del" : tone === "warning" ? "bg-warn" : "bg-add";
  return (
    // Room on the right for a count, which hangs past the icon's edge.
    <span className={cn("relative flex items-center", tone && !!count && "mr-1.5")}>
      {children}
      {tone &&
        (count ? (
          <span
            className={cn(
              "absolute -top-1.5 -right-2 h-3.5 min-w-3.5 rounded-full px-[3px] text-center text-[9px] leading-3.5 font-semibold text-white tabular-nums ring-2 ring-panel",
              color,
            )}
          >
            {count}
          </span>
        ) : (
          <span className={cn("absolute -top-0.5 -right-1 size-[7px] rounded-full ring-2 ring-panel", color)} />
        ))}
    </span>
  );
}

/** Red with the failure count if any check failed, a plain amber dot if some are running, else a plain green dot. */
function checksBadge(pull: PullDetail): { tone: Tone; count?: number } {
  const failing = pull.checks.filter((check) => check.state === "FAILURE" || check.state === "ERROR").length;
  if (failing > 0) return { tone: "failure", count: failing };
  if (pull.checks.some((check) => check.state === "PENDING" || check.state === "EXPECTED")) return { tone: "warning" };
  return { tone: "success" };
}

/** The featured reviewers' faces, overlapping. */
function ReviewFaces({ featured }: { featured: FeaturedReviewers }) {
  const faces = [
    ...featured.people.map(({ reviewer }) => (
      <Avatar key={reviewer.login} src={reviewer.avatarUrl} name={reviewer.login} size={18} />
    )),
    ...featured.bots.map((bot) => <BotFace key={bot.name} bot={bot} size={18} />),
  ];
  if (faces.length === 0) return <ClipboardList size={14} className="text-fg" />;
  const shown = faces.slice(0, 3);
  return (
    <span className="flex items-center -space-x-1.5">
      {shown.map((face) => (
        <span key={face.key} className="rounded-full ring-2 ring-panel">
          {face}
        </span>
      ))}
      {faces.length > shown.length && (
        <span className="z-10 flex h-[18px] min-w-[18px] items-center justify-center rounded-full bg-active px-1 text-[10px] font-medium text-fg-2 ring-2 ring-panel">
          +{faces.length - shown.length}
        </span>
      )}
    </span>
  );
}

/** One button for the checks, then one for the reviews, then one per other automation, each with its details a click away. */
function StatusItems({
  pull,
  reviewReadyRules,
  open,
  onOpenChange,
  onOpenInPreview,
  onRequestReviewer,
  onRemoveReviewer,
}: {
  pull: PullDetail;
  reviewReadyRules: { humans: Prefs["humanReviewReadyRule"]; bots: Prefs["botReviewReadyRule"] };
  open: string | null;
  onOpenChange: (item: string | null) => void;
  onOpenInPreview?: (url: string) => void;
  onRequestReviewer?: (login: string, isTeam?: boolean) => Promise<void>;
  onRemoveReviewer?: (login: string, isTeam?: boolean) => Promise<void>;
}) {
  if (pull.isPartial) {
    const checksTone =
      pull.checkState === "SUCCESS"
        ? "success"
        : pull.checkState === "FAILURE" || pull.checkState === "ERROR"
          ? "failure"
          : pull.checkState === "PENDING" || pull.checkState === "EXPECTED"
            ? "warning"
            : null;
    const checksTitle =
      pull.checkState === "SUCCESS"
        ? "Checks passing"
        : pull.checkState === "FAILURE" || pull.checkState === "ERROR"
          ? "Checks failed"
          : pull.checkState === "PENDING" || pull.checkState === "EXPECTED"
            ? "Checks running"
            : null;
    if (!checksTone || !checksTitle) return null;
    return (
      <span title={checksTitle} aria-label={checksTitle} className="inline-flex h-7 items-center px-1.5 text-fg-2">
        <CornerBadge tone={checksTone}>
          <Beaker size={14} />
        </CornerBadge>
      </span>
    );
  }

  const toggle = (item: string) => (next: boolean) => onOpenChange(next ? item : open === item ? null : open);
  const reviewing = pull.bots.filter((bot) => REVIEWING_BOTS.has(bot.name));
  const others = pull.bots.filter((bot) => !REVIEWING_BOTS.has(bot.name));
  const decision = reviewDecisionLabel(pull.reviewDecision);
  const featured = featuredReviewers(pull, reviewing, reviewReadyRules);

  return (
    <>
      {pull.stack && (
        <StatusItem
          label={`Stack: pull request ${pull.stack.position} of ${pull.stack.size}`}
          title={`Stack (${pull.stack.position} of ${pull.stack.size})`}
          open={open === "stack"}
          onOpenChange={toggle("stack")}
          button={<Layers size={14} className="text-fg" />}
        >
          <StackPopover
            stack={pull.stack}
            currentNumber={pull.number}
            owner={pull.owner}
            repo={pull.repo}
            onClose={() => onOpenChange(null)}
          />
        </StatusItem>
      )}
      {pull.checks.length > 0 && (
        <StatusItem
          label={`Checks: ${passingChecks(pull)} of ${pull.checks.length} passing`}
          title="Checks (I)"
          open={open === "checks"}
          onOpenChange={toggle("checks")}
          button={
            <CornerBadge {...checksBadge(pull)}>
              <Beaker size={14} className="text-fg" />
            </CornerBadge>
          }
        >
          <ChecksList pull={pull} className="max-h-80 w-[400px]" />
        </StatusItem>
      )}
      <StatusItem
        label={`Reviews${decision ? `: ${decision}` : ""}`}
        title="Reviews"
        open={open === "reviews"}
        onOpenChange={toggle("reviews")}
        button={
          <CornerBadge tone={featured.tone}>
            <ReviewFaces featured={featured} />
          </CornerBadge>
        }
      >
        <ReviewsDetail
          pull={pull}
          bots={reviewing}
          reviewReadyRules={reviewReadyRules}
          onRequestReviewer={onRequestReviewer}
          onRemoveReviewer={onRemoveReviewer}
        />
      </StatusItem>
      {others.map((bot) => {
        const Logo = BOT_LOGOS[bot.name];
        return (
          <StatusItem
            key={bot.name}
            label={`${bot.name}: ${bot.text}`}
            title={bot.name}
            open={open === bot.name}
            onOpenChange={toggle(bot.name)}
            button={
              <CornerBadge tone={bot.status === "failure" || bot.status === "warning" ? bot.status : null}>
                {Logo ? <Logo className="text-fg" /> : bot.name}
              </CornerBadge>
            }
          >
            <BotDetail
              bot={bot}
              onOpenInPreview={PREVIEWABLE_BOTS.has(bot.name) ? onOpenInPreview : undefined}
            />
          </StatusItem>
        );
      })}
    </>
  );
}

/** A page's header: its title, a line about it, and its controls on the right. */
export function PageHeader({
  prefs,
  title,
  subtitle,
  children,
}: {
  prefs: Prefs;
  title: React.ReactNode;
  subtitle: React.ReactNode;
  children?: React.ReactNode;
}) {
  return (
    <header className="flex h-[52px] shrink-0 items-center gap-3 border-b border-line bg-panel pr-3 pl-2">
      {!prefs.sidebarOpen && (
        <IconButton label="Show pull requests ([)" onClick={() => setPrefs({ sidebarOpen: true })}>
          <PanelLeft size={15} />
        </IconButton>
      )}
      <div className={cn("min-w-0 flex-1", prefs.sidebarOpen && "pl-1.5")}>
        <div className="flex items-center gap-1.5">{title}</div>
        <div className="mt-px flex items-center gap-1.5 text-[11px] text-fg-2">{subtitle}</div>
      </div>
      <div className="flex shrink-0 items-center gap-1">{children}</div>
    </header>
  );
}

interface MorphingHeaderActionButtonProps {
  pull: PullDetail;
  action: ReturnType<typeof headerAction>;
  pending: number;
  mergeState: MergeButton;
  mergeActivity: MergeActivity | null;
  reviewOpen: boolean;
  onToggle: () => void;
}

function MorphingHeaderActionButton({
  pull,
  action,
  pending,
  mergeState,
  mergeActivity,
  reviewOpen,
  onToggle,
}: MorphingHeaderActionButtonProps) {
  const activeBusy = (action.type === "approved" || action.type === "merge") ? mergeActivity : null;

  const variant: React.ComponentProps<typeof Button>["variant"] = (() => {
    if (action.type === "review") return "primary";
    if (action.type === "merged") return "merged";
    if (action.type === "approved") {
      if (activeBusy === "enabling-auto-merge" || activeBusy === "readying") return "primary";
      if (activeBusy === "disabling-auto-merge") return "default";
      return "merge";
    }
    if (activeBusy) {
      if (activeBusy === "merging") return "merge";
      if (activeBusy === "disabling-auto-merge") return "default";
      return "primary";
    }
    if (mergeState.type === "conflicts") return "warn";
    if (mergeState.type === "draft") return "draft";
    if (mergeState.type === "ready" || mergeState.type === "auto-merging") return "merge";
    return "default";
  })();

  const title = (() => {
    if (action.type === "review") return `${action.update ? "Update" : "Submit"} your review (R)`;
    if (action.type === "merged") {
      return `This has merged. ${pull.viewerHasReviewed ? "Update" : "Submit"} a review anyway (R)`;
    }
    if (activeBusy) return MERGE_ACTIVITY_LABEL[activeBusy];
    if (action.type === "approved") {
      if (mergeState.type === "auto-merging") {
        return `Set to ${MERGE_METHOD_ACTION[mergeState.method].toLowerCase()} once requirements are met (R)`;
      }
      return "You approved this. Merge or change your review (R)";
    }
    if (mergeState.type === "conflicts") return "This branch has conflicts to resolve first (R)";
    if (mergeState.type === "draft") return "Mark this pull request ready for review (R)";
    if (mergeState.type === "auto-merging") {
      return `Set to ${MERGE_METHOD_ACTION[mergeState.method].toLowerCase()} once requirements are met (R)`;
    }
    if (mergeState.type === "enable-auto-merge") return "Enable auto-merge for this pull request (R)";
    return "Merge this pull request (R)";
  })();

  const contentKey = (() => {
    if (activeBusy) return `busy:${activeBusy}`;
    if (action.type === "review") return pending > 0 ? "review:pending" : `review:${action.update}`;
    if (action.type === "approved") {
      return mergeState.type === "auto-merging" ? "merge:auto-merging" : "approved";
    }
    if (action.type === "merged") return "merged";
    return `merge:${mergeState.type}`;
  })();

  const renderContent = () => {
    if (action.type === "review") {
      return (
        <>
          {pending > 0 ? "Submit Review" : action.update ? "Commented" : "Submit Review"}
          {pending > 0 && (
            <span className="rounded-full bg-white/25 px-1.5 text-[11px] leading-4 tabular-nums">{pending}</span>
          )}
        </>
      );
    }
    if (action.type === "merged") {
      return (
        <>
          <GitMergeIcon size={13} />
          Merged
        </>
      );
    }
    if (activeBusy) {
      return (
        <>
          <Spinner
            size={12}
            className={activeBusy === "disabling-auto-merge" ? "text-fg-2" : "text-white"}
          />
          {MERGE_ACTIVITY_LABEL[activeBusy]}
        </>
      );
    }
    if (action.type === "approved") {
      return mergeState.type === "auto-merging" ? "Auto-Merge Enabled" : "Approved";
    }
    return (
      <>
        {mergeState.type !== "auto-merging" && mergeState.type !== "draft" && <GitMergeIcon size={13} />}
        {mergeState.type === "conflicts"
          ? "Merge Conflicts"
          : mergeState.type === "draft"
            ? "Ready for Review"
            : mergeState.type === "auto-merging"
              ? "Auto-Merge Enabled"
              : mergeState.type === "enable-auto-merge"
                ? "Enable Auto Merge"
                : "Merge"}
      </>
    );
  };

  const probeRef = useRef<HTMLSpanElement>(null);
  const lastPullIdRef = useRef(pull.id);
  const hasMeasuredRef = useRef(false);
  const [measuredWidth, setMeasuredWidth] = useState<number | null>(null);
  const [animateMorph, setAnimateMorph] = useState(false);

  useLayoutEffect(() => {
    const probe = probeRef.current;
    if (!probe) return;
    const nextWidth = Math.ceil(probe.getBoundingClientRect().width);
    if (nextWidth <= 0) return;

    const switchedPull = lastPullIdRef.current !== pull.id;
    lastPullIdRef.current = pull.id;

    if (!hasMeasuredRef.current || switchedPull) {
      hasMeasuredRef.current = true;
      setAnimateMorph(false);
      setMeasuredWidth(nextWidth);
    } else {
      setAnimateMorph(true);
      setMeasuredWidth(nextWidth);
    }
  }, [pull.id, contentKey, pending]);

  return (
    <div className="relative inline-flex">
      <span
        ref={probeRef}
        aria-hidden
        className="pointer-events-none invisible fixed -top-[9999px] inline-flex h-7 items-center justify-center gap-1.5 border border-transparent px-2.5 text-[13px] font-medium whitespace-nowrap"
      >
        {renderContent()}
      </span>
      <Button
        variant={variant}
        disabled={Boolean(pull.isPartial)}
        aria-busy={activeBusy !== null || undefined}
        aria-expanded={reviewOpen && activeBusy === null}
        aria-haspopup="dialog"
        onClick={() => {
          if (activeBusy === null) onToggle();
        }}
        title={title}
        style={measuredWidth !== null ? { width: `${measuredWidth}px` } : undefined}
        className={cn(
          "overflow-hidden px-0",
          variant !== "default" &&
            "border border-transparent shadow-[inset_0_1px_0_rgb(255_255_255/0.2),0_1px_2px_rgb(0_0_0/0.1)]",
          animateMorph ? "action-morph-pill" : "transition-none",
        )}
      >
        <span
          key={contentKey}
          className={cn(
            "inline-flex items-center justify-center gap-1.5 px-2.5 whitespace-nowrap",
            animateMorph && "action-morph-content",
          )}
        >
          {renderContent()}
        </span>
      </Button>
    </div>
  );
}

export function PullHeader({
  pull,
  stateSlow,
  prefs,
  refreshing,
  pinned,
  tab,
  hasPreview,
  previewActions,
  onShowTab,
  onOpenInPreview,
  statusOpen,
  onStatusOpenChange,
  reviewOpen,
  onReviewOpenChange,
  review,
  merge,
  mergeState,
  mergeActivity = null,
  more,
  onRequestReviewer,
  onRemoveReviewer,
}: PullHeaderProps) {
  const pending = pendingCommentCount(pull);
  const action = headerAction(pull);
  const syncing = useDelayed(refreshing);
  const reviewRoot = useRef<HTMLDivElement>(null);
  useDismiss(reviewOpen, reviewRoot, () => onReviewOpenChange(false));
  const moreMenu = useAnchoredMenu("right");

  return (
    <PageHeader
      prefs={prefs}
      title={
        <>
          <SlowSwap slow={stateSlow} size={14}>
            <PullStateIcon state={pull.state} isDraft={pull.isDraft} />
          </SlowSwap>
          <h1 className="selectable truncate text-sm font-semibold">{pull.title}</h1>
          <span className="shrink-0 text-sm text-fg-3">#{pull.number}</span>
          <button
            type="button"
            aria-label={pinned ? "Unpin (⇧P)" : "Pin (⇧P)"}
            title={pinned ? "Unpin (⇧P)" : "Pin (⇧P)"}
            aria-pressed={pinned}
            onClick={() => togglePin(pull)}
            className={cn(
              "inline-flex size-5 shrink-0 items-center justify-center rounded hover:bg-hover",
              pinned ? "text-accent" : "text-fg-3 hover:text-fg",
            )}
          >
            <Pin size={12} fill={pinned ? "currentColor" : "none"} />
          </button>
          {syncing && <Spinner size={12} className="shrink-0" />}
        </>
      }
      subtitle={
        <>
          <span className="shrink-0">
            {pull.owner}/{pull.repo}
          </span>
          <span className="text-fg-3">·</span>
          {pull.author && <Avatar src={pull.author.avatarUrl} name={pull.author.login} size={12} />}
          <span className="shrink-0">{pull.author?.login ?? "ghost"}</span>
          {pull.headLabel && (
            <>
              <span className="text-fg-3">·</span>
              <span className="truncate font-mono">{pull.headLabel}</span>
            </>
          )}
          {pull.baseRefName && (
            <>
              <ArrowRight size={10} className="shrink-0 text-fg-3" />
              <span className="shrink-0 font-mono">{pull.baseRefName}</span>
            </>
          )}
        </>
      }
    >
      <div className="flex rounded-md bg-active p-0.5" role="group" aria-label="Show">
        {(
          [
            { id: "overview", label: "Overview", count: null, title: "Overview (G)" },
            { id: "changes", label: "Changes", count: pull.isPartial ? null : pull.changedFiles, title: "Changes (G)" },
            { id: "comments", label: "Reviews", count: null, title: "Reviews (M)" },
            ...((hasPreview ?? pull.previewPages.length > 0)
              ? [{ id: "preview", label: "Preview", count: null, title: "Preview a deployment or MCP server (B)" } as const]
              : []),
          ] as const
        ).map(({ id, label, count, title }) => (
          <button
            key={id}
            type="button"
            aria-pressed={tab === id}
            title={title}
            disabled={(pull.isPartial && id !== "overview") || (id === "changes" && pull.files.length === 0)}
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

      {tab === "changes" && (
        <div className="flex items-center gap-1 transition-opacity duration-150 starting:opacity-0">
          <DiffControls prefs={prefs} />
          <div className="mx-1.5 h-4 w-px bg-line" />
        </div>
      )}

      {tab === "preview" && previewActions && (
        <div className="flex items-center gap-1 transition-opacity duration-150 starting:opacity-0">
          {previewActions}
          <div className="mx-1.5 h-4 w-px bg-line" />
        </div>
      )}

      <StatusItems
        pull={pull}
        reviewReadyRules={{ humans: prefs.humanReviewReadyRule, bots: prefs.botReviewReadyRule }}
        open={statusOpen}
        onOpenChange={onStatusOpenChange}
        onOpenInPreview={onOpenInPreview}
        onRequestReviewer={onRequestReviewer}
        onRemoveReviewer={onRemoveReviewer}
      />

      <div className="mx-1.5 h-4 w-px bg-line" />

      {more.length > 0 && (
        <IconButton
          label="More actions"
          aria-haspopup="menu"
          aria-expanded={moreMenu.at !== null}
          active={moreMenu.at !== null}
          onClick={(event) => moreMenu.open(event.currentTarget)}
        >
          <Ellipsis size={15} />
        </IconButton>
      )}
      {moreMenu.at && <ContextMenu at={moreMenu.at} items={more} label="More actions" onClose={moreMenu.close} />}

      <div ref={reviewRoot} className="relative">
        <MorphingHeaderActionButton
          pull={pull}
          action={action}
          pending={pending}
          mergeState={mergeState}
          mergeActivity={mergeActivity}
          reviewOpen={reviewOpen}
          onToggle={() => onReviewOpenChange(!reviewOpen)}
        />
        {reviewOpen && !pull.isPartial && mergeActivity === null && (
          <div
            role="dialog"
            aria-label={
              action.type === "merge"
                ? "Merge pull request"
                : showsMergeInPopover(pull)
                  ? "Merge or change review"
                  : pull.viewerHasReviewed
                    ? "Update review"
                    : "Submit review"
            }
            className="absolute top-full right-0 z-30 mt-1.5 overflow-hidden rounded-xl bg-raised text-[13px] shadow-popover"
          >
            {action.type === "merge" ? merge : review}
          </div>
        )}
      </div>
    </PageHeader>
  );
}
