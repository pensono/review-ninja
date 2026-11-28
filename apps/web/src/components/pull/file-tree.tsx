"use client";

import {
  Beaker,
  Check,
  ChevronDown,
  ChevronRight,
  File,
  FileCode,
  FileCog,
  FileImage,
  FileText,
  Folder,
  MessageSquare,
  Palette,
  Search,
  type LucideIcon,
} from "lucide-react";
import { useEffect, useMemo, useRef, useState, type ReactNode, type Ref } from "react";

import { SlowSwap } from "@/components/ui";
import { fileKind, type FileKind } from "@/lib/file-kind";
import type { ChangedFile, FileStatus } from "@/lib/github/types";
import { flattenTree, type TreeNode } from "@/lib/tree";
import { basename, cn, dirname, fuzzyScore } from "@/lib/util";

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

const KIND: Record<FileKind, { icon: LucideIcon; label: string; className: string }> = {
  test: { icon: Beaker, label: "Test", className: "text-kind-test" },
  source: { icon: FileCode, label: "Source", className: "text-kind-source" },
  style: { icon: Palette, label: "Style", className: "text-kind-style" },
  docs: { icon: FileText, label: "Docs", className: "text-kind-docs" },
  config: { icon: FileCog, label: "Config", className: "text-fg-2" },
  asset: { icon: FileImage, label: "Asset", className: "text-kind-asset" },
  other: { icon: File, label: "File", className: "text-fg-3" },
};

export function FileIcon({ path }: { path: string }) {
  const { icon: Icon, label, className } = KIND[fileKind(path)];
  return <Icon size={13} aria-label={label} className={cn("shrink-0", className)} />;
}

/** What marking a file done is called: viewing it on GitHub, staging it in a checkout. */
export interface TreeWords {
  done: string;
  mark: string;
  unmark: string;
  changedSince: string;
}

const VIEWED_WORDS: TreeWords = {
  done: "Viewed",
  mark: "Mark as viewed",
  unmark: "Mark as not viewed",
  changedSince: "Changed since you viewed it",
};

interface FileTreeProps {
  files: ChangedFile[];
  words?: TreeWords;
  /** Says why the list is incomplete, if it is. */
  note: string | null;
  /** Shown above the filter. */
  header: ReactNode;
  tree: TreeNode[];
  selected: string;
  /** Unresolved conversation counts by file path. */
  openThreads: ReadonlyMap<string, number>;
  filterRef: Ref<HTMLInputElement>;
  onSelect: (path: string) => void;
  onToggleViewed: (file: ChangedFile) => void;
  /** Whether marking a file done is slow to arrive, which turns its checkmark into a spinner. */
  isSlow?: (file: ChangedFile) => boolean;
  onHover: (file: ChangedFile) => void;
}

export function FileTree({
  files,
  words = VIEWED_WORDS,
  note,
  header,
  tree,
  selected,
  openThreads,
  filterRef,
  onSelect,
  onToggleViewed,
  isSlow,
  onHover,
}: FileTreeProps) {
  const [collapsed, setCollapsed] = useState<ReadonlySet<string>>(() => new Set());
  const [filter, setFilter] = useState("");
  const list = useRef<HTMLDivElement>(null);

  const viewedCount = files.filter((file) => file.viewed === "VIEWED").length;
  const total = files.length;

  const matches = useMemo(() => {
    const query = filter.trim();
    if (!query) return null;
    return files
      .map((file) => ({ file, score: fuzzyScore(query, file.path) }))
      .filter((entry): entry is { file: ChangedFile; score: number } => entry.score !== null)
      .sort((a, b) => b.score - a.score)
      .map((entry) => entry.file);
  }, [filter, files]);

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
    const slow = isSlow?.(file) ?? false;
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
        <FileIcon path={file.path} />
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
            <span className="size-1.5 rounded-full bg-warn" title={words.changedSince} />
          )}
          <button
            type="button"
            aria-label={isViewed ? words.unmark : words.mark}
            title={isViewed ? words.done : words.mark}
            onClick={(event) => {
              event.stopPropagation();
              onToggleViewed(file);
            }}
            className={cn(
              "flex size-4 items-center justify-center rounded border",
              slow
                ? "border-transparent text-fg-3"
                : isViewed
                  ? "border-transparent bg-accent text-accent-fg"
                  : "border-line text-transparent opacity-0 group-hover:opacity-100 hover:border-fg-3",
            )}
          >
            <SlowSwap slow={slow} size={12}>
              <Check size={11} strokeWidth={3} />
            </SlowSwap>
          </button>
          <StatusBadge status={file.status} />
        </span>
      </div>
    );
  };

  return (
    <div className="flex h-full min-h-0 flex-col bg-panel">
      <div className="flex flex-col gap-2 border-b border-line-soft p-2">
        {header}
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
            {viewedCount}/{total} {words.done.toLowerCase()}
          </span>
        </div>
      </div>

      <div ref={list} role="tree" className="min-h-0 flex-1 overflow-y-auto p-1.5">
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
        {note && <div className="px-2 py-3 text-[11px] text-fg-3">{note}</div>}
      </div>
    </div>
  );
}
