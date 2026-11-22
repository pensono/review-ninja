"use client";

import { useRef } from "react";

interface ResizerProps {
  /** Current width of the pane on the handle's left. */
  width: number;
  min: number;
  max: number;
  onResize: (width: number) => void;
}

/** A draggable divider for the pane to its left. Double-click is left to the caller. */
export function Resizer({ width, min, max, onResize }: ResizerProps) {
  const drag = useRef<{ startX: number; startWidth: number } | null>(null);

  return (
    <div
      role="separator"
      aria-orientation="vertical"
      className="group relative z-10 w-px shrink-0 cursor-col-resize bg-line"
      onPointerDown={(event) => {
        event.preventDefault();
        event.currentTarget.setPointerCapture(event.pointerId);
        drag.current = { startX: event.clientX, startWidth: width };
      }}
      onPointerMove={(event) => {
        if (!drag.current) return;
        const next = drag.current.startWidth + event.clientX - drag.current.startX;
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
      <div className="absolute inset-y-0 -left-[3px] w-[7px] group-hover:bg-accent-soft group-active:bg-accent-soft" />
    </div>
  );
}
