"use client";

import { Check, ChevronDown, ChevronRight, FileText, Folder, MessageSquare, Search } from "lucide-react";
import { useEffect, useMemo, useRef, useState, type Ref } from "react";

import type { ChangedFile, FileStatus, PullDetail } from "@/lib/github/types";
import { flattenTree, type TreeNode } from "@/lib/tree";
import { basename, cn, dirname, fuzzyScore } from "@/lib/util";

export const OVERVIEW = "::overview";

const STATUS: Record<FileStatus, { letter: string; label: string; className: string }> = {
  added: { letter: "A", label: "Added", className: "text-add" },
  removed: { letter: "D", label: "Deleted", className: "text-del" },
  modified: { letter: "M", label: "Modified", className: "text-warn" },
  changed: { letter: "M", label: "Modified", className: "text-warn" },
  renamed: { letter: "R", label: "Renamed", className: "text-accent" },
  copied: { letter: "C", label: "Copied", className: "text-accent" },
  unchanged: { letter: "·", label: "Unchanged", className: "text-fg-3" },
};

export function StatusBadge({ status }: { status: FileStatus }) {
  const { letter, label, className } = STATUS[status];
  return (
    <span
      className={cn("w-3 shrink-0 text-center font-mono text-[11px] font-semibold", className)}
      title={label}
    >
      {letter}
    </span>
  );
}

interface FileTreeProps {
  pull: PullDetail;
  tree: TreeNode[];
  selected: string;
  /** Unresolved conversation counts by file path. */
  openThreads: ReadonlyMap<string, number>;
  filterRef: Ref<HTMLInputElement>;
  onSelect: (path: string) => void;
  onToggleViewed: (file: ChangedFile) => void;
  onHover: (file: ChangedFile) => void;
}

export function FileTree({
  pull,
  tree,
  selected,
  openThreads,
  filterRef,
  onSelect,
  onToggleViewed,
  onHover,
}: FileTreeProps) {
  const [collapsed, setCollapsed] = useState<ReadonlySet<string>>(() => new Set());
  const [filter, setFilter] = useState("");
  const list = useRef<HTMLDivElement>(null);

  const viewedCount = pull.files.filter((file) => file.viewed === "VIEWED").length;
  const total = pull.files.length;

  const matches = useMemo(() => {
    const query = filter.trim();
    if (!query) return null;
    return pull.files
      .map((file) => ({ file, score: fuzzyScore(query, file.path) }))
      .filter((entry): entry is { file: ChangedFile; score: number } => entry.score !== null)
      .sort((a, b) => b.score - a.score)
      .map((entry) => entry.file);
  }, [filter, pull.files]);

  const rows = useMemo(() => flattenTree(tree, collapsed), [tree, collapsed]);

  // Keep the selected file in view when navigating by keyboard.
  useEffect(() => {
    list.current
      ?.querySelector<HTMLElement>('[data-selected="true"]')
      ?.scrollIntoView({ block: "nearest" });
  }, [selected]);

  const toggleDir = (path: string) =>
    setCollapsed((current) => {
      const next = new Set(current);
      if (!next.delete(path)) next.add(path);
      return next;
    });

  const fileRow = (file: ChangedFile, depth: number, label: string, detail?: string) => {
    const isViewed = file.viewed === "VIEWED";
    const threads = openThreads.get(file.path) ?? 0;
    return (
      <div
        key={file.path}
        role="treeitem"
        aria-selected={selected === file.path}
        data-selected={selected === file.path}
        onClick={() => onSelect(file.path)}
        onMouseEnter={() => onHover(file)}
        style={{ paddingLeft: 8 + depth * 14 }}
        className={cn(
          "group flex h-[26px] items-center gap-1.5 rounded-md pr-1.5",
          selected === file.path ? "bg-accent-soft" : "hover:bg-hover",
        )}
      >
        <StatusBadge status={file.status} />
        <span className={cn("truncate", isViewed && selected !== file.path && "text-fg-3")}>{label}</span>
        {detail && <span className="truncate text-[11px] text-fg-3">{detail}</span>}
        <span className="ml-auto flex shrink-0 items-center gap-1.5">
          {threads > 0 && (
            <span className="flex items-center gap-0.5 text-[11px] text-fg-2" title={`${threads} open conversations`}>
              <MessageSquare size={11} />
              {threads}
            </span>
          )}
          {file.viewed === "DISMISSED" && (
            <span className="size-1.5 rounded-full bg-warn" title="Changed since you viewed it" />
          )}
          <button
            type="button"
            aria-label={isViewed ? "Mark as not viewed" : "Mark as viewed"}
            title={isViewed ? "Viewed" : "Mark as viewed"}
            onClick={(event) => {
              event.stopPropagation();
              onToggleViewed(file);
            }}
            className={cn(
              "flex size-4 items-center justify-center rounded border",
              isViewed
                ? "border-transparent bg-accent text-accent-fg"
                : "border-line text-transparent opacity-0 group-hover:opacity-100 hover:border-fg-3",
            )}
          >
            <Check size={11} strokeWidth={3} />
          </button>
        </span>
      </div>
    );
  };

  return (
    <div className="flex h-full min-h-0 flex-col bg-panel">
      <div className="flex flex-col gap-2 border-b border-line-soft p-2">
        <label className="flex h-7 items-center gap-1.5 rounded-md border border-line bg-bg px-2 focus-within:border-accent">
          <Search size={13} className="shrink-0 text-fg-3" />
          <input
            ref={filterRef}
            value={filter}
            onChange={(event) => setFilter(event.target.value)}
            onKeyDown={(event) => {
              if (event.key === "Escape") {
                setFilter("");
                event.currentTarget.blur();
              } else if (event.key === "Enter" && matches?.[0]) {
                onSelect(matches[0].path);
                setFilter("");
                event.currentTarget.blur();
              }
            }}
            placeholder="Filter files"
            className="selectable min-w-0 flex-1 bg-transparent outline-none placeholder:text-fg-3"
          />
        </label>
        <div className="flex items-center gap-2 px-0.5 text-[11px] text-fg-2">
          <div className="h-1 flex-1 overflow-hidden rounded-full bg-active">
            <div
              className="h-full rounded-full bg-accent transition-[width]"
              style={{ width: total ? `${(viewedCount / total) * 100}%` : 0 }}
            />
          </div>
          <span className="tabular-nums">
            {viewedCount}/{total} viewed
          </span>
        </div>
      </div>

      <div ref={list} role="tree" className="min-h-0 flex-1 overflow-y-auto p-1.5">
        {!matches && (
          <div
            role="treeitem"
            aria-selected={selected === OVERVIEW}
            data-selected={selected === OVERVIEW}
            onClick={() => onSelect(OVERVIEW)}
            className={cn(
              "mb-1 flex h-[26px] items-center gap-1.5 rounded-md px-2",
              selected === OVERVIEW ? "bg-accent-soft" : "hover:bg-hover",
            )}
          >
            <FileText size={13} className="shrink-0 text-fg-2" />
            <span className="truncate">Overview</span>
          </div>
        )}

        {matches
          ? matches.map((file) => fileRow(file, 0, basename(file.path), dirname(file.path)))
          : rows.map(({ node, depth }) =>
              node.type === "dir" ? (
                <div
                  key={`dir:${node.path}`}
                  role="treeitem"
                  aria-expanded={!collapsed.has(node.path)}
                  aria-selected={false}
                  onClick={() => toggleDir(node.path)}
                  style={{ paddingLeft: 4 + depth * 14 }}
                  className="flex h-[26px] items-center gap-1 rounded-md pr-1.5 text-fg-2 hover:bg-hover"
                >
                  {collapsed.has(node.path) ? (
                    <ChevronRight size={13} className="shrink-0 text-fg-3" />
                  ) : (
                    <ChevronDown size={13} className="shrink-0 text-fg-3" />
                  )}
                  <Folder size={13} className="shrink-0 text-fg-3" />
                  <span className="truncate">{node.name}</span>
                </div>
              ) : (
                fileRow(node.file, depth, node.name)
              ),
            )}

        {matches?.length === 0 && <div className="px-2 py-3 text-fg-3">No files match</div>}
        {pull.filesTruncated && (
          <div className="px-2 py-3 text-[11px] text-fg-3">
            Showing the first {total} of {pull.changedFiles} files. GitHub does not list more.
          </div>
        )}
      </div>
    </div>
  );
}
