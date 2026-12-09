"use client";

import { ArrowDown, ArrowUp, X } from "lucide-react";
import { useLayoutEffect, useRef } from "react";

import { QueryInput } from "@/components/query-input";
import { IconButton } from "@/components/ui";
import type { SearchQuery } from "@/lib/search";

/** Find within the open file, floating over the top right of the code. */
export function FindBar({
  query,
  onChange,
  current,
  total,
  error,
  focusRequest,
  onStep,
  onClose,
}: {
  query: SearchQuery;
  onChange: (query: SearchQuery) => void;
  /** Index of the current match, or -1. */
  current: number;
  total: number;
  error: string | null;
  /** Changes whenever the field should take focus with its text selected. Zero means never yet. */
  focusRequest: number;
  onStep: (direction: 1 | -1) => void;
  onClose: () => void;
}) {
  const input = useRef<HTMLInputElement>(null);

  // Opened by revealing a search result (request 0), the bar leaves focus where it is.
  useLayoutEffect(() => {
    if (focusRequest === 0) return;
    input.current?.focus();
    input.current?.select();
  }, [focusRequest]);

  let status = "";
  if (error) status = "Invalid pattern";
  else if (query.text !== "") status = total === 0 ? "No results" : `${current + 1} of ${total}`;

  return (
    <div
      role="search"
      aria-label="Find in file"
      className="absolute top-2 right-5 z-20 flex items-center gap-1 rounded-lg border border-line bg-raised p-1 font-sans shadow-popover"
    >
      <QueryInput
        inputRef={input}
        query={query}
        onChange={onChange}
        label="Find in file"
        placeholder="Find"
        invalid={error !== null}
        className="w-64"
        onKeyDown={(event) => {
          if (event.key === "Enter") {
            event.preventDefault();
            onStep(event.shiftKey ? -1 : 1);
          } else if (event.key === "Escape") {
            event.preventDefault();
            onClose();
          }
        }}
      />
      <span
        className="min-w-[68px] px-1 text-center text-[11px] text-fg-2 tabular-nums"
        title={error ?? undefined}
        aria-live="polite"
      >
        {status}
      </span>
      <IconButton label="Previous match (⇧↵)" className="size-6" disabled={total === 0} onClick={() => onStep(-1)}>
        <ArrowUp size={14} />
      </IconButton>
      <IconButton label="Next match (↵)" className="size-6" disabled={total === 0} onClick={() => onStep(1)}>
        <ArrowDown size={14} />
      </IconButton>
      <IconButton label="Close (esc)" className="size-6" onClick={onClose}>
        <X size={14} />
      </IconButton>
    </div>
  );
}
