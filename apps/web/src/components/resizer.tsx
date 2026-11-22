"use client";

import { useRef } from "react";

import { cn } from "@/lib/util";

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
  const vertical = pane === "left";
  const position = (event: React.PointerEvent) => (vertical ? event.clientX : -event.clientY);

  return (
    <div
      role="separator"
      aria-orientation={vertical ? "vertical" : "horizontal"}
      className={cn(
        "group relative z-10 shrink-0 bg-line",
        vertical ? "w-px cursor-col-resize" : "h-px cursor-row-resize",
      )}
      onPointerDown={(event) => {
        event.preventDefault();
        event.currentTarget.setPointerCapture(event.pointerId);
        drag.current = { start: position(event), startWidth: width };
      }}
      onPointerMove={(event) => {
        if (!drag.current) return;
        const next = drag.current.startWidth + position(event) - drag.current.start;
        onResize(Math.min(max, Math.max(min, next)));
      }}
      onPointerUp={() => {
        drag.current = null;
      }}
      onPointerCancel={() => {
        drag.current = null;
      }}
    >
      {/* A wider invisible strip makes the one-pixel line easy to grab. */}
      <div
        className={cn(
          "absolute group-hover:bg-accent-soft group-active:bg-accent-soft",
          vertical ? "inset-y-0 -left-[3px] w-[7px]" : "inset-x-0 -top-[3px] h-[7px]",
        )}
      />
    </div>
  );
}
