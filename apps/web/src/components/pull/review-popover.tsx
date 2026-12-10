"use client";

import { Check, CornerDownRight, MessageSquare, Trash2, X } from "lucide-react";
import { useEffect, useMemo, useRef, useState } from "react";

import { Button, IconButton, Kbd } from "@/components/ui";
import type { PullDetail, ReviewEvent, ReviewThread } from "@/lib/github/types";
import type { PullActions } from "@/lib/pull-hooks";
import { pendingComments, threadPlace, type PendingComment } from "@/lib/review";
import { cn } from "@/lib/util";

import { MentionTextarea } from "./mention-textarea";
import { excerpt } from "./thread";

interface ReviewPopoverProps {
  pull: PullDetail;
  actions: PullActions;
  /** Paths in the order the file tree shows them. */
  order: readonly string[];
  /** The summary being written, kept while the popover is closed. */
  summary: string;
  embedded?: boolean;
  onSummaryChange: (summary: string) => void;
  onOpenThread: (thread: ReviewThread) => void;
  onSubmitted: () => void;
}

/** Finishing a review: the comments it will publish, a summary, and the verdict. */
export function ReviewPopover({
  pull,
  actions,
  order,
  summary,
  embedded = false,
  onSummaryChange,
  onOpenThread,
  onSubmitted,
}: ReviewPopoverProps) {
  const [busy, setBusy] = useState<ReviewEvent | "discard" | null>(null);
  const [confirmingDiscard, setConfirmingDiscard] = useState(false);
  const textarea = useRef<HTMLTextAreaElement>(null);

  const items = useMemo(() => pendingComments(pull.threads, order), [pull.threads, order]);
  const changed = useMemo(() => new Set(order), [order]);
  // GitHub rejects a bare "Comment" review: it needs a summary or at least one comment.
  const canComment = summary.trim() !== "" || items.length > 0;

  useEffect(() => {
    if (!embedded) textarea.current?.focus();
  }, [embedded]);

  const submit = async (event: ReviewEvent) => {
    if ((event === "COMMENT" && !canComment) || busy) return;
    setBusy(event);
    try {
      await actions.submitReview(event, summary.trim());
      onSubmitted();
    } catch {
      setBusy(null);
    }
  };

  const discard = async () => {
    setBusy("discard");
    try {
      await actions.discardReview();
      onSubmitted();
    } catch {
      setBusy(null);
    }
  };

  return (
    <div className={cn("flex flex-col", embedded ? "w-full" : "w-[480px]")}>
      {embedded ? (
        <div className="px-3.5 pt-3 pb-1 text-[12px] font-semibold text-fg-2">
          {pull.viewerHasReviewed ? "Change your review" : "Leave a review"}
        </div>
      ) : (
        <div className="px-3 pt-2.5 pb-1 text-[12px] text-fg-2">
          {items.length === 0 ? (
            <>
              No pending comments. Select lines and press <Kbd>C</Kbd> to add one.
            </>
          ) : (
            `${items.length} pending ${items.length === 1 ? "comment" : "comments"} will be posted`
          )}
        </div>
      )}
      {items.length > 0 && (
        <ul className="max-h-[216px] overflow-y-auto px-1.5 pb-1.5">
          {items.map((item) => (
            <PendingRow
              key={item.comment.id}
              item={item}
              onOpen={changed.has(item.thread.path) ? () => onOpenThread(item.thread) : null}
              onDelete={() => actions.deleteComment(item.comment.id)}
            />
          ))}
        </ul>
      )}

      <div className={cn("flex flex-col gap-2", embedded ? "px-3.5 pt-1 pb-3.5" : "border-t border-line-soft p-3")}>
        <MentionTextarea
          ref={textarea}
          value={summary}
          onValueChange={onSummaryChange}
          onKeyDown={(e) => {
            if (e.key === "Enter" && (e.metaKey || e.ctrlKey)) {
              e.preventDefault();
              void submit("COMMENT");
            }
          }}
          placeholder="Leave a summary (optional)"
          rows={embedded ? 2 : 3}
          className="selectable w-full resize-none rounded-md border border-line bg-bg px-2.5 py-2 leading-snug outline-none placeholder:text-fg-3 focus:border-accent"
        />

        <div className="flex items-center gap-2 pt-0.5">
          {confirmingDiscard ? (
            <>
              <span className="mr-auto text-fg-2">Delete all pending comments?</span>
              <Button variant="ghost" onClick={() => setConfirmingDiscard(false)}>
                Keep
              </Button>
              <Button variant="danger" busy={busy === "discard"} onClick={() => void discard()}>
                Discard {items.length} {items.length === 1 ? "comment" : "comments"}
              </Button>
            </>
          ) : (
            <>
              {pull.pendingReviewId !== null && (
                <Button variant="ghost" disabled={busy !== null} onClick={() => setConfirmingDiscard(true)}>
                  Discard…
                </Button>
              )}
              <span className="flex-1" />
              {/* GitHub does not let authors approve or block their own pull request. */}
              {!pull.viewerDidAuthor && (
                <Button
                  variant="danger"
                  disabled={busy !== null}
                  busy={busy === "REQUEST_CHANGES"}
                  title="Submit, asking for changes before this can merge"
                  onClick={() => void submit("REQUEST_CHANGES")}
                >
                  {busy !== "REQUEST_CHANGES" && <X size={13} />}
                  Request changes
                </Button>
              )}
              <Button
                variant={pull.viewerDidAuthor ? "primary" : "default"}
                disabled={!canComment || busy !== null}
                busy={busy === "COMMENT"}
                title={canComment ? "Submit without a verdict (⌘↵)" : "Write a summary or add a comment first"}
                onClick={() => void submit("COMMENT")}
              >
                {busy !== "COMMENT" && <MessageSquare size={13} />}
                Comment
              </Button>
              {!pull.viewerDidAuthor && (
                <Button
                  variant={embedded ? "default" : "primary"}
                  disabled={busy !== null}
                  busy={busy === "APPROVE"}
                  title="Submit, approving these changes"
                  onClick={() => void submit("APPROVE")}
                >
                  {busy !== "APPROVE" && <Check size={13} />}
                  Approve
                </Button>
              )}
            </>
          )}
        </div>
      </div>
    </div>
  );
}

/** What follows the file name: `:42`, `:40–42`, nothing for a comment on the whole file, or why there is no line. */
function placeSuffix(item: PendingComment, inDiff: boolean): string {
  const { thread } = item;
  if (!inDiff) return " · not in diff";
  if (thread.subjectType === "FILE") return "";
  if (thread.line === null) return " · outdated";
  if (thread.startLine !== null && thread.startLine !== thread.line) return `:${thread.startLine}–${thread.line}`;
  return `:${thread.line}`;
}

function PendingRow({
  item,
  onOpen,
  onDelete,
}: {
  item: PendingComment;
  /** Null when the file is no longer part of the pull request. */
  onOpen: (() => void) | null;
  onDelete: () => Promise<void>;
}) {
  const [deleting, setDeleting] = useState(false);
  const where = `${item.thread.path} · ${onOpen ? threadPlace(item.thread) : "no longer changed"}`;
  const Icon = item.replyTo ? CornerDownRight : MessageSquare;
  return (
    <li className={cn("group/row relative flex items-center rounded-md", onOpen && "hover:bg-hover", deleting && "opacity-50")}>
      <button
        type="button"
        disabled={!onOpen}
        title={item.replyTo ? `${where}\nReply to ${item.replyTo}` : where}
        onClick={() => onOpen?.()}
        className="flex h-7 min-w-0 flex-1 items-center gap-2 rounded-md pr-8 pl-1.5 text-left outline-none focus-visible:bg-hover disabled:cursor-default"
      >
        <Icon size={12} className="shrink-0 text-fg-3" />
        <span className="min-w-0 flex-1 truncate">{excerpt(item.comment)}</span>
        <span className="flex max-w-[45%] min-w-0 shrink-0 font-mono text-[11px] text-fg-3">
          <span className="truncate">{item.thread.path.slice(item.thread.path.lastIndexOf("/") + 1)}</span>
          <span className="shrink-0 whitespace-pre">{placeSuffix(item, onOpen !== null)}</span>
        </span>
      </button>
      {item.comment.viewerCanDelete && (
        <IconButton
          label="Delete comment"
          className="absolute right-1 size-6 opacity-0 group-hover/row:opacity-100 focus-visible:opacity-100"
          disabled={deleting}
          onClick={() => {
            setDeleting(true);
            onDelete().catch(() => setDeleting(false));
          }}
        >
          <Trash2 size={12} />
        </IconButton>
      )}
    </li>
  );
}
