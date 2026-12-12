"use client";

import { SmilePlus } from "lucide-react";
import { useEffect, useLayoutEffect, useRef, useState, type MouseEvent } from "react";
import { createPortal } from "react-dom";

import { IconButton } from "@/components/ui";
import {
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
      {reactions.map((group) => {
        const meta = REACTION_META[group.content];
        const title = `${meta.label} (${group.count})`;
        const pillClass = cn(
          "inline-flex items-center rounded-full border leading-none transition-colors",
          compact ? "h-5 gap-1 px-1.5 text-[11px]" : "h-6 gap-1.5 px-2 text-[11.5px]",
          group.viewerHasReacted
            ? "border-accent/45 bg-accent-soft text-accent"
            : "border-line bg-bg text-fg-2",
          interactive &&
            (group.viewerHasReacted ? "hover:border-accent/70 hover:bg-accent-soft/80" : "hover:bg-hover hover:text-fg"),
        );

        if (!interactive || !onToggle) {
          return (
            <span key={group.content} title={title} className={pillClass}>
              <span className={compact ? "text-[11px]" : "text-[12px]"} aria-hidden>
                {meta.emoji}
              </span>
              <span className={cn("tabular-nums", group.viewerHasReacted ? "font-semibold" : "font-medium")}>
                {group.count}
              </span>
            </span>
          );
        }

        return (
          <button
            key={group.content}
            type="button"
            title={title}
            aria-label={title}
            aria-pressed={group.viewerHasReacted}
            onClick={(event) => {
              event.stopPropagation();
              onToggle(group.content, !group.viewerHasReacted);
            }}
            className={pillClass}
          >
            <span className={compact ? "text-[11px]" : "text-[12px]"} aria-hidden>
              {meta.emoji}
            </span>
            <span className={cn("tabular-nums", group.viewerHasReacted ? "font-semibold" : "font-medium")}>
              {group.count}
            </span>
          </button>
        );
      })}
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
            compact ? "h-5 w-6" : "h-6 w-7",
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
