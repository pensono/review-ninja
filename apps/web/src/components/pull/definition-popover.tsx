"use client";

import { useEffect, useRef, useState } from "react";

import type { DefinitionKind, DefinitionTarget } from "@/lib/definition";
import { basename, cn, dirname } from "@/lib/util";

export interface DefinitionPickerState {
  symbol: string;
  targets: DefinitionTarget[];
  anchor: { left: number; bottom: number; top: number };
}

const KIND_BADGE: Record<DefinitionKind, { letter: string; className: string }> = {
  type: { letter: "T", className: "bg-purple-500/15 text-purple-600 dark:text-purple-400" },
  function: { letter: "F", className: "bg-blue-500/15 text-blue-600 dark:text-blue-400" },
  method: { letter: "M", className: "bg-indigo-500/15 text-indigo-600 dark:text-indigo-400" },
  property: { letter: "P", className: "bg-teal-500/15 text-teal-600 dark:text-teal-400" },
  constant: { letter: "C", className: "bg-amber-500/15 text-amber-600 dark:text-amber-400" },
  variable: { letter: "V", className: "bg-emerald-500/15 text-emerald-600 dark:text-emerald-400" },
  enumCase: { letter: "E", className: "bg-pink-500/15 text-pink-600 dark:text-pink-400" },
  module: { letter: "D", className: "bg-fg-3/15 text-fg-2" },
};

const POPOVER_WIDTH = 440;
const POPOVER_MAX_HEIGHT = 320;

/** Floating picker shown when Cmd/Ctrl-clicking a symbol matches multiple definitions. */
export function DefinitionPopover({
  picker,
  onSelect,
  onClose,
}: {
  picker: DefinitionPickerState;
  onSelect: (target: DefinitionTarget) => void;
  onClose: () => void;
}) {
  const [selection, setSelection] = useState<{ forPicker: DefinitionPickerState; index: number }>({
    forPicker: picker,
    index: 0,
  });
  const selected = selection.forPicker === picker ? selection.index : 0;
  const panelRef = useRef<HTMLDivElement>(null);

  useEffect(() => {
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.key === "Escape") {
        event.preventDefault();
        onClose();
      } else if (event.key === "ArrowDown") {
        event.preventDefault();
        setSelection((prev) => ({
          forPicker: picker,
          index: Math.min(picker.targets.length - 1, (prev.forPicker === picker ? prev.index : 0) + 1),
        }));
      } else if (event.key === "ArrowUp") {
        event.preventDefault();
        setSelection((prev) => ({
          forPicker: picker,
          index: Math.max(0, (prev.forPicker === picker ? prev.index : 0) - 1),
        }));
      } else if (event.key === "Enter") {
        event.preventDefault();
        const target = picker.targets[selected];
        if (target) onSelect(target);
      }
    };
    const onPointerDown = (event: MouseEvent) => {
      if (panelRef.current && !panelRef.current.contains(event.target as Node)) {
        onClose();
      }
    };
    window.addEventListener("keydown", onKeyDown, true);
    window.addEventListener("mousedown", onPointerDown, true);
    return () => {
      window.removeEventListener("keydown", onKeyDown, true);
      window.removeEventListener("mousedown", onPointerDown, true);
    };
  }, [picker, selected, onSelect, onClose]);

  const vw = typeof window !== "undefined" ? window.innerWidth : 1200;
  const vh = typeof window !== "undefined" ? window.innerHeight : 800;
  const left = Math.max(12, Math.min(picker.anchor.left, vw - POPOVER_WIDTH - 12));
  const fitsBelow = picker.anchor.bottom + 8 + POPOVER_MAX_HEIGHT < vh;
  const top = fitsBelow
    ? picker.anchor.bottom + 6
    : Math.max(12, picker.anchor.top - POPOVER_MAX_HEIGHT - 6);

  return (
    <div
      ref={panelRef}
      role="dialog"
      aria-label={`Definitions of ${picker.symbol}`}
      className="fixed z-50 flex flex-col overflow-hidden rounded-lg border border-line bg-panel shadow-xl"
      style={{ left, top, width: POPOVER_WIDTH, maxHeight: POPOVER_MAX_HEIGHT }}
    >
      <div className="flex items-center gap-1.5 border-b border-line px-3 py-1.5 text-xs">
        <span className="text-fg-2">Definitions of</span>
        <span className="truncate font-mono font-semibold text-fg">{picker.symbol}</span>
        <span className="ml-auto font-mono text-[11px] text-fg-3">{picker.targets.length}</span>
      </div>
      <div className="overflow-y-auto py-1">
        {picker.targets.map((target, index) => {
          const badge = KIND_BADGE[target.kind];
          const dir = dirname(target.path);
          const file = basename(target.path);
          const isSelected = index === selected;
          return (
            <button
              key={`${target.path}:${target.line}:${target.column}`}
              type="button"
              className={cn(
                "flex w-full flex-col gap-0.5 px-2.5 py-1.5 text-left transition-colors",
                isSelected ? "bg-accent/15" : "hover:bg-fg/5",
              )}
              onMouseEnter={() => setSelection({ forPicker: picker, index })}
              onClick={() => onSelect(target)}
            >
              <div className="flex items-center gap-1.5 font-mono text-xs">
                <span
                  className={cn(
                    "inline-flex size-4 shrink-0 items-center justify-center rounded text-[10px] font-bold",
                    badge.className,
                  )}
                >
                  {badge.letter}
                </span>
                <span className="shrink-0 font-semibold text-fg">{file}</span>
                <span className="shrink-0 text-fg-2">:{target.line}</span>
                {dir && <span className="min-w-0 truncate text-[11px] text-fg-3">{dir}</span>}
              </div>
              <div className="truncate font-mono text-[11px] text-fg-2">{target.preview}</div>
            </button>
          );
        })}
      </div>
    </div>
  );
}
