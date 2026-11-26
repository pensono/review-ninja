"use client";

import { ArrowUpRight, Check, MessageSquare } from "lucide-react";
import { useEffect, useImperativeHandle, useMemo, useRef, type Ref } from "react";

import { Resizer } from "@/components/resizer";
import { Ago, Avatar, Button } from "@/components/ui";
import { CODEX_LOGIN } from "@/lib/github/bots";
import type { ExcerptLine, PullDetail, ReviewThread } from "@/lib/github/types";
import { setPrefs, usePrefs } from "@/lib/prefs";
import type { PullActions } from "@/lib/pull-hooks";
import { threadPlace, threadsByPass, type ReviewPass } from "@/lib/review";
import { buildTree, filesInTreeOrder } from "@/lib/tree";
import { basename, cn } from "@/lib/util";

import { FileIcon } from "./file-tree";
import { excerpt, ThreadCard } from "./thread";

export type CommentsFilter = "open" | "resolved" | "all";

/** What the Comments tab shows, kept while another tab is open. Null for the defaults. */
export interface CommentsPlace {
  filter: CommentsFilter | null;
  selected: string | null;
}

export interface CommentsHandle {
  /** Selects the next or previous conversation in the list; false at either end. */
  step: (direction: 1 | -1) => boolean;
}

const FILTERS: { id: CommentsFilter; label: string }[] = [
  { id: "open", label: "Open" },
  { id: "resolved", label: "Resolved" },
  { id: "all", label: "All" },
];

const EMPTY: Record<CommentsFilter, string> = {
  open: "Every conversation is resolved.",
  resolved: "No conversation is resolved yet.",
  all: "No one has commented on the code yet.",
};

function shows(filter: CommentsFilter, thread: ReviewThread): boolean {
  return filter === "all" || thread.isResolved === (filter === "resolved");
}

/** Where a conversation sits, in as few characters as the list has room for. */
function shortPlace(thread: ReviewThread): string {
  if (thread.subjectType === "FILE") return "File";
  if (thread.line === null) return "Outdated";
  return thread.startLine !== null && thread.startLine !== thread.line
    ? `L${thread.startLine}–${thread.line}`
    : `L${thread.line}`;
}

interface CommentsViewProps {
  pull: PullDetail;
  actions: PullActions;
  place: CommentsPlace;
  onPlaceChange: (place: CommentsPlace) => void;
  onOpenThread: (thread: ReviewThread) => void;
  onOpenFile: (path: string) => void;
  handleRef: Ref<CommentsHandle>;
}

/** Every conversation on the pull request's code listed by file, and the chosen one in full with its code. */
export function CommentsView({
  pull,
  actions,
  place,
  onPlaceChange,
  onOpenThread,
  onOpenFile,
  handleRef,
}: CommentsViewProps) {
  const prefs = usePrefs();
  const list = useRef<HTMLDivElement>(null);
  const counts = useMemo(() => {
    const resolved = pull.threads.filter((thread) => thread.isResolved).length;
    return { open: pull.threads.length - resolved, resolved, all: pull.threads.length };
  }, [pull.threads]);
  const filter = place.filter ?? (counts.open > 0 ? "open" : "all");

  const order = useMemo(() => filesInTreeOrder(buildTree(pull.files)).map((file) => file.path), [pull.files]);
  const changed = useMemo(() => new Set(order), [order]);
  // The chosen conversation stays listed after it stops matching, such as once it is resolved.
  const passes = useMemo(
    () =>
      threadsByPass(pull.threads, order).flatMap((pass) => {
        const threads = pass.threads.filter((t) => shows(filter, t) || t.id === place.selected);
        return threads.length > 0 ? [{ pass, threads }] : [];
      }),
    [pull.threads, filter, place.selected, order],
  );
  const listed = useMemo(() => passes.flatMap(({ threads }) => threads), [passes]);
  const headlines = useMemo(
    () => new Map(pull.commits.map((commit) => [commit.oid, commit.headline])),
    [pull.commits],
  );
  const selected = listed.find((thread) => thread.id === place.selected) ?? listed[0] ?? null;

  const select = (thread: ReviewThread) => onPlaceChange({ filter: place.filter, selected: thread.id });
  const step = (direction: 1 | -1): boolean => {
    const next = listed[(selected ? listed.indexOf(selected) : -1) + direction];
    if (!next) return false;
    select(next);
    return true;
  };
  useImperativeHandle(handleRef, () => ({ step }));

  useEffect(() => {
    list.current?.querySelector<HTMLElement>('[data-selected="true"]')?.scrollIntoView({ block: "nearest" });
  }, [selected?.id]);

  return (
    <div className="flex h-full min-h-0">
      <div style={{ width: prefs.treeWidth }} className="flex shrink-0 flex-col bg-panel">
        <div className="border-b border-line-soft p-2">
          <div className="flex rounded-md bg-active p-0.5" role="group" aria-label="Show">
            {FILTERS.map(({ id, label }) => (
              <button
                key={id}
                type="button"
                aria-pressed={filter === id}
                onClick={() =>
                  onPlaceChange({ filter: id, selected: selected && shows(id, selected) ? selected.id : null })
                }
                className={cn(
                  "flex h-6 flex-1 items-center justify-center gap-1.5 rounded px-2 text-xs font-medium",
                  filter === id ? "bg-raised text-fg shadow-[0_1px_2px_rgb(0_0_0/0.12)]" : "text-fg-2 hover:text-fg",
                )}
              >
                {label}
                <span className="text-fg-3 tabular-nums">{counts[id]}</span>
              </button>
            ))}
          </div>
        </div>
        <div
          ref={list}
          role="listbox"
          aria-label="Conversations"
          tabIndex={0}
          onKeyDown={(event) => {
            if (event.key !== "ArrowDown" && event.key !== "ArrowUp") return;
            event.preventDefault();
            event.stopPropagation();
            step(event.key === "ArrowDown" ? 1 : -1);
          }}
          className="min-h-0 flex-1 overflow-y-auto px-1.5 pb-1.5 outline-none"
        >
          {passes.length === 0 && <div className="px-2 py-3 text-fg-3">{EMPTY[filter]}</div>}
          {passes.map(({ pass, threads }, index) => (
            <div key={pass.key} role="group" aria-label={passLabel(pass)} className={cn(index > 0 && "mt-4")}>
              <PassHeader pass={pass} headline={pass.oid ? headlines.get(pass.oid) : undefined} />
              {threads.map((thread) => (
                <ThreadRow
                  key={thread.id}
                  thread={thread}
                  selected={thread.id === selected?.id}
                  onSelect={() => select(thread)}
                />
              ))}
            </div>
          ))}
        </div>
      </div>
      <Resizer width={prefs.treeWidth} min={180} max={520} onResize={(treeWidth) => setPrefs({ treeWidth })} />
      <div className="min-w-0 flex-1 overflow-y-auto bg-bg">
        {selected ? (
          <ThreadReader
            key={selected.id}
            thread={selected}
            hasPendingReview={pull.pendingReviewId !== null}
            actions={actions}
            changed={changed.has(selected.path)}
            headline={selected.reviewedOid ? headlines.get(selected.reviewedOid) : undefined}
            onOpenThread={() => onOpenThread(selected)}
            onOpenFile={() => onOpenFile(selected.path)}
          />
        ) : (
          <div className="flex h-full items-center justify-center p-8 text-fg-2">{EMPTY[filter]}</div>
        )}
      </div>
    </div>
  );
}

function ThreadRow({
  thread,
  selected,
  onSelect,
}: {
  thread: ReviewThread;
  selected: boolean;
  onSelect: () => void;
}) {
  const first = thread.comments[0];
  const last = thread.comments.at(-1);
  const resolved = thread.isResolved;
  return (
    <div
      role="option"
      aria-selected={selected}
      data-selected={selected}
      title={thread.path}
      onClick={onSelect}
      className={cn(
        "flex cursor-default flex-col gap-0.5 rounded-md py-1.5 pr-2 pl-7",
        selected ? "bg-accent-soft" : "hover:bg-hover",
      )}
    >
      <div className="flex h-4 min-w-0 items-center gap-1.5 text-[12px]">
        <span className={cn("truncate font-medium", resolved && "text-fg-2")}>{basename(thread.path)}</span>
        <span className="shrink-0 font-mono text-[11px] text-fg-3">{shortPlace(thread)}</span>
        {first?.isPending && <span className="shrink-0 rounded bg-warn-bg px-1 text-[10px] text-warn">Pending</span>}
        <span className="ml-auto flex shrink-0 items-center gap-1.5 text-[11px] text-fg-3">
          {resolved ? (
            <span className="font-medium text-add">Resolved</span>
          ) : (
            thread.comments.length > 1 && (
              <span className="flex items-center gap-0.5 tabular-nums">
                <MessageSquare size={10} />
                {thread.comments.length}
              </span>
            )
          )}
          {last && <Ago at={last.createdAt} />}
        </span>
      </div>
      {first && (
        <div className={cn("truncate text-[12px]", resolved ? "text-fg-3" : "text-fg-2")}>{excerpt(first)}</div>
      )}
    </div>
  );
}

function passLabel(pass: ReviewPass): string {
  return `${pass.reviewer?.login ?? "ghost"}'s review of ${pass.oid?.slice(0, 7) ?? "an unknown commit"}`;
}

/** Who reviewed which commit. */
function PassHeader({ pass, headline }: { pass: ReviewPass; headline: string | undefined }) {
  const login = pass.reviewer?.login ?? "ghost";
  return (
    <div
      title={headline}
      className="sticky top-0 z-10 flex h-8 min-w-0 items-center gap-1.5 bg-panel px-1.5 text-[12px]"
    >
      <Avatar src={pass.reviewer?.avatarUrl} name={login} size={16} invertInDark={login === CODEX_LOGIN} />
      <span className="truncate font-semibold">{login}</span>
      <code className="shrink-0 font-mono text-[11px] text-fg-3">{pass.oid?.slice(0, 7) ?? "?"}</code>
    </div>
  );
}

function ThreadReader({
  thread,
  hasPendingReview,
  actions,
  changed,
  headline,
  onOpenThread,
  onOpenFile,
}: {
  thread: ReviewThread;
  hasPendingReview: boolean;
  actions: PullActions;
  changed: boolean;
  /** Of the commit reviewed, if it is among those listed. */
  headline: string | undefined;
  onOpenThread: () => void;
  onOpenFile: () => void;
}) {
  const reviewer = thread.comments[0]?.author?.login ?? "ghost";
  return (
    <div className="mx-auto flex max-w-[880px] flex-col gap-3 px-8 pt-6 pb-[40vh]">
      <div className="flex min-w-0 items-center gap-2">
        <FileIcon path={thread.path} />
        {changed ? (
          <button
            type="button"
            title="Open in Changes"
            onClick={onOpenFile}
            className="truncate text-left font-mono text-[12px] font-medium hover:text-accent hover:underline"
          >
            {thread.path}
          </button>
        ) : (
          <span className="truncate font-mono text-[12px] font-medium">{thread.path}</span>
        )}
        {changed && (
          <Button size="sm" className="ml-auto" onClick={onOpenThread}>
            Show in file <ArrowUpRight size={12} />
          </Button>
        )}
      </div>
      <div className="flex flex-wrap items-center gap-2 text-[12px] text-fg-2">
        {thread.isResolved ? (
          <span className="flex h-5 items-center gap-1 rounded-full bg-add-bg px-2 font-medium text-add">
            <Check size={12} /> Resolved
          </span>
        ) : (
          <span className="flex h-5 items-center gap-1 rounded-full bg-accent-soft px-2 font-medium text-accent">
            <MessageSquare size={12} /> Open
          </span>
        )}
        {thread.subjectType === "FILE" ? (
          <span>Whole file</span>
        ) : (
          thread.line !== null && <span>{threadPlace(thread)}</span>
        )}
        {thread.isOutdated && <span className="rounded bg-active px-1.5 text-[11px] font-medium">Outdated</span>}
        <span className="text-fg-3">·</span>
        <span className="min-w-0" title={headline}>
          From {reviewer}&apos;s review of{" "}
          <code className="font-mono text-[11px]">{thread.reviewedOid?.slice(0, 7) ?? "an unknown commit"}</code>
        </span>
        {!changed && <span className="text-fg-3">The pull request no longer changes this file.</span>}
      </div>
      {thread.excerpt && thread.excerpt.length > 0 && <Excerpt lines={thread.excerpt} />}
      <ThreadCard thread={thread} hasPendingReview={hasPendingReview} actions={actions} expanded={null} />
    </div>
  );
}

const MARK: Record<ExcerptLine["kind"], string> = { add: "+", del: "-", context: " " };

function Excerpt({ lines }: { lines: ExcerptLine[] }) {
  return (
    <div className="selectable overflow-x-auto rounded-lg border border-line bg-raised py-1 font-mono text-[12px]">
      <div className="min-w-max">
        {lines.map((line, index) => (
          <div
            key={index}
            className={cn(
              "flex border-l-2 leading-5",
              line.commented ? "border-accent" : "border-transparent text-fg-2",
              line.kind === "add" && "bg-add-bg",
              line.kind === "del" && "bg-del-bg",
            )}
          >
            <span className="w-12 shrink-0 pr-3 text-right text-fg-3 tabular-nums select-none">{line.number}</span>
            <span className="w-4 shrink-0 text-fg-3 select-none">{MARK[line.kind]}</span>
            <span className="pr-4 whitespace-pre [tab-size:4]">{line.text}</span>
          </div>
        ))}
      </div>
    </div>
  );
}
