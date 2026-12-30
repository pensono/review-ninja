"use client";

import { ChevronRight, CircleCheck, Clock, OctagonX, TriangleAlert } from "lucide-react";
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

import { StackMergeCallout } from "./stack";

const SHORT_ONLY_METHOD: Record<MergeMethod, string> = {
  MERGE: "Merge commit only",
  SQUASH: "Squash only",
  REBASE: "Rebase only",
};

export type MergeActivity = "merging" | "enabling-auto-merge" | "disabling-auto-merge" | "readying";

export const MERGE_ACTIVITY_LABEL: Record<MergeActivity, string> = {
  merging: "Merging",
  "enabling-auto-merge": "Enabling",
  "disabling-auto-merge": "Disabling",
  readying: "Marking Ready",
};

interface MergePopoverProps {
  pullRef: PullRef;
  pull: PullDetail;
  actions: PullActions;
  embedded?: boolean;
  onStartActivity?: (activity: MergeActivity, run: () => Promise<void>) => void;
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
  onStartActivity,
  onOpenThread,
  onOpenCommentsTab,
  onClose,
}: MergePopoverProps) {
  const options = useMergeOptions(pullRef, true);

  return (
    <div className={cn("flex flex-col", embedded ? "w-full" : "w-[368px]")}>
      {options.data ? (
        <MergeForm
          pull={pull}
          options={options.data}
          actions={actions}
          embedded={embedded}
          onStartActivity={onStartActivity}
          onOpenThread={onOpenThread}
          onOpenCommentsTab={onOpenCommentsTab}
          onClose={onClose}
        />
      ) : options.isError ? (
        <>
          <div className="p-3.5">
            <Status
              tone="warn"
              title="Could not check whether this can merge"
              detail={options.error instanceof Error ? options.error.message : null}
            />
          </div>
          <div className="flex items-center justify-end gap-2 border-t border-line bg-panel px-3.5 py-2.5">
            {!embedded && (
              <Button variant="ghost" size="sm" onClick={onClose}>
                Cancel
              </Button>
            )}
            <Button size="sm" onClick={() => void options.refetch()}>
              Try again
            </Button>
          </div>
        </>
      ) : (
        <div className="flex h-12 items-center gap-2 px-3.5 text-fg-2">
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
  onStartActivity,
  onOpenThread,
  onOpenCommentsTab,
  onClose,
}: {
  pull: PullDetail;
  options: MergeOptions;
  actions: PullActions;
  embedded: boolean;
  onStartActivity?: (activity: MergeActivity, run: () => Promise<void>) => void;
  onOpenThread?: (thread: ReviewThread) => void;
  onOpenCommentsTab?: () => void;
  onClose: () => void;
}) {
  const [picked, setPicked] = useState<MergeMethod | null>(null);
  const [bypass, setBypass] = useState(false);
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
  const showMethodControl = (!autoMerge || bypassing) && (readiness.type !== "blocked" || canAuto);

  const dispatch = (activity: MergeActivity, run: () => Promise<void>) => {
    onClose();
    if (onStartActivity) {
      onStartActivity(activity, run);
    } else {
      void run().catch(() => {});
    }
  };

  const autoDetail = (() => {
    if (!autoMerge) return null;
    const base = `Will ${MERGE_METHOD_ACTION[autoMerge.method].toLowerCase()} once ready.`;
    return readiness.type === "blocked" || readiness.type === "needs-bypass" ? `${base} ${readiness.reason}` : base;
  })();

  const openCount = comments.openThreads.length;

  return (
    <>
      <div className="flex flex-col gap-2.5 px-3.5 py-3">
        {autoMerge ? (
          options.status === "DIRTY" ? (
            <Status
              tone="blocked"
              title="Auto-merge is blocked by conflicts"
              detail="This branch has conflicts to resolve first."
              openCount={openCount}
            />
          ) : (
            <Status tone="auto" title="Auto-merge enabled" detail={autoDetail} openCount={openCount} />
          )
        ) : (
          <>
            {readiness.type === "ready" && (
              <Status tone="ready" title="Ready to merge" detail={readiness.note} openCount={openCount} />
            )}
            {readiness.type === "needs-bypass" && (
              <Status tone="warn" title="Merging is blocked" detail={readiness.reason} openCount={openCount} />
            )}
            {readiness.type === "blocked" && (
              <Status
                tone={canAuto ? "warn" : "blocked"}
                title={canAuto ? "Merging is blocked" : "This can't merge yet"}
                detail={readiness.reason}
                openCount={openCount}
              />
            )}
          </>
        )}

        {pull.stack && <StackMergeCallout stack={pull.stack} />}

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
              <span className="font-medium">Bypass rules and merge</span>
              <span className="text-[11px] text-fg-2">Merges now, without waiting for the requirements to be met.</span>
            </span>
          </label>
        )}
      </div>

      <div className="flex items-center justify-between gap-2 border-t border-line bg-panel px-3.5 py-2.5">
        <div className="min-w-0">
          {showMethodControl &&
            (options.methods.length > 1 ? (
              <select
                aria-label="Merge method"
                value={method ?? ""}
                onChange={(event) => setPicked(event.target.value as MergeMethod)}
                className="h-6 rounded-md border border-line bg-raised px-2 text-xs font-medium text-fg outline-none focus-visible:border-accent"
              >
                {options.methods.map((m) => (
                  <option key={m} value={m}>
                    {MERGE_METHOD_NAME[m]}
                  </option>
                ))}
              </select>
            ) : (
              method && <span className="text-[11.5px] text-fg-3">{SHORT_ONLY_METHOD[method]}</span>
            ))}
        </div>

        <div className="flex shrink-0 items-center gap-1.5">
          {!embedded && (
            <Button variant="ghost" size="sm" onClick={onClose}>
              Cancel
            </Button>
          )}
          {autoMerge && !bypassing ? (
            options.canDisableAutoMerge && (
              <Button
                size="sm"
                onClick={() =>
                  dispatch("disabling-auto-merge", () =>
                    actions.disableAutoMerge({ isStacked: Boolean(pull.stack || options.isStacked) }),
                  )
                }
              >
                Disable Auto Merge
              </Button>
            )
          ) : readying ? (
            <Button variant="primary" size="sm" onClick={() => dispatch("readying", () => actions.setDraft(false))}>
              Ready for Review
            </Button>
          ) : canAuto && !bypassing ? (
            <Button
              variant="primary"
              size="sm"
              disabled={!method}
              onClick={() =>
                method &&
                dispatch("enabling-auto-merge", () =>
                  actions.enableAutoMerge(method, pull.headRefOid, {
                    isStacked: Boolean(pull.stack || options.isStacked),
                  }),
                )
              }
            >
              Enable Auto Merge
            </Button>
          ) : (
            <Button
              variant={bypassing ? "bypass" : "merge"}
              size="sm"
              disabled={!allowed || !method}
              onClick={() =>
                method &&
                dispatch("merging", () =>
                  actions.merge(method, pull.headRefOid, {
                    bypass: bypassing,
                    isStacked: Boolean(pull.stack || options.isStacked),
                    useMergeQueue: Boolean(options.usesMergeQueue && !bypassing),
                  }),
                )
              }
            >
              {method ? MERGE_METHOD_ACTION[method] : "Merge"}
            </Button>
          )}
        </div>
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
  const visibleThreads = comments.openThreads.slice(0, 6);
  const overflow = Math.max(0, openCount - visibleThreads.length);
  const standalone = titleOverride !== undefined;

  return (
    <div className="flex flex-col gap-2">
      {titleOverride && (
        <span className={cn("text-[11.5px] font-semibold", openCount > 0 ? "text-warn" : "text-fg-2")}>
          {titleOverride}
        </span>
      )}

      {noteCount > 0 && (
        <div className={cn("flex flex-col gap-1.5", !standalone && "rounded-lg bg-panel px-2.5 py-2")}>
          {comments.approvalNotes.map((note) => (
            <div key={note.id} title={note.text} className="flex items-start gap-2 text-[12px] leading-snug">
              <span className="mt-0.5 shrink-0">
                <Avatar src={note.reviewer.avatarUrl} name={note.reviewer.login} size={16} />
              </span>
              <p className="line-clamp-3 min-w-0 text-fg">
                <span className="font-semibold">{note.reviewer.login}</span>
                <span className="text-fg-3"> · </span>
                <span>{note.text}</span>
              </p>
            </div>
          ))}
        </div>
      )}

      {visibleThreads.length > 0 && (
        <div className="flex flex-col gap-1">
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
                className="flex w-full items-center gap-1.5 rounded-md bg-warn-bg px-2 py-1.5 text-left transition-colors hover:bg-warn/25"
              >
                {content}
              </button>
            ) : (
              <div
                key={thread.id}
                title={`${thread.path}\n${excerpt}`}
                className="flex w-full items-center gap-1.5 rounded-md bg-warn-bg px-2 py-1.5"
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
      )}
    </div>
  );
}

function Status({
  tone,
  title,
  detail,
  openCount = 0,
}: {
  tone: "ready" | "auto" | "warn" | "blocked";
  title: string;
  detail: string | null;
  openCount?: number;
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
      <div className="flex min-w-0 flex-1 flex-col gap-0.5">
        <div className="flex items-center justify-between gap-2">
          <span className="font-semibold">{title}</span>
          {openCount > 0 && (
            <span className="shrink-0 whitespace-nowrap rounded bg-warn-bg px-1.5 py-0.5 text-[11px] font-medium text-warn">
              {openCount} Open {openCount === 1 ? "Comment" : "Comments"}
            </span>
          )}
        </div>
        {detail && <span className="text-fg-2">{detail}</span>}
      </div>
    </div>
  );
}
