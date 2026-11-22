"use client";

import {
  Check,
  CircleDashed,
  CircleDot,
  GitMerge,
  GitPullRequest,
  GitPullRequestClosed,
  GitPullRequestDraft,
  LoaderCircle,
  MessageSquare,
  X,
} from "lucide-react";
import { useEffect, useRef, type ButtonHTMLAttributes, type ReactNode } from "react";

import type { CheckState, PullState, ReviewDecision, ReviewState } from "@/lib/github/types";
import { cn } from "@/lib/util";

export function Spinner({ size = 14, className }: { size?: number; className?: string }) {
  return <LoaderCircle size={size} className={cn("spin text-fg-3", className)} aria-label="Loading" />;
}

interface ButtonProps extends ButtonHTMLAttributes<HTMLButtonElement> {
  variant?: "default" | "primary" | "ghost" | "danger";
  size?: "sm" | "md";
  busy?: boolean;
}

export function Button({
  variant = "default",
  size = "md",
  busy = false,
  className,
  children,
  disabled,
  ...rest
}: ButtonProps) {
  return (
    <button
      type="button"
      disabled={disabled || busy}
      className={cn(
        "inline-flex shrink-0 items-center justify-center gap-1.5 rounded-md font-medium whitespace-nowrap",
        "transition-colors disabled:opacity-50",
        size === "sm" ? "h-6 px-2 text-xs" : "h-7 px-2.5 text-[13px]",
        variant === "default" &&
          "border border-line bg-raised shadow-[0_1px_0_rgb(0_0_0/0.03)] enabled:hover:bg-hover enabled:active:bg-active",
        variant === "primary" &&
          "bg-accent text-accent-fg enabled:hover:brightness-110 enabled:active:brightness-95",
        variant === "ghost" && "text-fg-2 enabled:hover:bg-hover enabled:hover:text-fg enabled:active:bg-active",
        variant === "danger" && "border border-line bg-raised text-del enabled:hover:bg-del-bg",
        className,
      )}
      {...rest}
    >
      {busy && <Spinner size={12} className={variant === "primary" ? "text-accent-fg" : undefined} />}
      {children}
    </button>
  );
}

interface IconButtonProps extends ButtonHTMLAttributes<HTMLButtonElement> {
  label: string;
  active?: boolean;
}

/** A square, icon-only button. `label` is its accessible name and tooltip. */
export function IconButton({ label, active, className, children, ...rest }: IconButtonProps) {
  return (
    <button
      type="button"
      aria-label={label}
      title={label}
      className={cn(
        "inline-flex size-7 shrink-0 items-center justify-center rounded-md text-fg-2 transition-colors",
        "enabled:hover:bg-hover enabled:hover:text-fg enabled:active:bg-active disabled:opacity-40",
        active && "bg-active text-fg",
        className,
      )}
      {...rest}
    >
      {children}
    </button>
  );
}

export function Kbd({ children }: { children: ReactNode }) {
  return (
    <kbd className="inline-flex h-[18px] min-w-[18px] items-center justify-center rounded border border-line bg-raised px-1 font-sans text-[11px] text-fg-2">
      {children}
    </kbd>
  );
}

export function Avatar({
  src,
  name,
  size = 18,
}: {
  src: string | null | undefined;
  name: string;
  size?: number;
}) {
  const style = { width: size, height: size };
  if (!src) {
    return (
      <span
        style={{ ...style, fontSize: size * 0.5 }}
        className="inline-flex shrink-0 items-center justify-center rounded-full bg-active font-medium text-fg-2 uppercase"
        title={name}
      >
        {name.slice(0, 1)}
      </span>
    );
  }
  return (
    // Avatars come from GitHub's CDN at a fixed small size; the image optimizer adds nothing.
    // eslint-disable-next-line @next/next/no-img-element
    <img src={src} alt="" title={name} style={style} className="shrink-0 rounded-full bg-active" />
  );
}

export function PullStateIcon({
  state,
  isDraft,
  size = 14,
}: {
  state: PullState;
  isDraft: boolean;
  size?: number;
}) {
  if (state === "MERGED") return <GitMerge size={size} className="shrink-0 text-done" />;
  if (state === "CLOSED") return <GitPullRequestClosed size={size} className="shrink-0 text-del" />;
  if (isDraft) return <GitPullRequestDraft size={size} className="shrink-0 text-fg-3" />;
  return <GitPullRequest size={size} className="shrink-0 text-add" />;
}

const CHECK_LABEL: Record<NonNullable<CheckState>, string> = {
  SUCCESS: "Checks passed",
  FAILURE: "Checks failed",
  ERROR: "Checks errored",
  PENDING: "Checks running",
  EXPECTED: "Checks expected",
};

export function CheckIcon({ state, size = 13 }: { state: CheckState; size?: number }) {
  if (!state) return null;
  const label = CHECK_LABEL[state];
  if (state === "SUCCESS") {
    return <Check size={size} className="shrink-0 text-add" aria-label={label} />;
  }
  if (state === "FAILURE" || state === "ERROR") {
    return <X size={size} className="shrink-0 text-del" aria-label={label} />;
  }
  return <CircleDot size={size} className="shrink-0 text-warn" aria-label={label} />;
}

export function reviewDecisionLabel(decision: ReviewDecision): string | null {
  if (decision === "APPROVED") return "Approved";
  if (decision === "CHANGES_REQUESTED") return "Changes requested";
  if (decision === "REVIEW_REQUIRED") return "Review required";
  return null;
}

export function ReviewStateIcon({
  state,
  size = 13,
}: {
  state: ReviewState | ReviewDecision | null;
  size?: number;
}) {
  if (state === "APPROVED") return <Check size={size} className="shrink-0 text-add" aria-label="Approved" />;
  if (state === "CHANGES_REQUESTED") {
    return <X size={size} className="shrink-0 text-del" aria-label="Changes requested" />;
  }
  if (state === "COMMENTED") {
    return <MessageSquare size={size} className="shrink-0 text-fg-3" aria-label="Commented" />;
  }
  return <CircleDashed size={size} className="shrink-0 text-fg-3" aria-label="Awaiting review" />;
}

/** Additions and deletions, e.g. `+120 −14`. */
export function DiffStat({
  additions,
  deletions,
  className,
}: {
  additions: number;
  deletions: number;
  className?: string;
}) {
  return (
    <span className={cn("shrink-0 font-mono text-[11px] tabular-nums", className)}>
      <span className="text-add">+{additions}</span>{" "}
      <span className="text-del">−{deletions}</span>
    </span>
  );
}

/**
 * A modal sheet. Closes on Escape and on a click outside, and returns focus
 * to whatever had it before the dialog opened.
 */
export function Dialog({
  onClose,
  children,
  className,
  label,
  align = "center",
}: {
  onClose: () => void;
  children: ReactNode;
  className?: string;
  label: string;
  align?: "center" | "top";
}) {
  const panel = useRef<HTMLDivElement>(null);

  useEffect(() => {
    const previous = document.activeElement as HTMLElement | null;
    const onKey = (event: KeyboardEvent) => {
      if (event.key === "Escape") {
        event.stopPropagation();
        onClose();
      }
    };
    window.addEventListener("keydown", onKey, true);
    return () => {
      window.removeEventListener("keydown", onKey, true);
      previous?.focus?.();
    };
  }, [onClose]);

  return (
    <div
      className={cn(
        "fixed inset-0 z-50 flex justify-center bg-black/25 p-6",
        align === "center" ? "items-center" : "items-start pt-[12vh]",
      )}
      onMouseDown={(event) => {
        if (event.target === event.currentTarget) onClose();
      }}
    >
      <div
        ref={panel}
        role="dialog"
        aria-modal="true"
        aria-label={label}
        className={cn(
          "flex max-h-full w-full flex-col overflow-hidden rounded-xl bg-raised shadow-popover",
          className,
        )}
      >
        {children}
      </div>
    </div>
  );
}
