import { Pencil, Reply, Trash2 } from "lucide-react";

import { IconButton, Spinner } from "@/components/ui";
import type { ActivityEntry, ReactionContent, ReviewComment } from "@/lib/github/types";
import { cn } from "@/lib/util";

import { AddReactionButton } from "./reactions";

interface CommentActionsProps {
  comment: ReviewComment | ActivityEntry;
  deleting: boolean;
  collapsed?: boolean;
  onReply?: () => void;
  onEdit?: () => void;
  onDelete?: (() => Promise<void>) | null;
  onReact?: ((content: ReactionContent, reacted: boolean) => void) | null;
  className?: string;
}

/** The enclosing group/comment reveals the row; each button highlights independently. */
export function CommentActions({
  comment,
  deleting,
  collapsed,
  onReply,
  onEdit,
  onDelete,
  onReact,
  className,
}: CommentActionsProps) {
  const edit = comment.viewerCanUpdate && comment.body !== undefined && onEdit;
  const remove = comment.viewerCanDelete && onDelete;
  // Only the expanded reaction bar has its own picker.
  const react = comment.viewerCanReact && (collapsed || !comment.reactions?.length) && onReact;
  if (deleting) {
    // Preserve the trash slot and keep progress visible even after the pointer leaves.
    return (
      <div
        role="status"
        aria-label="Deleting comment"
        aria-busy="true"
        className={cn("flex shrink-0 items-center gap-0.5", className)}
      >
        {onReply && <span className="size-5" />}
        {edit && <span className="size-5" />}
        <span className="grid size-5 place-items-center"><Spinner size={12} /></span>
        {react && <span className="size-5" />}
      </div>
    );
  }
  if (comment.isSending || (!onReply && !edit && !remove && !react)) return null;

  return (
    <div
      className={cn(
        "flex shrink-0 items-center gap-0.5 opacity-0 group-hover/comment:opacity-100 has-focus-visible:opacity-100 has-aria-expanded:opacity-100",
        className,
      )}
    >
      {onReply && (
        <IconButton compact label="Reply" onClick={onReply}>
          <Reply size={12} />
        </IconButton>
      )}
      {edit && (
        <IconButton compact label="Edit comment" onClick={edit}>
          <Pencil size={12} />
        </IconButton>
      )}
      {remove && (
        <IconButton compact label="Delete comment" onClick={() => void remove().catch(() => {})}>
          <Trash2 size={12} />
        </IconButton>
      )}
      {react && <AddReactionButton reactions={comment.reactions ?? []} borderless onToggle={react} />}
    </div>
  );
}
