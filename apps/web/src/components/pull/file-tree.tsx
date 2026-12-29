"use client";

import {
  Beaker,
  Check,
  ChevronDown,
  ChevronRight,
  Copy,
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

import { Badge, SlowSwap, Spinner } from "@/components/ui";
import { fileKind, type FileKind } from "@/lib/file-kind";
import type { ChangedFile, FileStatus } from "@/lib/github/types";
import type { LocalChangeKind } from "@/lib/sessions";
import { showToast } from "@/lib/toast";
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

export function FileIcon({ path, muted = false }: { path: string; muted?: boolean }) {
  const { icon: Icon, label, className } = KIND[fileKind(path)];
  return <Icon size={13} aria-label={label} className={cn("shrink-0", className, muted && "opacity-55")} />;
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

interface FolderMenuState {
  path: string;
  unchanged: boolean;
  x: number;
  y: number;
}

function LocalBadge({ kind }: { kind: LocalChangeKind }) {
  const isUncommitted = kind === "uncommitted";
  return (
    <Badge
      tone={isUncommitted ? "warn" : "accent"}
      title={isUncommitted ? "Uncommitted local changes (not pushed)" : "In a local commit not yet pushed"}
    >
      {isUncommitted ? "Local" : "Unpushed"}
    </Badge>
  );
}

function localChangeInNode(
  node: TreeNode,
  localChanges: ReadonlyMap<string, LocalChangeKind> | undefined,
): LocalChangeKind | null {
  if (!localChanges || localChanges.size === 0) return null;
  if (node.type === "file") return localChanges.get(node.file.path) ?? null;
  let found: LocalChangeKind | null = null;
  for (const child of node.children) {
    const kind = localChangeInNode(child, localChanges);
    if (kind === "uncommitted") return "uncommitted";
    if (kind === "unpushed") found = "unpushed";
  }
  return found;
}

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
  /** Files that have uncommitted or unpushed local changes in an attached checkout. */
  localChanges?: ReadonlyMap<string, LocalChangeKind>;
  filterRef: Ref<HTMLInputElement>;
  onSelect: (path: string) => void;
  onToggleViewed: (file: ChangedFile) => void;
  /** Whether marking a file done is slow to arrive, which turns its checkmark into a spinner. */
  isSlow?: (file: ChangedFile) => boolean;
  onHover: (file: ChangedFile) => void;
  /** Folders where "Show Unchanged Files" is currently enabled. */
  unchangedDirs?: ReadonlySet<string>;
  /** Folders currently fetching their unchanged entries. */
  loadingDirs?: ReadonlySet<string>;
  onToggleUnchangedDir?: (path: string) => void;
  onExpandUnchangedDir?: (path: string) => void;
}

export function FileTree({
  files,
  words = VIEWED_WORDS,
  note,
  header,
  tree,
  selected,
  openThreads,
  localChanges,
  filterRef,
  onSelect,
  onToggleViewed,
  isSlow,
  onHover,
  unchangedDirs,
  loadingDirs,
  onToggleUnchangedDir,
  onExpandUnchangedDir,
}: FileTreeProps) {
  const [collapsed, setCollapsed] = useState<ReadonlySet<string>>(() => new Set());
  const [expandedUnchanged, setExpandedUnchanged] = useState<ReadonlySet<string>>(() => new Set());
  const [folderMenu, setFolderMenu] = useState<FolderMenuState | null>(null);
  const [filter, setFilter] = useState("");
  const list = useRef<HTMLDivElement>(null);
  const menuRef = useRef<HTMLDivElement>(null);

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

  const rows = useMemo(
    () => flattenTree(tree, collapsed, 0, [], expandedUnchanged),
    [tree, collapsed, expandedUnchanged],
  );

  // Keep the selected file in view when navigating by keyboard.
  useEffect(() => {
    list.current
      ?.querySelector<HTMLElement>('[data-selected="true"]')
      ?.scrollIntoView({ block: "nearest" });
  }, [selected]);

  // Close the folder context menu on outside click, Escape, or scroll.
  useEffect(() => {
    if (!folderMenu) return;
    const onPointerDown = (event: PointerEvent) => {
      if (menuRef.current && !menuRef.current.contains(event.target as Node)) {
        setFolderMenu(null);
      }
    };
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.key === "Escape") setFolderMenu(null);
    };
    const onScroll = () => setFolderMenu(null);
    window.addEventListener("pointerdown", onPointerDown, true);
    window.addEventListener("keydown", onKeyDown);
    window.addEventListener("scroll", onScroll, true);
    return () => {
      window.removeEventListener("pointerdown", onPointerDown, true);
      window.removeEventListener("keydown", onKeyDown);
      window.removeEventListener("scroll", onScroll, true);
    };
  }, [folderMenu]);

  const toggleDir = (path: string, unchanged: boolean) => {
    if (unchanged) {
      setExpandedUnchanged((current) => {
        const next = new Set(current);
        if (!next.delete(path)) {
          next.add(path);
          onExpandUnchangedDir?.(path);
        }
        return next;
      });
    } else {
      setCollapsed((current) => {
        const next = new Set(current);
        if (!next.delete(path)) next.add(path);
        return next;
      });
    }
  };

  const handleToggleUnchanged = (path: string) => {
    const currentlyShowing = unchangedDirs?.has(path) ?? false;
    if (!currentlyShowing) {
      setCollapsed((current) => {
        if (!current.has(path)) return current;
        const next = new Set(current);
        next.delete(path);
        return next;
      });
    } else {
      const prefix = `${path}/`;
      setExpandedUnchanged((current) => {
        const next = new Set([...current].filter((candidate) => !candidate.startsWith(prefix)));
        return next.size === current.size ? current : next;
      });
    }
    onToggleUnchangedDir?.(path);
    setFolderMenu(null);
  };

  const fileRow = (file: ChangedFile, depth: number, label: string, detail?: string) => {
    const isUnchanged = file.status === "unchanged";
    const isViewed = !isUnchanged && file.viewed === "VIEWED";
    const slow = !isUnchanged && (isSlow?.(file) ?? false);
    const threads = openThreads.get(file.path) ?? 0;
    const localKind = isUnchanged ? undefined : localChanges?.get(file.path);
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
        <FileIcon path={file.path} muted={isUnchanged} />
        <span
          className={cn(
            "truncate",
            isUnchanged && selected !== file.path && "text-fg-2",
            isViewed && selected !== file.path && "text-fg-3",
          )}
        >
          {label}
        </span>
        {detail && <span className="truncate text-[11px] text-fg-3">{detail}</span>}
        <span className="ml-auto flex shrink-0 items-center gap-1.5">
          {localKind && <LocalBadge kind={localKind} />}
          {threads > 0 && (
            <span
              className="flex items-center gap-0.5 text-[11px] tabular-nums text-fg-2"
              title={`${threads} unresolved ${threads === 1 ? "comment" : "comments"}`}
              aria-label={`${threads} unresolved ${threads === 1 ? "comment" : "comments"}`}
            >
              <MessageSquare size={10} aria-hidden />
              {threads}
            </span>
          )}
          {!isUnchanged && file.viewed === "DISMISSED" && (
            <span className="size-1.5 rounded-full bg-warn" title={words.changedSince} />
          )}
          {!isUnchanged && (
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
          )}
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
          : rows.map(({ node, depth }) => {
              if (node.type === "file") return fileRow(node.file, depth, node.name);
              const isUnchanged = node.unchanged === true;
              const isExpanded = isUnchanged ? expandedUnchanged.has(node.path) : !collapsed.has(node.path);
              const isLoading = loadingDirs?.has(node.path) ?? false;
              return (
                <div
                  key={`dir:${node.path}`}
                  role="treeitem"
                  aria-expanded={isExpanded}
                  aria-selected={false}
                  onClick={() => toggleDir(node.path, isUnchanged)}
                  onContextMenu={(event) => {
                    event.preventDefault();
                    setFolderMenu({
                      path: node.path,
                      unchanged: isUnchanged,
                      x: event.clientX,
                      y: event.clientY,
                    });
                  }}
                  style={{ paddingLeft: 4 + depth * 14 }}
                  className={cn(
                    "flex h-[26px] items-center gap-1 rounded-md pr-1.5 hover:bg-hover",
                    isUnchanged ? "text-fg-3" : "text-fg-2",
                  )}
                >
                  {isExpanded ? (
                    <ChevronDown size={13} className="shrink-0 text-fg-3" />
                  ) : (
                    <ChevronRight size={13} className="shrink-0 text-fg-3" />
                  )}
                  <Folder size={13} className={cn("shrink-0 text-fg-3", isUnchanged && "opacity-65")} />
                  <span className="truncate">{node.name}</span>
                  {!isExpanded &&
                    (() => {
                      const folderLocal = localChangeInNode(node, localChanges);
                      if (!folderLocal) return null;
                      return (
                        <span
                          className={cn(
                            "ml-auto size-1.5 shrink-0 rounded-full",
                            folderLocal === "uncommitted" ? "bg-warn" : "bg-accent",
                          )}
                          title={
                            folderLocal === "uncommitted"
                              ? "Contains uncommitted local changes (not pushed)"
                              : "Contains unpushed local commits"
                          }
                        />
                      );
                    })()}
                  {isLoading && <Spinner size={11} className="ml-auto shrink-0 text-fg-3" />}
                </div>
              );
            })}

        {matches?.length === 0 && <div className="px-2 py-3 text-fg-3">No files match</div>}
        {note && <div className="px-2 py-3 text-[11px] text-fg-3">{note}</div>}
      </div>

      {folderMenu && (
        <div
          ref={menuRef}
          role="menu"
          style={{
            left: Math.min(folderMenu.x, window.innerWidth - 216),
            top: Math.min(folderMenu.y, window.innerHeight - 96),
          }}
          className="fixed z-50 min-w-[200px] rounded-lg border border-line bg-raised p-1 shadow-[var(--shadow)]"
        >
          {!folderMenu.unchanged && onToggleUnchangedDir && (
            <>
              <button
                type="button"
                role="menuitemcheckbox"
                aria-checked={unchangedDirs?.has(folderMenu.path) ?? false}
                onClick={() => handleToggleUnchanged(folderMenu.path)}
                className="flex w-full items-center gap-2 rounded-md px-2 py-1.5 text-left text-[12px] text-fg hover:bg-hover"
              >
                <span className="flex size-3.5 items-center justify-center">
                  {unchangedDirs?.has(folderMenu.path) && <Check size={12} strokeWidth={2.5} />}
                </span>
                <span>Show Unchanged Files</span>
              </button>
              <div className="my-1 border-t border-line-soft" />
            </>
          )}
          <button
            type="button"
            role="menuitem"
            onClick={() => {
              void navigator.clipboard.writeText(folderMenu.path);
              showToast("Path copied");
              setFolderMenu(null);
            }}
            className="flex w-full items-center gap-2 rounded-md px-2 py-1.5 text-left text-[12px] text-fg hover:bg-hover"
          >
            <span className="flex size-3.5 items-center justify-center text-fg-3">
              <Copy size={12} />
            </span>
            <span>Copy Path</span>
          </button>
        </div>
      )}
    </div>
  );
}
