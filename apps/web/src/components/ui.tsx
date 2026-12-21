"use client";

import { Check, CircleDashed, CircleDot, LoaderCircle, MessageSquare, X } from "lucide-react";
import {
  useCallback,
  useEffect,
  useLayoutEffect,
  useReducer,
  useRef,
  useState,
  type ButtonHTMLAttributes,
  type ComponentPropsWithRef,
  type ReactNode,
} from "react";

import { GitMergeIcon, GitPullClosedIcon, GitPullDraftIcon, GitPullOpenIcon } from "@/components/git-icons";
import { createPortal } from "react-dom";

import type { CheckState, PullState, ReviewDecision, ReviewState } from "@/lib/github/types";
import { cn, nextTimeAgoChange, timeAgo, timeAgoPhrase } from "@/lib/util";

// The longest delay `setTimeout` takes; longer ones fire at once.
const LONGEST_TIMEOUT = 2 ** 31 - 1;

/** How long ago `at` was, as `timeAgo` or `timeAgoPhrase` puts it, rendered again whenever the text changes. */
export function Ago({ at, phrase = false }: { at: string; phrase?: boolean }) {
  const [, rerender] = useReducer((count: number) => count + 1, 0);
  useEffect(() => {
    let timer: ReturnType<typeof setTimeout> | undefined;
    const schedule = () => {
      clearTimeout(timer);
      const delay = Math.min(nextTimeAgoChange(at) - Date.now(), LONGEST_TIMEOUT);
      timer = setTimeout(() => {
        rerender();
        schedule();
      }, delay);
    };
    // A hidden tab's timers are throttled, and a sleeping computer's are late.
    const shown = () => {
      if (document.visibilityState !== "visible") return;
      rerender();
      schedule();
    };
    schedule();
    document.addEventListener("visibilitychange", shown);
    return () => {
      clearTimeout(timer);
      document.removeEventListener("visibilitychange", shown);
    };
  }, [at]);
  return phrase ? timeAgoPhrase(at) : timeAgo(at);
}

export function Spinner({ size = 14, className }: { size?: number; className?: string }) {
  return <LoaderCircle size={size} className={cn("spin text-fg-3", className)} aria-label="Loading" />;
}

export type BadgeTone = "neutral" | "warn" | "accent" | "add";

const BADGE_TONE: Record<BadgeTone, string> = {
  neutral: "bg-active text-fg-2",
  warn: "bg-warn-bg text-warn",
  accent: "bg-accent-soft text-accent",
  add: "bg-add-bg text-add",
};

/** Compact rounded-square badge for status tags like Pending, Outdated, Bot, Local, and Unpushed. */
export function Badge({
  tone = "neutral",
  title,
  className,
  children,
}: {
  tone?: BadgeTone;
  title?: string;
  className?: string;
  children: ReactNode;
}) {
  return (
    <span
      title={title}
      className={cn(
        "inline-flex shrink-0 items-center rounded px-1.5 py-px text-[10.5px] leading-[14px] font-medium",
        BADGE_TONE[tone],
        className,
      )}
    >
      {children}
    </span>
  );
}

/**
 * `children`, such as a checkmark, turning into a spinner in their color while a change to them is slow to arrive.
 * They keep their space, so nothing around them moves.
 */
export function SlowSwap({ slow, size, children }: { slow: boolean; size: number; children: ReactNode }) {
  const swap = "transition-[opacity,scale] duration-300 ease-[cubic-bezier(0.34,1.56,0.64,1)]";
  return (
    <span className="relative inline-flex shrink-0 items-center justify-center">
      <span className={cn("inline-flex", swap, slow && "scale-40 opacity-0")}>{children}</span>
      <span className={cn("absolute inline-flex", swap, !slow && "scale-40 opacity-0")} aria-hidden={!slow}>
        <LoaderCircle size={size} className="spin" aria-label="Sending" />
      </span>
    </span>
  );
}

interface ButtonProps extends ButtonHTMLAttributes<HTMLButtonElement> {
  /**
   * `merge` and `bypass` are the solid green and red of merging, and of merging past the rules. `warn` is the
   * solid warning color of a merge held back by conflicts, and `merged` the purple of a merged pull request.
   */
  variant?: "default" | "primary" | "ghost" | "danger" | "merge" | "draft" | "bypass" | "warn" | "merged";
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
        (variant === "merge" || variant === "draft" || variant === "bypass" || variant === "merged") &&
          "text-white enabled:hover:brightness-110 enabled:active:brightness-95",
        variant === "merge" && "bg-merge",
        variant === "draft" && "bg-draft",
        variant === "bypass" && "bg-del",
        variant === "merged" && "bg-done",
        variant === "warn" && "bg-warn text-bg enabled:hover:brightness-110 enabled:active:brightness-95",
        className,
      )}
      {...rest}
    >
      {busy && (
        <Spinner
          size={12}
          className={cn(
            variant === "primary" && "text-accent-fg",
            (variant === "merge" || variant === "draft" || variant === "bypass" || variant === "merged") &&
              "text-white",
          )}
        />
      )}
      {children}
    </button>
  );
}

interface IconButtonProps extends ComponentPropsWithRef<"button"> {
  label: string;
  active?: boolean;
  compact?: boolean;
}

/** A square, icon-only button. `label` is its accessible name and tooltip. */
export function IconButton({ label, active, compact, className, children, ...rest }: IconButtonProps) {
  return (
    <button
      type="button"
      aria-label={label}
      title={label}
      className={cn(
        "inline-flex shrink-0 items-center justify-center transition-colors enabled:hover:text-fg disabled:opacity-40",
        compact
          ? "size-5 rounded focus-visible:text-fg"
          : "size-7 rounded-md enabled:hover:bg-hover enabled:active:bg-active",
        active ? "text-fg" : compact ? "text-fg-3" : "text-fg-2",
        active && !compact && "bg-active",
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
  invertInDark = false,
}: {
  src: string | null | undefined;
  name: string;
  size?: number;
  /** For a dark mark on a clear ground, which would vanish against dark mode's backgrounds. */
  invertInDark?: boolean;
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
    <img
      src={src}
      alt=""
      title={name}
      style={style}
      className={cn("shrink-0 rounded-full bg-active", invertInDark && "dark:bg-transparent dark:invert")}
    />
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
  if (state === "MERGED") return <GitMergeIcon size={size} className="shrink-0 text-done" aria-label="Merged" />;
  if (state === "CLOSED") return <GitPullClosedIcon size={size} className="shrink-0 text-del" aria-label="Closed" />;
  if (isDraft) return <GitPullDraftIcon size={size} className="shrink-0 text-fg-3" aria-label="Draft" />;
  return <GitPullOpenIcon size={size} className="shrink-0 text-add" aria-label="Open" />;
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
  muted = false,
}: {
  state: ReviewState | ReviewDecision | null;
  size?: number;
  muted?: boolean;
}) {
  if (state === "APPROVED") {
    return <Check size={size} className={cn("shrink-0", muted ? "text-fg-3" : "text-add")} aria-label="Approved" />;
  }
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
      // A focused control with its own popup open, such as suggestions, closes that first.
      if (event.target instanceof Element && event.target.getAttribute("aria-expanded") === "true") return;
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

export type MenuItem = { label: string; onSelect: () => void; danger?: boolean; disabled?: boolean } | "separator";

/** Where a `ContextMenu` opened from a button goes: under it, lined up with its `edge`. */
export function useAnchoredMenu(edge: "left" | "right") {
  const [at, setAt] = useState<{ x: number; y: number } | null>(null);
  // Pressing the button closes its open menu before the click lands, which must not open it again.
  const closedAt = useRef(0);
  const close = useCallback(() => {
    closedAt.current = performance.now();
    setAt(null);
  }, []);
  const open = useCallback(
    (button: HTMLElement) => {
      if (performance.now() - closedAt.current < 300) return;
      const box = button.getBoundingClientRect();
      // At the right edge, the menu flips left so it ends under the button.
      setAt({ x: edge === "right" ? box.right : box.left, y: box.bottom + 4 });
    },
    [edge],
  );
  return { at, open, close };
}

/**
 * A menu opened at the pointer, as on a right click. Closes on Escape, a click
 * outside, scrolling, or leaving the window; arrow keys move between items.
 */
export function ContextMenu({
  at,
  items,
  label,
  onClose,
}: {
  at: { x: number; y: number };
  items: MenuItem[];
  label: string;
  onClose: () => void;
}) {
  const menu = useRef<HTMLDivElement>(null);
  const [position, setPosition] = useState(at);

  // Kept on screen: flipped up or left when it would run past the edge.
  useLayoutEffect(() => {
    const box = menu.current?.getBoundingClientRect();
    if (!box) return;
    setPosition({
      x: at.x + box.width > window.innerWidth - 4 ? Math.max(4, at.x - box.width) : at.x,
      y: at.y + box.height > window.innerHeight - 4 ? Math.max(4, at.y - box.height) : at.y,
    });
    menu.current?.focus();
  }, [at]);

  useEffect(() => {
    const previous = document.activeElement as HTMLElement | null;
    const onPointer = (event: PointerEvent) => {
      if (!menu.current?.contains(event.target as Node)) onClose();
    };
    const onKey = (event: KeyboardEvent) => {
      if (event.key === "Escape") {
        event.stopPropagation();
        onClose();
      }
    };
    window.addEventListener("pointerdown", onPointer, true);
    window.addEventListener("keydown", onKey, true);
    window.addEventListener("scroll", onClose, true);
    window.addEventListener("blur", onClose);
    window.addEventListener("resize", onClose);
    return () => {
      window.removeEventListener("pointerdown", onPointer, true);
      window.removeEventListener("keydown", onKey, true);
      window.removeEventListener("scroll", onClose, true);
      window.removeEventListener("blur", onClose);
      window.removeEventListener("resize", onClose);
      previous?.focus?.();
    };
  }, [onClose]);

  const step = (by: number) => {
    const all = [...(menu.current?.querySelectorAll<HTMLElement>("[role=menuitem]:not(:disabled)") ?? [])];
    if (all.length === 0) return;
    const index = all.indexOf(document.activeElement as HTMLElement);
    all[(index + by + all.length) % all.length]?.focus();
  };

  return createPortal(
    <div
      ref={menu}
      role="menu"
      aria-label={label}
      tabIndex={-1}
      onContextMenu={(event) => event.preventDefault()}
      onKeyDown={(event) => {
        if (event.key === "ArrowDown" || event.key === "ArrowUp") {
          event.preventDefault();
          step(event.key === "ArrowDown" ? 1 : -1);
        }
      }}
      className="fixed z-50 min-w-[180px] rounded-lg bg-raised p-1 text-[13px] shadow-popover outline-none"
      style={{ left: position.x, top: position.y }}
    >
      {items.map((item, index) =>
        item === "separator" ? (
          <div key={`separator-${index}`} role="separator" className="mx-2 my-1 h-px bg-line-soft" />
        ) : (
          <button
            key={item.label}
            type="button"
            role="menuitem"
            disabled={item.disabled}
            onClick={() => {
              if (item.disabled) return;
              onClose();
              item.onSelect();
            }}
            className={cn(
              "flex h-7 w-full items-center rounded-md px-2.5 text-left outline-none hover:bg-accent hover:text-accent-fg focus:bg-accent focus:text-accent-fg disabled:cursor-default disabled:text-fg-3 disabled:hover:bg-transparent disabled:hover:text-fg-3",
              item.danger && !item.disabled && "text-del",
            )}
          >
            {item.label}
          </button>
        ),
      )}
    </div>,
    document.body,
  );
}
