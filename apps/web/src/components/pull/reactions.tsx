"use client";

import { SmilePlus } from "lucide-react";
import { useEffect, useLayoutEffect, useRef, useState, type MouseEvent } from "react";
import { createPortal } from "react-dom";

import { IconButton } from "@/components/ui";
import {
  formatReactionTooltip,
  REACTION_CONTENTS,
  REACTION_META,
  type ReactionContent,
  type ReactionGroup,
} from "@/lib/github/types";
import { cn } from "@/lib/util";

interface ReactionsBarProps {
  reactions: readonly ReactionGroup[];
  canReact?: boolean;
  showAddButton?: boolean;
  compact?: boolean;
  onToggle?: (content: ReactionContent, reacted: boolean) => void;
  className?: string;
}

function ReactionPill({
  group,
  compact,
  interactive,
  onToggle,
}: {
  group: ReactionGroup;
  compact: boolean;
  interactive: boolean;
  onToggle?: (content: ReactionContent, reacted: boolean) => void;
}) {
  const meta = REACTION_META[group.content];
  const reactorsText = formatReactionTooltip(group);
  const label = `${meta.label}: ${reactorsText}`;
  const pillRef = useRef<HTMLElement | null>(null);
  const timerRef = useRef<ReturnType<typeof setTimeout> | null>(null);
  const [tooltip, setTooltip] = useState<{ left: number; top: number; below: boolean } | null>(null);

  const clearTimer = () => {
    if (timerRef.current !== null) {
      clearTimeout(timerRef.current);
      timerRef.current = null;
    }
  };

  const openTooltip = () => {
    const el = pillRef.current;
    if (!el) return;
    const rect = el.getBoundingClientRect();
    const usersCount = group.users?.length ?? 0;
    const estimatedHeight = 36 + usersCount * 18 + (group.count > usersCount ? 18 : 0);
    const above = rect.bottom + 4 + estimatedHeight > window.innerHeight - 8 && rect.top > estimatedHeight + 12;
    const left = Math.min(Math.max(8, rect.left), window.innerWidth - 200);
    setTooltip({ left, top: above ? rect.top - 4 : rect.bottom + 4, below: !above });
  };

  const scheduleTooltip = () => {
    clearTimer();
    timerRef.current = setTimeout(openTooltip, 150);
  };

  const hideTooltip = () => {
    clearTimer();
    setTooltip(null);
  };

  useEffect(() => clearTimer, []);

  const pillClass = cn(
    "inline-flex items-center rounded-full border leading-none transition-colors",
    compact ? "h-5 gap-1 px-1.5 text-[11px]" : "h-6 gap-1.5 px-2 text-[11.5px]",
    group.viewerHasReacted ? "border-accent/45 bg-accent-soft text-accent" : "border-line bg-bg text-fg-2",
    interactive &&
      (group.viewerHasReacted ? "hover:border-accent/70 hover:bg-accent-soft/80" : "hover:bg-hover hover:text-fg"),
  );

  const content = (
    <>
      <span className={compact ? "text-[11px]" : "text-[12px]"} aria-hidden>
        {meta.emoji}
      </span>
      <span className={cn("tabular-nums", group.viewerHasReacted ? "font-semibold" : "font-medium")}>
        {group.count}
      </span>
    </>
  );

  return (
    <>
      {interactive && onToggle ? (
        <button
          ref={(node) => {
            pillRef.current = node;
          }}
          type="button"
          aria-label={label}
          aria-pressed={group.viewerHasReacted}
          onMouseEnter={scheduleTooltip}
          onMouseLeave={hideTooltip}
          onFocus={openTooltip}
          onBlur={hideTooltip}
          onClick={(event) => {
            event.stopPropagation();
            hideTooltip();
            onToggle(group.content, !group.viewerHasReacted);
          }}
          className={pillClass}
        >
          {content}
        </button>
      ) : (
        <span
          ref={(node) => {
            pillRef.current = node;
          }}
          aria-label={label}
          onMouseEnter={scheduleTooltip}
          onMouseLeave={hideTooltip}
          className={pillClass}
        >
          {content}
        </span>
      )}
      {tooltip &&
        typeof document !== "undefined" &&
        createPortal(
          <div
            role="tooltip"
            style={{
              position: "fixed",
              left: tooltip.left,
              top: tooltip.top,
              transform: tooltip.below ? "none" : "translateY(-100%)",
            }}
            className="pointer-events-none z-50 flex min-w-[112px] max-w-[240px] flex-col gap-1 rounded-lg border border-line bg-bg px-2.5 py-2 text-[11.5px] leading-snug text-fg shadow-lg"
          >
            <div className="flex items-center gap-1.5 text-[11px] font-medium text-fg-2">
              <span className="shrink-0 text-[12px]" aria-hidden>
                {meta.emoji}
              </span>
              <span>{(group.users?.length ?? 0) === 0 ? `${meta.label} (${group.count})` : meta.label}</span>
            </div>
            {(group.users?.length ?? 0) > 0 && (
              <ul className="flex flex-col gap-0.5">
                {group.users!.map((login) => (
                  <li key={login} className="truncate text-fg">
                    {login}
                  </li>
                ))}
                {group.count > group.users!.length && (
                  <li className="text-[11px] text-fg-2">and {group.count - group.users!.length} more</li>
                )}
              </ul>
            )}
          </div>,
          document.body,
        )}
    </>
  );
}

/** Emoji reaction pills with an optional picker popover to add or toggle reactions. */
export function ReactionsBar({
  reactions,
  canReact = false,
  showAddButton = true,
  compact = false,
  onToggle,
  className,
}: ReactionsBarProps) {
  const interactive = canReact && Boolean(onToggle);
  return (
    <div className={cn("flex flex-wrap items-center", compact ? "gap-1" : "gap-1.5", className)}>
      {reactions.map((group) => (
        <ReactionPill
          key={group.content}
          group={group}
          compact={compact}
          interactive={interactive}
          onToggle={onToggle}
        />
      ))}
      {interactive && showAddButton && onToggle && (
        <AddReactionButton reactions={reactions} compact={compact} onToggle={onToggle} />
      )}
    </div>
  );
}

interface AddReactionButtonProps {
  reactions: readonly ReactionGroup[];
  compact?: boolean;
  borderless?: boolean;
  onToggle: (content: ReactionContent, reacted: boolean) => void;
}

const POPOVER_WIDTH = 248;
const POPOVER_HEIGHT = 40;
const EDGE_MARGIN = 8;

/** Small smiley button that opens the 8-emoji GitHub reaction picker popover. */
export function AddReactionButton({
  reactions,
  compact = false,
  borderless = false,
  onToggle,
}: AddReactionButtonProps) {
  const [open, setOpen] = useState(false);
  const [coords, setCoords] = useState<{ top: number; left: number } | null>(null);
  const triggerRef = useRef<HTMLButtonElement>(null);
  const popoverRef = useRef<HTMLDivElement>(null);

  useLayoutEffect(() => {
    if (!open || !triggerRef.current) return;
    const rect = triggerRef.current.getBoundingClientRect();
    const spaceBelow = window.innerHeight - rect.bottom;
    const top =
      spaceBelow >= POPOVER_HEIGHT + EDGE_MARGIN
        ? rect.bottom + 4
        : Math.max(EDGE_MARGIN, rect.top - POPOVER_HEIGHT - 4);
    const maxLeft = Math.max(EDGE_MARGIN, window.innerWidth - POPOVER_WIDTH - EDGE_MARGIN);
    const left = Math.min(Math.max(EDGE_MARGIN, rect.left), maxLeft);
    setCoords({ top, left });
  }, [open]);

  useEffect(() => {
    if (!open) return;
    const onPointerDown = (event: PointerEvent) => {
      const target = event.target as Node | null;
      if (triggerRef.current?.contains(target) || popoverRef.current?.contains(target)) return;
      setOpen(false);
    };
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.key === "Escape") {
        event.stopPropagation();
        setOpen(false);
      }
    };
    const onScroll = () => setOpen(false);
    document.addEventListener("pointerdown", onPointerDown, true);
    document.addEventListener("keydown", onKeyDown, true);
    window.addEventListener("scroll", onScroll, true);
    return () => {
      document.removeEventListener("pointerdown", onPointerDown, true);
      document.removeEventListener("keydown", onKeyDown, true);
      window.removeEventListener("scroll", onScroll, true);
    };
  }, [open]);

  const trigger = {
    ref: triggerRef,
    "aria-expanded": open,
    "aria-haspopup": "dialog" as const,
    onClick(event: MouseEvent<HTMLButtonElement>) {
      event.stopPropagation();
      setOpen((prev) => !prev);
    },
  };

  return (
    <>
      {borderless ? (
        <IconButton {...trigger} label="Add reaction" compact active={open}>
          <SmilePlus size={13} />
        </IconButton>
      ) : (
        <button
          {...trigger}
          type="button"
          title="Add reaction"
          aria-label="Add reaction"
          className={cn(
            "inline-flex shrink-0 items-center justify-center rounded-full border border-line transition-colors hover:bg-hover hover:text-fg",
            compact ? "h-5 w-5" : "h-6 w-6",
            open ? "bg-hover text-fg" : "bg-bg text-fg-3",
          )}
        >
          <SmilePlus size={compact ? 11 : 13} />
        </button>
      )}
      {open &&
        coords &&
        typeof document !== "undefined" &&
        createPortal(
          <div
            ref={popoverRef}
            role="dialog"
            aria-label="Add reaction"
            style={{ top: coords.top, left: coords.left }}
            onClick={(event) => event.stopPropagation()}
            className="fixed z-50 flex items-center gap-0.5 rounded-lg border border-line bg-raised p-1 shadow-popover"
          >
            {REACTION_CONTENTS.map((content) => {
              const meta = REACTION_META[content];
              const reacted = reactions.some((g) => g.content === content && g.viewerHasReacted);
              return (
                <button
                  key={content}
                  type="button"
                  title={meta.label}
                  aria-label={meta.label}
                  aria-pressed={reacted}
                  onClick={() => {
                    setOpen(false);
                    onToggle(content, !reacted);
                  }}
                  className={cn(
                    "flex size-7 items-center justify-center rounded-md text-[15px] transition-colors",
                    reacted
                      ? "border border-accent/45 bg-accent-soft"
                      : "hover:bg-hover",
                  )}
                >
                  {meta.emoji}
                </button>
              );
            })}
          </div>,
          document.body,
        )}
    </>
  );
}
