"use client";

import {
  ArrowDown,
  ArrowLeft,
  ArrowUp,
  Check,
  Copy,
  ExternalLink,
  FileText,
  GitCommitHorizontal,
  MessageSquarePlus,
} from "lucide-react";
import { useMemo, type ReactNode, type Ref } from "react";

import { Button, DiffStat, IconButton, SlowSwap, Spinner } from "@/components/ui";
import type { ViewMode } from "@/lib/diff/layout";
import { withRunComments, type RunLines } from "@/lib/diff/line-map";
import type { ChangedFile, PullDetail, PullRef, ReviewThread } from "@/lib/github/types";
import {
  useFileDiff,
  useUnchangedFile,
  type FileDiffState,
  type PullActions,
  type Revision,
} from "@/lib/pull-hooks";
import type { CursorSession } from "@/lib/sessions";
import { showToast } from "@/lib/toast";
import { basename, cn, dirname } from "@/lib/util";

import type { DefinitionClickRequest } from "./definition-link";
import { DiffView, type DiffViewHandle, type InitialPosition } from "./diff-view";
import { StatusBadge } from "./file-tree";

/** A run of commits being shown in place of the whole pull request. */
export interface ShownCommits {
  /** "3 commits", or one commit's headline. */
  label: string;
  onShowAll: () => void;
}

interface FilePaneProps {
  pullRef: PullRef;
  pull: PullDetail;
  file: ChangedFile;
  revision: Revision;
  /** Null for the whole pull request. */
  commits: ShownCommits | null;
  /** For a run of commits, how its lines carry over to the pull request's head, where comments go. */
  run?: RunLines | null;
  threads: readonly ReviewThread[];
  actions: PullActions;
  cursorSession?: CursorSession | null;
  mode: ViewMode;
  wrap: boolean;
  collapseUnchanged: boolean;
  diffRef: Ref<DiffViewHandle>;
  initialPosition: InitialPosition;
  scrollMemory: Map<string, number>;
  onToggleViewed: () => void;
  onNavigateChange: (direction: 1 | -1) => void;
  onCommentOnFile: () => void;
  onGoToDefinition?: (request: DefinitionClickRequest) => void;
}

/** GitHub anchors each file in a pull request's diff by the SHA-256 of its path. */
async function githubFileUrl(pull: PullDetail, path: string, range: Revision | null): Promise<string> {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(path));
  const hex = [...new Uint8Array(digest)].map((byte) => byte.toString(16).padStart(2, "0")).join("");
  return `${pull.url}/files${range ? `/${range.base}..${range.head}` : ""}#diff-${hex}`;
}

export const UNAVAILABLE = {
  binary: "This is a binary file, so there is no text to show.",
  "too-large": "This file is too large to show here.",
  missing: "This file's content could not be loaded.",
} as const;

/** A changed file's status, path with a copy button, and the path it was renamed from. */
export function FileTitle({ file }: { file: ChangedFile }) {
  const directory = dirname(file.path);
  return (
    <>
      <StatusBadge status={file.status} />
      <div className="group flex min-w-0 items-center gap-1 font-mono text-xs">
        <span className="selectable block min-w-0 truncate" title={file.path}>
          {directory && <span className="text-fg-3">{directory}/</span>}
          <span className="font-semibold">{basename(file.path)}</span>
        </span>
        <IconButton
          label="Copy path"
          className="size-6 opacity-0 group-hover:opacity-100 focus-visible:opacity-100"
          onClick={() => {
            void navigator.clipboard.writeText(file.path);
            showToast("Path copied");
          }}
        >
          <Copy size={12} />
        </IconButton>
      </div>
      {file.previousPath && file.previousPath !== file.path && (
        <span className="flex min-w-0 shrink items-center gap-1 text-[11px] text-fg-3" title={file.previousPath}>
          <ArrowLeft size={11} aria-hidden="true" className="shrink-0" />
          <span className="selectable min-w-0 truncate font-mono">{file.previousPath}</span>
        </span>
      )}
    </>
  );
}

export function FilePane({
  pullRef,
  pull,
  file,
  revision,
  commits,
  run,
  threads,
  actions,
  cursorSession,
  mode,
  wrap,
  collapseUnchanged,
  diffRef,
  initialPosition,
  scrollMemory,
  onToggleViewed,
  onNavigateChange,
  onCommentOnFile,
  onGoToDefinition,
}: FilePaneProps) {
  const state = useFileDiff(pullRef, revision, file);
  const loaded = state.status === "ready" ? state.diff : null;
  const diff = useMemo(
    () => (loaded && run !== undefined ? withRunComments(loaded, run) : loaded),
    [loaded, run],
  );
  const fallback =
    diff?.source === "computed" && file.patch === null && file.status === "modified"
      ? "GitHub sent no diff for this file, so it was compared here. Comments can be placed near changes only."
      : null;

  return (
    <FileFrame
      file={file}
      state={state}
      doneLabel="Viewed"
      doneTitle="Mark as viewed (V / .)"
      onToggleDone={onToggleViewed}
      slow={actions.isSlow({ type: "viewed", path: file.path, viewed: true })}
      commits={commits && { ...commits, note: "Comments go on the latest code." }}
      notice={fallback}
      onNavigateChange={onNavigateChange}
      tools={
        <>
          {(run !== null || Boolean(cursorSession)) && (
            <IconButton
              label={cursorSession ? "Reply on this file" : "Comment on this file"}
              onClick={onCommentOnFile}
              disabled={state.status !== "ready"}
            >
              <MessageSquarePlus size={14} />
            </IconButton>
          )}
          <IconButton
            label="Open on GitHub"
            onClick={() => {
              void githubFileUrl(pull, file.path, commits && revision).then((url) =>
                window.open(url, "_blank", "noopener"),
              );
            }}
          >
            <ExternalLink size={14} />
          </IconButton>
        </>
      }
    >
      {diff && diff.rows.length > 0 && (
        <DiffView
          ref={diffRef}
          path={file.path}
          diff={diff}
          isPreview={state.status === "ready" && Boolean(state.preview)}
          threads={threads}
          pull={pull}
          pullRef={pullRef}
          actions={actions}
          cursorSession={cursorSession}
          mode={mode}
          wrap={wrap}
          collapseUnchanged={collapseUnchanged}
          initialPosition={initialPosition}
          scrollMemory={scrollMemory}
          run={run}
          onGoToDefinition={onGoToDefinition}
        />
      )}
    </FileFrame>
  );
}

interface FileFrameProps {
  file: ChangedFile;
  state: FileDiffState;
  /** What marking the file done is called, such as "Viewed". */
  doneLabel: string;
  doneTitle: string;
  /** Absent when the file can't be marked done. */
  onToggleDone?: () => void;
  /** Marking it done is slow to arrive, which turns its checkmark into a spinner. */
  slow?: boolean;
  /** Null for all the changes. */
  commits: (ShownCommits & { note?: string }) | null;
  /** A warning to show when the loaded diff has none of its own. */
  notice?: string | null;
  onNavigateChange: (direction: 1 | -1) => void;
  /** Buttons before the done button. */
  tools?: ReactNode;
  /** The diff, once it has rows. */
  children: ReactNode;
}

/** A changed file's header, banners and loading states around its diff. */
export function FileFrame({
  file,
  state,
  doneLabel,
  doneTitle,
  onToggleDone,
  slow = false,
  commits,
  notice: fallback,
  onNavigateChange,
  tools,
  children,
}: FileFrameProps) {
  const isDone = file.viewed === "VIEWED";
  const changeCount = state.status === "ready" ? state.diff.changes.length : 0;

  let notice: string | null = null;
  if (state.status === "ready") {
    const { diff, preview } = state;
    if (diff.rows.length === 0) notice = file.status === "renamed" ? "Renamed without changes." : "This file is empty.";
    else if (diff.source === "hunks" && !preview) {
      notice = "The rest of this file could not be loaded, so only the changed sections are shown.";
    } else if (diff.source === "content") {
      notice =
        file.additions + file.deletions === 0
          ? "No lines changed in this file."
          : "This file changed too much to compare. It is shown without change markers.";
    } else notice = fallback ?? null;
  }

  return (
    <div className="flex h-full min-w-0 flex-col">
      <div className="flex h-10 shrink-0 items-center gap-2 border-b border-line bg-bg pr-2 pl-3">
        <FileTitle file={file} />

        <div className="ml-auto flex shrink-0 items-center gap-1">
          <DiffStat additions={file.additions} deletions={file.deletions} className="mr-1" />
          {changeCount > 0 && (
            <>
              <IconButton label="Previous change (⇧Z)" onClick={() => onNavigateChange(-1)}>
                <ArrowUp size={14} />
              </IconButton>
              <IconButton label="Next change (Z / ,)" onClick={() => onNavigateChange(1)}>
                <ArrowDown size={14} />
              </IconButton>
            </>
          )}
          {tools}
          {onToggleDone && (
            <Button
              size="sm"
              className={cn("ml-1", isDone && "border-transparent bg-accent-soft text-accent")}
              onClick={onToggleDone}
              title={doneTitle}
              aria-pressed={isDone}
            >
              <span
                className={cn(
                  "flex size-3 items-center justify-center rounded-[3px] border",
                  slow ? "border-transparent" : isDone ? "border-accent bg-accent text-accent-fg" : "border-fg-3",
                )}
              >
                <SlowSwap slow={slow} size={12}>
                  {isDone && <Check size={9} strokeWidth={3.5} />}
                </SlowSwap>
              </span>
              {doneLabel}
            </Button>
          )}
        </div>
      </div>

      {commits && (
        <div className="flex shrink-0 items-center gap-2 border-b border-line-soft bg-panel px-3 py-1.5 text-xs text-fg-2">
          <GitCommitHorizontal size={13} className="shrink-0 text-fg-3" />
          <span className="min-w-0 truncate">
            Showing <span className="font-medium text-fg">{commits.label}</span>.{commits.note && ` ${commits.note}`}
          </span>
          <button type="button" onClick={commits.onShowAll} className="shrink-0 font-medium text-accent hover:underline">
            Show all changes
          </button>
        </div>
      )}
      {notice && (
        <div className="shrink-0 border-b border-line-soft bg-warn-bg px-3 py-1.5 text-xs text-warn">
          {notice}
        </div>
      )}

      {state.status === "loading" && (
        <div className="flex flex-1 items-center justify-center">
          <Spinner size={18} />
        </div>
      )}
      {state.status === "unavailable" && <Placeholder>{UNAVAILABLE[state.reason]}</Placeholder>}
      {state.status === "error" && <Placeholder>Could not load this file: {state.message}</Placeholder>}
      {state.status === "ready" && (state.diff.rows.length > 0 ? children : <div className="flex-1" />)}
    </div>
  );
}

/** A file the pull request does not change, opened from search results or the file tree. */
export function UnchangedFilePane({
  pullRef,
  pull,
  path,
  sha = pull.headRefOid,
  actions,
  cursorSession,
  wrap,
  diffRef,
  initialPosition,
  scrollMemory,
  onGoToDefinition,
}: {
  pullRef: PullRef;
  pull: PullDetail;
  path: string;
  sha?: string;
  actions: PullActions;
  cursorSession?: CursorSession | null;
  wrap: boolean;
  diffRef: Ref<DiffViewHandle>;
  initialPosition: InitialPosition;
  scrollMemory: Map<string, number>;
  onGoToDefinition?: (request: DefinitionClickRequest) => void;
}) {
  const state = useUnchangedFile(pullRef, pull, path, sha);
  const directory = dirname(path);
  const blobUrl = `https://github.com/${pullRef.owner}/${pullRef.repo}/blob/${sha}/${path
    .split("/")
    .map(encodeURIComponent)
    .join("/")}`;

  return (
    <div className="flex h-full min-w-0 flex-col">
      <div className="flex h-10 shrink-0 items-center gap-2 border-b border-line bg-bg pr-2 pl-3">
        <FileText size={13} className="shrink-0 text-fg-3" />
        <span className="selectable flex min-w-0 font-mono text-xs" title={path}>
          {directory && <span className="truncate text-fg-3">{directory}/</span>}
          <span className="shrink-0 font-semibold">{basename(path)}</span>
        </span>
        <span className="shrink-0 text-[11px] text-fg-3">Not changed in this pull request</span>
        <div className="ml-auto flex shrink-0 items-center gap-1">
          <IconButton
            label="Copy path"
            onClick={() => {
              void navigator.clipboard.writeText(path);
              showToast("Path copied");
            }}
          >
            <Copy size={14} />
          </IconButton>
          <IconButton label="Open on GitHub" onClick={() => window.open(blobUrl, "_blank", "noopener")}>
            <ExternalLink size={14} />
          </IconButton>
        </div>
      </div>
      {state.status === "loading" && (
        <div className="flex flex-1 items-center justify-center">
          <Spinner size={18} />
        </div>
      )}
      {state.status === "unavailable" && <Placeholder>{UNAVAILABLE[state.reason]}</Placeholder>}
      {state.status === "error" && <Placeholder>Could not load this file: {state.message}</Placeholder>}
      {state.status === "ready" && state.diff.rows.length === 0 && <Placeholder>This file is empty.</Placeholder>}
      {state.status === "ready" && state.diff.rows.length > 0 && (
        <DiffView
          ref={diffRef}
          path={path}
          diff={state.diff}
          threads={NO_THREADS}
          pull={pull}
          pullRef={pullRef}
          actions={actions}
          cursorSession={cursorSession}
          mode="unified"
          wrap={wrap}
          collapseUnchanged={false}
          initialPosition={initialPosition}
          scrollMemory={scrollMemory}
          onGoToDefinition={onGoToDefinition}
        />
      )}
    </div>
  );
}

const NO_THREADS: readonly ReviewThread[] = [];

export function Placeholder({ children }: { children: React.ReactNode }) {
  return (
    <div className="flex flex-1 items-center justify-center p-8 text-center text-fg-2">{children}</div>
  );
}
