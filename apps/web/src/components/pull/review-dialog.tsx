"use client";

import { Check, MessageSquare, X } from "lucide-react";
import { useEffect, useRef, useState } from "react";

import { Button, Dialog, Kbd } from "@/components/ui";
import type { PullDetail, ReviewEvent } from "@/lib/github/types";
import { pendingCommentCount, type PullActions } from "@/lib/pull-hooks";
import { cn } from "@/lib/util";

const OPTIONS: {
  event: ReviewEvent;
  label: string;
  description: string;
  icon: typeof Check;
  tone: string;
}[] = [
  {
    event: "COMMENT",
    label: "Comment",
    description: "Submit feedback without approving.",
    icon: MessageSquare,
    tone: "text-fg-2",
  },
  {
    event: "APPROVE",
    label: "Approve",
    description: "Submit feedback and approve merging.",
    icon: Check,
    tone: "text-add",
  },
  {
    event: "REQUEST_CHANGES",
    label: "Request changes",
    description: "Submit feedback that must be addressed.",
    icon: X,
    tone: "text-del",
  },
];

interface ReviewDialogProps {
  pull: PullDetail;
  actions: PullActions;
  onClose: () => void;
}

export function ReviewDialog({ pull, actions, onClose }: ReviewDialogProps) {
  const [event, setEvent] = useState<ReviewEvent>("COMMENT");
  const [body, setBody] = useState("");
  const [busy, setBusy] = useState<"submit" | "discard" | null>(null);
  const [confirmingDiscard, setConfirmingDiscard] = useState(false);
  const textarea = useRef<HTMLTextAreaElement>(null);

  const pending = pendingCommentCount(pull);
  const hasPendingReview = pull.pendingReviewId !== null;
  // GitHub rejects a bare "Comment" review: it needs a summary or at least one comment.
  const canSubmit = event !== "COMMENT" || body.trim() !== "" || pending > 0;

  useEffect(() => {
    textarea.current?.focus();
  }, []);

  const submit = async () => {
    if (!canSubmit || busy) return;
    setBusy("submit");
    try {
      await actions.submitReview(event, body.trim());
      onClose();
    } catch {
      setBusy(null);
    }
  };

  const discard = async () => {
    setBusy("discard");
    try {
      await actions.discardReview();
      onClose();
    } catch {
      setBusy(null);
    }
  };

  return (
    <Dialog onClose={onClose} label="Finish your review" className="max-w-[520px]">
      <div className="border-b border-line-soft px-4 py-3">
        <div className="text-[15px] font-semibold">Finish your review</div>
        <div className="mt-0.5 text-fg-2">
          {pending === 0
            ? "No pending comments."
            : `${pending} pending ${pending === 1 ? "comment" : "comments"} will be published.`}
        </div>
      </div>

      <div className="flex flex-col gap-3 p-4">
        <textarea
          ref={textarea}
          value={body}
          onChange={(e) => setBody(e.target.value)}
          onKeyDown={(e) => {
            if (e.key === "Enter" && (e.metaKey || e.ctrlKey)) {
              e.preventDefault();
              void submit();
            }
          }}
          placeholder="Leave a summary (optional)"
          rows={5}
          className="selectable w-full resize-none rounded-md border border-line bg-bg px-2.5 py-2 leading-snug outline-none placeholder:text-fg-3 focus:border-accent"
        />

        <div role="radiogroup" aria-label="Review type" className="flex flex-col gap-1">
          {OPTIONS.map((option) => {
            // GitHub does not let authors approve or block their own pull request.
            const disabled = pull.viewerDidAuthor && option.event !== "COMMENT";
            const Icon = option.icon;
            return (
              <button
                key={option.event}
                type="button"
                role="radio"
                aria-checked={event === option.event}
                disabled={disabled}
                onClick={() => setEvent(option.event)}
                className={cn(
                  "flex items-center gap-3 rounded-lg border px-3 py-2 text-left disabled:opacity-45",
                  event === option.event
                    ? "border-accent bg-accent-soft"
                    : "border-line enabled:hover:bg-hover",
                )}
              >
                <Icon size={15} className={cn("shrink-0", option.tone)} />
                <span className="min-w-0 flex-1">
                  <span className="block font-medium">{option.label}</span>
                  <span className="block text-fg-2">
                    {disabled ? "Not available on your own pull request." : option.description}
                  </span>
                </span>
                <span
                  className={cn(
                    "flex size-3.5 shrink-0 items-center justify-center rounded-full border",
                    event === option.event ? "border-accent" : "border-fg-3",
                  )}
                >
                  {event === option.event && <span className="size-2 rounded-full bg-accent" />}
                </span>
              </button>
            );
          })}
        </div>
      </div>

      <div className="flex items-center gap-2 border-t border-line-soft bg-panel px-4 py-3">
        {hasPendingReview &&
          (confirmingDiscard ? (
            <>
              <span className="text-fg-2">Delete all pending comments?</span>
              <Button variant="danger" size="sm" busy={busy === "discard"} onClick={() => void discard()}>
                Discard
              </Button>
              <Button variant="ghost" size="sm" onClick={() => setConfirmingDiscard(false)}>
                Keep
              </Button>
            </>
          ) : (
            <Button variant="ghost" size="sm" onClick={() => setConfirmingDiscard(true)}>
              Discard review…
            </Button>
          ))}
        <span className="ml-auto flex items-center gap-1 text-[11px] text-fg-3">
          <Kbd>⌘</Kbd>
          <Kbd>↵</Kbd>
        </span>
        <Button onClick={onClose} disabled={busy !== null}>
          Cancel
        </Button>
        <Button
          variant="primary"
          disabled={!canSubmit || busy !== null}
          busy={busy === "submit"}
          onClick={() => void submit()}
        >
          Submit review
        </Button>
      </div>
    </Dialog>
  );
}
