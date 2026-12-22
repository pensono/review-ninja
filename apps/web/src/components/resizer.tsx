"use client";

import { useCallback, useEffect, useRef, useState } from "react";

import { cn } from "@/lib/util";

const RESIZER_HOVER_DELAY_MS = 200;
const HIT_REACH_PX = 3;

interface ResizerProps {
  /** Current size of the pane being resized. */
  width: number;
  min: number;
  max: number;
  onResize: (width: number) => void;
  /**
   * `left`: a vertical divider for the pane on its left (the default).
   * `below`: a horizontal divider for the pane underneath it, which grows as it is dragged up.
   */
  pane?: "left" | "below";
}

/** A draggable divider. Double-click is left to the caller. */
export function Resizer({ width, min, max, onResize, pane = "left" }: ResizerProps) {
  const drag = useRef<{ start: number; startWidth: number } | null>(null);
  const hoverTimer = useRef<ReturnType<typeof setTimeout> | null>(null);
  const [dragging, setDragging] = useState(false);
  const [hovered, setHovered] = useState(false);
  const vertical = pane === "left";
  const position = (event: React.PointerEvent) => (vertical ? event.clientX : -event.clientY);
  const clearHoverTimer = useCallback(() => {
    if (hoverTimer.current !== null) {
      clearTimeout(hoverTimer.current);
      hoverTimer.current = null;
    }
  }, []);
  useEffect(() => clearHoverTimer, [clearHoverTimer]);
  const active = dragging || hovered;

  return (
    <div
      role="separator"
      aria-orientation={vertical ? "vertical" : "horizontal"}
      className={cn(
        "relative z-10 shrink-0",
        active ? "bg-drag" : "bg-line",
        vertical ? cn("w-px", active && "cursor-col-resize") : cn("h-px", active && "cursor-row-resize"),
      )}
      onPointerEnter={(event) => {
        if (event.pointerType === "touch" || drag.current) return;
        clearHoverTimer();
        hoverTimer.current = setTimeout(() => {
          hoverTimer.current = null;
          setHovered(true);
        }, RESIZER_HOVER_DELAY_MS);
      }}
      onPointerLeave={() => {
        clearHoverTimer();
        if (!drag.current) setHovered(false);
      }}
      onPointerDown={(event) => {
        event.preventDefault();
        clearHoverTimer();
        event.currentTarget.setPointerCapture(event.pointerId);
        drag.current = { start: position(event), startWidth: width };
        setDragging(true);
      }}
      onPointerMove={(event) => {
        if (!drag.current) return;
        const next = drag.current.startWidth + position(event) - drag.current.start;
        onResize(Math.min(max, Math.max(min, next)));
      }}
      onPointerUp={(event) => {
        drag.current = null;
        setDragging(false);
        const rect = event.currentTarget.getBoundingClientRect();
        const inside =
          event.pointerType !== "touch" &&
          event.clientX >= rect.left - (vertical ? HIT_REACH_PX : 0) &&
          event.clientX <= rect.right + (vertical ? HIT_REACH_PX : 0) &&
          event.clientY >= rect.top - (vertical ? 0 : HIT_REACH_PX) &&
          event.clientY <= rect.bottom + (vertical ? 0 : HIT_REACH_PX);
        setHovered(inside);
      }}
      onPointerCancel={() => {
        clearHoverTimer();
        drag.current = null;
        setDragging(false);
        setHovered(false);
      }}
    >
      {/* A wider invisible strip makes the one-pixel line easy to grab. */}
      <div className={cn("absolute", vertical ? "inset-y-0 -left-[3px] w-[7px]" : "inset-x-0 -top-[3px] h-[7px]")} />
    </div>
  );
}
