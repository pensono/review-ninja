"use client";

import { CaseSensitive, Regex, WholeWord } from "lucide-react";
import type { KeyboardEvent, Ref } from "react";

import type { SearchQuery } from "@/lib/search";
import { cn } from "@/lib/util";

export const EMPTY_QUERY: SearchQuery = { text: "", matchCase: false, wholeWord: false, regex: false };

const TOGGLES = [
  { option: "matchCase", label: "Match case", Icon: CaseSensitive },
  { option: "wholeWord", label: "Match whole word", Icon: WholeWord },
  { option: "regex", label: "Use regular expression", Icon: Regex },
] as const;

/** A text field for a search, with toggles for case, whole words and regular expressions. */
export function QueryInput({
  query,
  onChange,
  inputRef,
  label,
  placeholder,
  invalid,
  className,
  onKeyDown,
}: {
  query: SearchQuery;
  onChange: (query: SearchQuery) => void;
  inputRef?: Ref<HTMLInputElement>;
  label: string;
  placeholder: string;
  invalid?: boolean;
  className?: string;
  onKeyDown?: (event: KeyboardEvent<HTMLInputElement>) => void;
}) {
  return (
    <div
      className={cn(
        "flex h-7 min-w-0 items-center rounded-md border bg-bg pr-0.5 focus-within:border-accent",
        invalid ? "border-del" : "border-line",
        className,
      )}
    >
      <input
        ref={inputRef}
        aria-label={label}
        placeholder={placeholder}
        spellCheck={false}
        autoComplete="off"
        value={query.text}
        onChange={(event) => onChange({ ...query, text: event.target.value })}
        onKeyDown={onKeyDown}
        className="selectable h-full min-w-0 flex-1 bg-transparent px-2 font-mono text-xs outline-none placeholder:font-sans placeholder:text-fg-3"
      />
      {TOGGLES.map(({ option, label: toggleLabel, Icon }) => (
        <button
          key={option}
          type="button"
          aria-label={toggleLabel}
          title={toggleLabel}
          aria-pressed={query[option]}
          onClick={() => onChange({ ...query, [option]: !query[option] })}
          className={cn(
            "flex size-6 shrink-0 items-center justify-center rounded text-fg-3 hover:bg-hover hover:text-fg",
            query[option] && "bg-accent-soft text-accent hover:bg-accent-soft hover:text-accent",
          )}
        >
          <Icon size={15} />
        </button>
      ))}
    </div>
  );
}
