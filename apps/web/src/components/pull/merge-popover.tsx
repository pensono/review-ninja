"use client";

import { ChevronRight, CircleCheck, Clock, MessageSquare, OctagonX, TriangleAlert } from "lucide-react";
import { useMemo, useState } from "react";

import { Avatar, Button, Spinner } from "@/components/ui";
import {
  canOfferAutoMerge,
  initialMergeMethod,
  MERGE_METHOD_ACTION,
  MERGE_METHOD_NAME,
  mergeReadiness,
  type MergeReadiness,
} from "@/lib/github/merge";
import type { MergeMethod, MergeOptions, PullDetail, PullRef, ReviewThread } from "@/lib/github/types";
import { type PullActions, useMergeOptions } from "@/lib/pull-hooks";
import { mergeComments, plainCommentExcerpt, type MergeCommentsSummary } from "@/lib/review";
import { cn } from "@/lib/util";

const ONLY_METHOD: Record<MergeMethod, string> = {
  MERGE: "Only merge commits are allowed",
  SQUASH: "Only squash merges are allowed",
  REBASE: "Only rebase merges are allowed",
};

interface MergePopoverProps {
  pullRef: PullRef;
  pull: PullDetail;
  actions: PullActions;
  embedded?: boolean;
  onOpenThread?: (thread: ReviewThread) => void;
  onOpenCommentsTab?: () => void;
  onClose: () => void;
}

/**
 * Merging a pull request: whether GitHub would merge it now, how, and, for those allowed,
 * merging past the base branch's rules.
 */
export function MergePopover({
  pullRef,
  pull,
  actions,
  embedded = false,
  onOpenThread,
  onOpenCommentsTab,
  onClose,
}: MergePopoverProps) {
  const options = useMergeOptions(pullRef, true);

  return (
    <div className={cn("flex flex-col gap-3 p-3.5", embedded ? "w-full" : "w-[420px]")}>
      {options.data ? (
        <MergeForm
          pull={pull}
          options={options.data}
          actions={actions}
          embedded={embedded}
          onOpenThread={onOpenThread}
          onOpenCommentsTab={onOpenCommentsTab}
          onClose={onClose}
        />
      ) : options.isError ? (
        <>
          <Status
            tone="warn"
            title="Could not check whether this can merge"
            detail={options.error instanceof Error ? options.error.message : null}
          />
          <div className="flex justify-end">
            <Button onClick={() => void options.refetch()}>Try again</Button>
          </div>
        </>
      ) : (
        <div className="flex h-10 items-center gap-2 text-fg-2">
          <Spinner size={13} />
          Checking whether this can merge…
        </div>
      )}
    </div>
  );
}

function MergeForm({
  pull,
  options,
  actions,
  embedded,
  onOpenThread,
  onOpenCommentsTab,
  onClose,
}: {
  pull: PullDetail;
  options: MergeOptions;
  actions: PullActions;
  embedded: boolean;
  onOpenThread?: (thread: ReviewThread) => void;
  onOpenCommentsTab?: () => void;
  onClose: () => void;
}) {
  const [picked, setPicked] = useState<MergeMethod | null>(null);
  const [bypass, setBypass] = useState(false);
  const [busy, setBusy] = useState(false);
  const comments = useMemo(
    () => mergeComments(pull.reviewers, pull.activity, pull.threads),
    [pull.reviewers, pull.activity, pull.threads],
  );

  const method = picked && options.methods.includes(picked) ? picked : initialMergeMethod(options);
  const readiness: MergeReadiness =
    options.methods.length === 0
      ? { type: "blocked", reason: "The repository allows no merge method for this branch." }
      : mergeReadiness(options.status, pull.isDraft, pull.reviewDecision, options.canBypass);
  const autoMerge = options.autoMerge;
  const canAuto = canOfferAutoMerge(options, pull.isDraft);
  const bypassing = readiness.type === "needs-bypass" && bypass;
  const allowed = readiness.type === "ready" || bypassing;
  // Conflicts block it too, and are named first; readying it would not make it mergeable.
  const readying = pull.isDraft && options.status !== "DIRTY" && pull.viewerCanUpdate;

  const ready = async () => {
    setBusy(true);
    try {
      await actions.setDraft(false);
    } catch {
      // The failure is reported by the caller.
    }
    setBusy(false);
  };

  const merge = async () => {
    if (!method || !allowed || busy) return;
    setBusy(true);
    try {
      await actions.merge(method, pull.headRefOid);
      onClose();
    } catch {
      // The failure is reported by the caller.
      setBusy(false);
    }
  };

  const enableAutoMerge = async () => {
    if (!method || !canAuto || busy) return;
    setBusy(true);
    try {
      await actions.enableAutoMerge(method, pull.headRefOid);
      onClose();
    } catch {
      // The failure is reported by the caller.
      setBusy(false);
    }
  };

  const disableAutoMerge = async () => {
    if (!options.canDisableAutoMerge || busy) return;
    setBusy(true);
    try {
      await actions.disableAutoMerge();
      onClose();
    } catch {
      // The failure is reported by the caller.
      setBusy(false);
    }
  };

  const autoDetail = (() => {
    if (!autoMerge) return null;
    const base = `Will ${MERGE_METHOD_ACTION[autoMerge.method].toLowerCase()} once ready.`;
    return readiness.type === "blocked" || readiness.type === "needs-bypass" ? `${base} ${readiness.reason}` : base;
  })();

  return (
    <>
      {autoMerge ? (
        options.status === "DIRTY" ? (
          <Status
            tone="blocked"
            title="Auto-merge is blocked by conflicts"
            detail="This branch has conflicts to resolve first."
          />
        ) : (
          <Status tone="auto" title="Auto-merge enabled" detail={autoDetail} />
        )
      ) : (
        <>
          {readiness.type === "ready" && <Status tone="ready" title="Ready to merge" detail={readiness.note} />}
          {readiness.type === "needs-bypass" && (
            <Status tone="warn" title="Merging is blocked" detail={readiness.reason} />
          )}
          {readiness.type === "blocked" && (
            <Status
              tone={canAuto ? "warn" : "blocked"}
              title={canAuto ? "Merging is blocked" : "This can't merge yet"}
              detail={readiness.reason}
            />
          )}
        </>
      )}

      {(comments.approvalNotes.length > 0 || comments.openThreads.length > 0) && (
        <MergeCommentsCallout
          comments={comments}
          onOpenThread={
            onOpenThread
              ? (thread) => {
                  onClose();
                  onOpenThread(thread);
                }
              : undefined
          }
          onOpenAll={
            onOpenCommentsTab
              ? () => {
                  onClose();
                  onOpenCommentsTab();
                }
              : undefined
          }
        />
      )}

      {options.methods.length > 1 && (!autoMerge || bypassing) && (
        <div className="ml-[26px] flex rounded-md bg-active p-0.5" role="radiogroup" aria-label="Merge method">
          {options.methods.map((m) => (
            <button
              key={m}
              type="button"
              role="radio"
              aria-checked={method === m}
              onClick={() => setPicked(m)}
              className={cn(
                "h-6 flex-1 rounded text-xs font-medium",
                method === m ? "bg-raised text-fg shadow-[0_1px_2px_rgb(0_0_0/0.12)]" : "text-fg-2 hover:text-fg",
              )}
            >
              {MERGE_METHOD_NAME[m]}
            </button>
          ))}
        </div>
      )}

      {readiness.type === "needs-bypass" && (
        <label className="flex items-start gap-2.5">
          <span className="flex h-5 w-4 shrink-0 items-center justify-center">
            <input
              type="checkbox"
              checked={bypass}
              onChange={(event) => setBypass(event.target.checked)}
              className="m-0 accent-del"
            />
          </span>
          <span className="flex flex-col">
            <span>Bypass rules and merge</span>
            <span className="text-[11px] text-fg-2">Merges now, without waiting for the requirements to be met.</span>
          </span>
        </label>
      )}

      {(!autoMerge || bypassing) &&
        (readiness.type !== "blocked" || canAuto) &&
        options.methods.length === 1 &&
        method && <span className="pl-[26px] text-[11px] text-fg-3">{ONLY_METHOD[method]}</span>}

      <div className="flex items-center justify-end gap-2">
        {!embedded && (
          <Button variant="ghost" onClick={onClose} disabled={busy}>
            Cancel
          </Button>
        )}
        {autoMerge && !bypassing ? (
          options.canDisableAutoMerge && (
            <Button busy={busy} onClick={() => void disableAutoMerge()}>
              Disable Auto Merge
            </Button>
          )
        ) : readying ? (
          <Button variant="primary" busy={busy} onClick={() => void ready()}>
            Ready for Review
          </Button>
        ) : canAuto && !bypassing ? (
          <Button variant="primary" disabled={!method} busy={busy} onClick={() => void enableAutoMerge()}>
            Enable Auto Merge
          </Button>
        ) : (
          <Button
            variant={bypassing ? "bypass" : "merge"}
            disabled={!allowed || !method}
            busy={busy}
            onClick={() => void merge()}
          >
            {method ? MERGE_METHOD_ACTION[method] : "Merge"}
          </Button>
        )}
      </div>
    </>
  );
}

function threadLocation(thread: ReviewThread): string {
  const name = thread.path.split("/").pop() ?? thread.path;
  if (thread.subjectType === "FILE") return name;
  return thread.line !== null ? `${name}:${thread.line}` : name;
}

/** Informational list of approval body notes and unresolved inline threads. */
export function MergeCommentsCallout({
  comments,
  titleOverride,
  onOpenThread,
  onOpenAll,
}: {
  comments: MergeCommentsSummary;
  titleOverride?: string;
  onOpenThread?: (thread: ReviewThread) => void;
  onOpenAll?: () => void;
}) {
  const openCount = comments.openThreads.length;
  const noteCount = comments.approvalNotes.length;
  const title =
    titleOverride ??
    (openCount > 0 && noteCount > 0
      ? `Comments from approvals (${openCount} open)`
      : openCount > 0
        ? `${openCount} open ${openCount === 1 ? "comment" : "comments"}`
        : noteCount === 1
          ? "Comment on approval"
          : "Comments on approvals");
  const visibleThreads = comments.openThreads.slice(0, 6);
  const overflow = Math.max(0, openCount - visibleThreads.length);

  return (
    <div
      className={cn(
        "flex flex-col gap-2 rounded-lg border p-2.5",
        openCount > 0 ? "border-warn/30 bg-warn/8" : "border-line bg-panel",
      )}
    >
      <div
        className={cn(
          "flex items-center gap-1.5 text-[11.5px] font-semibold",
          openCount > 0 ? "text-warn" : "text-fg-2",
        )}
      >
        <MessageSquare size={12} className="shrink-0" />
        <span>{title}</span>
      </div>

      <div className="flex flex-col gap-1.5">
        {comments.approvalNotes.map((note) => (
          <div key={note.id} title={note.text} className="flex items-start gap-2 text-[12px] leading-snug">
            <span className="mt-0.5 shrink-0">
              <Avatar src={note.reviewer.avatarUrl} name={note.reviewer.login} size={16} />
            </span>
            <p className="line-clamp-3 min-w-0 text-fg">
              <span className="font-semibold">{note.reviewer.login}</span>
              <span className="text-fg-2">: {note.text}</span>
            </p>
          </div>
        ))}

        {visibleThreads.map((thread) => {
          const first = thread.comments[0];
          const excerpt = first ? plainCommentExcerpt(first.bodyHTML) : "";
          const location = threadLocation(thread);
          const content = (
            <>
              {first?.author && <Avatar src={first.author.avatarUrl} name={first.author.login} size={15} />}
              <span className="shrink-0 font-mono text-[11px] text-accent">{location}</span>
              <span className="min-w-0 flex-1 truncate text-[11.5px] text-fg-2">{excerpt}</span>
              {onOpenThread && <ChevronRight size={12} className="shrink-0 text-fg-3" />}
            </>
          );
          return onOpenThread ? (
            <button
              key={thread.id}
              type="button"
              title={`${thread.path}\n${excerpt}`}
              onClick={() => onOpenThread(thread)}
              className="flex w-full items-center gap-1.5 rounded-md bg-bg/50 px-2 py-1 text-left hover:bg-hover"
            >
              {content}
            </button>
          ) : (
            <div
              key={thread.id}
              title={`${thread.path}\n${excerpt}`}
              className="flex w-full items-center gap-1.5 rounded-md bg-bg/50 px-2 py-1"
            >
              {content}
            </div>
          );
        })}

        {overflow > 0 && onOpenAll && (
          <button
            type="button"
            onClick={onOpenAll}
            className="self-start pt-0.5 text-[11.5px] font-medium text-accent hover:underline"
          >
            View {overflow} more in Comments →
          </button>
        )}
      </div>
    </div>
  );
}

function Status({
  tone,
  title,
  detail,
}: {
  tone: "ready" | "auto" | "warn" | "blocked";
  title: string;
  detail: string | null;
}) {
  const Icon = tone === "ready" ? CircleCheck : tone === "auto" ? Clock : tone === "warn" ? TriangleAlert : OctagonX;
  return (
    <div className="flex items-start gap-2.5">
      <span className="flex h-5 w-4 shrink-0 items-center justify-center">
        <Icon
          size={16}
          className={
            tone === "ready" || tone === "auto" ? "text-add" : tone === "warn" ? "text-warn" : "text-del"
          }
        />
      </span>
      <div className="flex flex-col gap-0.5">
        <span className="font-semibold">{title}</span>
        {detail && <span className="text-fg-2">{detail}</span>}
      </div>
    </div>
  );
}
