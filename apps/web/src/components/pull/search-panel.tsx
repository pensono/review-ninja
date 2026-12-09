"use client";

import { keepPreviousData, useQuery } from "@tanstack/react-query";
import { useVirtualizer } from "@tanstack/react-virtual";
import { ChevronDown, ChevronRight, ChevronsDownUp, FileText, Settings2, X } from "lucide-react";
import { useEffect, useLayoutEffect, useMemo, useRef, useState, type ReactNode } from "react";

import { QueryInput } from "@/components/query-input";
import { showSettings } from "@/components/settings-dialog";
import { IconButton, Spinner } from "@/components/ui";
import { api, keys } from "@/lib/api";
import { mod, shortcutLabel } from "@/lib/commands";
import type { ChangedFile, PullDetail, PullRef } from "@/lib/github/types";
import { highlightSnippets, KIND_CLASSES } from "@/lib/highlight/client";
import type { LineTokens } from "@/lib/highlight/protocol";
import type { SearchFile, SearchLine, SearchQuery } from "@/lib/search";
import { basename, cn, dirname } from "@/lib/util";

import { renderCode } from "./diff-rows";
import type { RevealTarget } from "./diff-view";
import { StatusBadge } from "./file-tree";

/** A place in the repository that a search result leads to. */
export interface SearchHit extends RevealTarget {
  path: string;
}

type Row =
  | { type: "file"; key: string; file: SearchFile }
  | { type: "line"; key: string; file: SearchFile; line: SearchLine }
  | { type: "gap"; key: string };

const ROW_HEIGHT = { file: 24, line: 20, gap: 8 } as const;
const DEBOUNCE_MS = 250;

function useDebounced<T>(value: T, delay: number): T {
  const [debounced, setDebounced] = useState(value);
  useEffect(() => {
    const timer = setTimeout(() => setDebounced(value), delay);
    return () => clearTimeout(timer);
  }, [value, delay]);
  return debounced;
}

function highlight(line: SearchLine, tokens: LineTokens | undefined): ReactNode {
  return renderCode(
    line.text,
    tokens,
    KIND_CLASSES,
    line.matches.length > 0 ? [{ ranges: line.matches, className: "find-hit" }] : [],
  );
}

function groupContiguousLines(lines: readonly SearchLine[]): string[][] {
  const groups: string[][] = [];
  let current: string[] = [];
  let previous: number | null = null;
  for (const line of lines) {
    if (previous !== null && line.number > previous + 1 && current.length > 0) {
      groups.push(current);
      current = [];
    }
    current.push(line.text);
    previous = line.number;
  }
  if (current.length > 0) groups.push(current);
  return groups;
}

function plural(count: number, word: string): string {
  return `${count.toLocaleString()} ${word}${count === 1 ? "" : "s"}`;
}

/**
 * Search across every file of the repository (a pull request's head commit, or a local Cursor
 * session's checkout), docked below the file view. Results are grouped by file.
 */
export function SearchPanel({
  pullRef,
  pull,
  sessionId,
  sessionLabel,
  query,
  onQueryChange,
  focusRequest,
  context,
  changed,
  onOpen,
  onClose,
}: {
  pullRef?: PullRef;
  pull?: PullDetail;
  sessionId?: string;
  sessionLabel?: string;
  query: SearchQuery;
  onQueryChange: (query: SearchQuery) => void;
  /** Changes whenever the search field should take focus with its text selected. */
  focusRequest: number;
  /** Lines of context around each match. */
  context: number;
  /** Files changed in the current view, by path, to mark them in the results. */
  changed: ReadonlyMap<string, ChangedFile>;
  onOpen: (hit: SearchHit) => void;
  onClose: () => void;
}) {
  const input = useRef<HTMLInputElement>(null);
  const list = useRef<HTMLDivElement>(null);
  const submitted = useDebounced(query, DEBOUNCE_MS);
  const [collapsed, setCollapsed] = useState<ReadonlySet<string>>(() => new Set());
  const [active, setActive] = useState<string | null>(null);

  useLayoutEffect(() => {
    input.current?.focus();
    input.current?.select();
  }, [focusRequest]);

  const sha = pull?.headRefOid;
  const isSession = sessionId !== undefined;
  const search = useQuery({
    queryKey: isSession
      ? keys.sessionSearch(sessionId, submitted, context)
      : keys.search(pullRef!, sha!, submitted, context),
    queryFn: ({ signal }) =>
      isSession
        ? api.sessionSearch(sessionId, submitted, context, signal)
        : api.search(pullRef!, sha!, submitted, context),
    enabled: submitted.text !== "" && (isSession || (pullRef !== undefined && sha !== undefined)),
    staleTime: isSession ? 0 : Infinity,
    gcTime: 10 * 60_000,
    retry: false,
    meta: { persist: false },
    placeholderData: keepPreviousData,
  });
  const results = submitted.text === "" ? undefined : search.data;
  const [lineTokens, setLineTokens] = useState<{
    forResults: typeof results;
    byKey: Map<string, LineTokens>;
  }>(() => ({ forResults: undefined, byKey: new Map() }));

  useEffect(() => {
    if (!results || results.files.length === 0) return;
    let cancelled = false;
    void (async () => {
      const next = new Map<string, LineTokens>();
      for (const file of results.files) {
        if (cancelled) return;
        const groups = groupContiguousLines(file.lines);
        const tokens = await highlightSnippets(file.path, groups);
        if (cancelled) return;
        if (!tokens || tokens.length !== file.lines.length) continue;
        for (let i = 0; i < file.lines.length; i++) {
          if (tokens[i].length > 0) next.set(`${file.path}:${file.lines[i].number}`, tokens[i]);
        }
        setLineTokens({ forResults: results, byKey: new Map(next) });
      }
    })();
    return () => {
      cancelled = true;
    };
  }, [results]);

  const activeTokens = lineTokens.forResults === results ? lineTokens.byKey : undefined;

  const rows = useMemo(() => {
    const out: Row[] = [];
    for (const file of results?.files ?? []) {
      out.push({ type: "file", key: file.path, file });
      if (collapsed.has(file.path)) continue;
      let previous: number | null = null;
      for (const line of file.lines) {
        if (previous !== null && line.number > previous + 1) {
          out.push({ type: "gap", key: `${file.path}:gap:${line.number}` });
        }
        out.push({ type: "line", key: `${file.path}:${line.number}`, file, line });
        previous = line.number;
      }
    }
    return out;
  }, [results, collapsed]);

  // TanStack Virtual keeps its instance stable while returning fresh values each render.
  // eslint-disable-next-line react-hooks/incompatible-library
  const virtualizer = useVirtualizer({
    count: rows.length,
    getScrollElement: () => list.current,
    estimateSize: (index) => ROW_HEIGHT[rows[index].type],
    getItemKey: (index) => rows[index].key,
    overscan: 20,
  });

  const toggle = (path: string) =>
    setCollapsed((current) => {
      const next = new Set(current);
      if (next.has(path)) next.delete(path);
      else next.add(path);
      return next;
    });

  const openRow = (row: Row) => {
    if (row.type === "file") {
      toggle(row.file.path);
    } else if (row.type === "line") {
      const { line, file } = row;
      onOpen({
        path: file.path,
        line: line.number,
        find:
          line.matches.length > 0
            ? { query: submitted, start: line.offset + line.matches[0][0] }
            : undefined,
      });
    }
  };

  const activeIndex = active === null ? -1 : rows.findIndex((row) => row.key === active);

  const move = (direction: 1 | -1) => {
    let index = activeIndex;
    do {
      index += direction;
    } while (index >= 0 && index < rows.length && rows[index].type === "gap");
    if (index < 0 || index >= rows.length) return;
    setActive(rows[index].key);
    virtualizer.scrollToIndex(index);
  };

  let status: ReactNode = null;
  if (search.isError && submitted.text !== "") {
    status = <span className="truncate text-del">{search.error.message}</span>;
  } else if (search.isFetching && !results) {
    status = (
      <span className="flex items-center gap-1.5 text-fg-3">
        <Spinner size={12} /> Searching…
      </span>
    );
  } else if (results) {
    status = (
      <span className={cn("flex items-center gap-1.5 truncate", search.isFetching ? "text-fg-3" : "text-fg-2")}>
        {search.isFetching && <Spinner size={12} />}
        {results.matchCount === 0
          ? "No results"
          : `${plural(results.matchCount, "result")} in ${plural(results.files.length, "file")}`}
        {results.truncated && " (stopped at the limit)"}
      </span>
    );
  }

  return (
    <section aria-label="Search" className="flex h-full min-h-0 flex-col bg-bg">
      <div className="flex h-10 shrink-0 items-center gap-2 border-b border-line-soft px-3">
        <span className="shrink-0 text-[11px] font-semibold tracking-wide text-fg-3 uppercase">Search</span>
        <QueryInput
          inputRef={input}
          query={query}
          onChange={onQueryChange}
          label="Search in repository"
          placeholder={
            pullRef ? `Search ${pullRef.owner}/${pullRef.repo}` : `Search ${sessionLabel ?? "checkout"}`
          }
          invalid={search.isError && submitted.text !== ""}
          className="w-[420px] max-w-[50%]"
          onKeyDown={(event) => {
            if (event.key === "ArrowDown" && rows.length > 0) {
              event.preventDefault();
              list.current?.focus();
              if (activeIndex === -1) move(1);
            } else if (event.key === "Escape") {
              event.preventDefault();
              onClose();
            }
          }}
        />
        <div className="min-w-0 flex-1 text-xs">{status}</div>
        <span className="shrink-0 text-[11px] text-fg-3" title="Lines of context around each result">
          {plural(context, "line")} of context
        </span>
        <IconButton label="Search settings" onClick={() => showSettings({ tab: "search" })}>
          <Settings2 size={14} />
        </IconButton>
        <IconButton
          label="Collapse all"
          disabled={!results || results.files.length === 0}
          onClick={() => setCollapsed(new Set(results?.files.map((file) => file.path)))}
        >
          <ChevronsDownUp size={14} />
        </IconButton>
        <IconButton label={`Close search (${shortcutLabel(mod("j"))})`} onClick={onClose}>
          <X size={14} />
        </IconButton>
      </div>

      <div
        ref={list}
        role="tree"
        aria-label="Search results"
        tabIndex={-1}
        className="min-h-0 flex-1 overflow-auto outline-none"
        onKeyDown={(event) => {
          if (event.key === "ArrowDown" || event.key === "ArrowUp") {
            event.preventDefault();
            move(event.key === "ArrowDown" ? 1 : -1);
          } else if (event.key === "Enter" && activeIndex !== -1) {
            event.preventDefault();
            openRow(rows[activeIndex]);
          } else if ((event.key === "ArrowLeft" || event.key === "ArrowRight") && activeIndex !== -1) {
            const row = rows[activeIndex];
            if (row.type === "gap") return;
            const path = row.file.path;
            if ((event.key === "ArrowLeft") !== collapsed.has(path)) {
              event.preventDefault();
              toggle(path);
              setActive(path);
            }
          }
        }}
      >
        {submitted.text === "" && (
          <div className="p-4 text-xs text-fg-3">
            {pull && sha
              ? `Searches every file at ${pull.headRefName} (${sha.slice(0, 7)}).`
              : `Searches tracked and untracked files in ${sessionLabel ?? "this checkout"}.`}{" "}
            Select text and press {shortcutLabel(mod("f", true))} to search for it.
          </div>
        )}
        <div className="relative" style={{ height: virtualizer.getTotalSize() }}>
          {virtualizer.getVirtualItems().map((virtual) => {
            const row = rows[virtual.index];
            return (
              <div
                key={virtual.key}
                className="absolute left-0 w-full"
                style={{ top: virtual.start, height: virtual.size }}
              >
                {row.type === "gap" ? null : row.type === "file" ? (
                  <FileRow
                    file={row.file}
                    status={changed.get(row.file.path)}
                    divided={virtual.index > 0}
                    open={!collapsed.has(row.file.path)}
                    active={row.key === active}
                    onClick={() => {
                      setActive(row.key);
                      toggle(row.file.path);
                    }}
                  />
                ) : (
                  <LineRow
                    line={row.line}
                    tokens={activeTokens?.get(row.key)}
                    active={row.key === active}
                    onClick={() => {
                      setActive(row.key);
                      openRow(row);
                    }}
                  />
                )}
              </div>
            );
          })}
        </div>
      </div>
    </section>
  );
}

function FileRow({
  file,
  status,
  divided,
  open,
  active,
  onClick,
}: {
  file: SearchFile;
  status: ChangedFile | undefined;
  divided: boolean;
  open: boolean;
  active: boolean;
  onClick: () => void;
}) {
  const directory = dirname(file.path);
  return (
    <div
      role="treeitem"
      aria-expanded={open}
      aria-selected={active}
      aria-label={`${file.path}, ${plural(file.matchCount, "result")}`}
      className={cn(
        "flex h-full items-center gap-1.5 pr-3 pl-2 text-xs",
        divided && "border-t border-line-soft",
        active ? "bg-accent-soft" : "hover:bg-hover",
      )}
      onClick={onClick}
    >
      {open ? <ChevronDown size={13} className="shrink-0 text-fg-3" /> : <ChevronRight size={13} className="shrink-0 text-fg-3" />}
      {status ? <StatusBadge status={status.status} /> : <FileText size={12} className="shrink-0 text-fg-3" />}
      <span className="shrink-0 font-medium">{basename(file.path)}</span>
      {directory && <span className="truncate text-fg-3">{directory}</span>}
      <span className="ml-auto shrink-0 rounded-full bg-active px-1.5 text-[11px] text-fg-2 tabular-nums">
        {file.matchCount}
      </span>
    </div>
  );
}

function LineRow({
  line,
  tokens,
  active,
  onClick,
}: {
  line: SearchLine;
  tokens: LineTokens | undefined;
  active: boolean;
  onClick: () => void;
}) {
  const isMatch = line.matches.length > 0;
  return (
    <div
      role="treeitem"
      aria-selected={active}
      aria-label={`Line ${line.number}`}
      className={cn(
        "flex h-full items-center pr-3 font-mono text-xs leading-5 text-fg [font-variant-ligatures:none]",
        active ? "bg-accent-soft" : "hover:bg-hover",
      )}
      onClick={onClick}
    >
      <span className="w-[68px] shrink-0 pr-2 text-right text-[11px] text-fg-3 tabular-nums">{line.number}</span>
      <span
        className={cn("min-w-0 truncate pl-2 whitespace-pre", !isMatch && "opacity-65")}
        style={{ tabSize: 4 }}
      >
        {highlight(line, tokens)}
      </span>
    </div>
  );
}
