"use client";

import {
  ArrowRight,
  ArrowUp,
  ArrowUpRight,
  Check,
  ChevronDown,
  ChevronRight,
  ClipboardList,
  ExternalLink,
  Eye,
  EyeOff,
  Link2,
  ListOrdered,
  MessageSquare,
  Minus,
  Pencil,
  Plus,
  RefreshCw,
  Reply,
  Tag,
  User,
  X,
  Zap,
  ZapOff,
} from "lucide-react";
import Link from "next/link";
import { useEffect, useRef, useState, type ReactNode } from "react";

import {
  GitBranchIcon,
  GitMergeIcon,
  GitPullClosedIcon,
  GitPullDraftIcon,
  GitPullOpenIcon,
} from "@/components/git-icons";
import {
  Ago,
  Avatar,
  Badge,
  CheckIcon,
  ContextMenu,
  DiffStat,
  type MenuItem,
  PullStateIcon,
  ReviewStateIcon,
  SlowSwap,
  Spinner,
  useAnchoredMenu,
} from "@/components/ui";
import { normalizeLabelHex } from "@/components/token-selector";
import { collapsedByDefault } from "@/lib/github/activity";
import { botDisplayName, CODEX_LOGIN } from "@/lib/github/bots";
import type {
  ActivityEntry,
  ActivityKind,
  CommentKind,
  PullDetail,
  PullSummary,
  ReactionContent,
  ReviewerState,
  ReviewState,
  ReviewThread,
} from "@/lib/github/types";
import { useDelayed } from "@/lib/use-delayed";
import {
  botReviewStatus,
  DEFAULT_REVIEW_READY_RULES,
  reviewerApprovalIsGreen,
  reviewerComments,
  type ReviewReadyRules,
} from "@/lib/review";
import { cn, parsePullLink, pullHref } from "@/lib/util";

import { CommentActions } from "./comment-actions";
import { MergeCommentsCallout } from "./merge-popover";
import { StackList } from "./stack";

import { useDismiss } from "./pull-header";
import { ReactionsBar } from "./reactions";
import {
  AddReviewerPicker,
  BotFace,
  BotList,
  BotStatusIcon,
  ChecksList,
  REVIEWING_BOTS,
  reviewerMenuItems,
  reviewText,
} from "./status";
import {
  CommentBox,
  CommentEditForm,
  CommentReplyForm,
  Composer,
  excerpt,
  Markdown,
  quoteReplyPrefix,
  restoreDraft,
} from "./thread";

const REVIEW_VERB: Record<ReviewState, string> = {
  APPROVED: "approved",
  CHANGES_REQUESTED: "requested changes",
  COMMENTED: "reviewed",
  DISMISSED: "review dismissed",
  PENDING: "pending",
};

const REVIEWER_LABEL: Record<ReviewState, string> = {
  APPROVED: "Approved",
  CHANGES_REQUESTED: "Changes requested",
  COMMENTED: "Commented",
  DISMISSED: "Dismissed",
  PENDING: "Pending",
};

function stateLabel(pull: Pick<PullSummary, "state" | "isDraft">): string {
  if (pull.state === "MERGED") return "Merged";
  if (pull.state === "CLOSED") return "Closed";
  return pull.isDraft ? "Draft" : "Open";
}

function Section({
  title,
  count,
  children,
}: {
  title: string;
  count?: number;
  children: React.ReactNode;
}) {
  return (
    <section>
      <h2 className="mb-2 flex items-center gap-2 text-[11px] font-semibold tracking-wide text-fg-2 uppercase">
        {title}
        {count !== undefined && <span className="font-normal text-fg-3">{count}</span>}
      </h2>
      {children}
    </section>
  );
}

function activityVerb(kind: ActivityKind, replyOnly: boolean): string {
  switch (kind.type) {
    case "opened":
      return kind.draft ? "opened this draft pull request" : "opened this pull request";
    case "comment":
      return "commented";
    case "review":
      return replyOnly ? "replied" : REVIEW_VERB[kind.state];
    case "push":
      return `pushed ${kind.commits.length} ${kind.commits.length === 1 ? "commit" : "commits"}`;
    case "force-push":
      return "force-pushed";
    case "ready-for-review":
      return "marked as ready for review";
    case "converted-to-draft":
      return "converted to draft";
    case "review-requested":
      return "requested review from";
    case "review-request-removed":
      return "removed review request for";
    case "review-dismissed":
      return kind.reviewAuthor ? `dismissed ${kind.reviewAuthor}'s review` : "dismissed a review";
    case "merged":
      return kind.commit ? "merged commit" : "merged";
    case "closed":
      return "closed this pull request";
    case "reopened":
      return "reopened this pull request";
    case "renamed":
      return "changed the title to";
    case "base-ref-changed":
      return "changed base branch";
    case "head-ref-deleted":
      return "deleted branch";
    case "head-ref-restored":
      return "restored the branch";
    case "auto-merge":
      return kind.enabled ? "enabled auto-merge" : "disabled auto-merge";
    case "merge-queue":
      return kind.added ? "added to the merge queue" : "removed from the merge queue";
    case "cross-referenced":
      return "referenced this in";
    case "labeled":
      return kind.added ? "added label" : "removed label";
    case "assigned":
      return kind.added ? "assigned" : "unassigned";
  }
}

function splitPath(path: string): { dir: string; file: string } {
  const slash = path.lastIndexOf("/");
  if (slash === -1) return { dir: "", file: path };
  return { dir: path.slice(0, slash + 1), file: path.slice(slash + 1) };
}

/** Smoothly animates height and opacity when expanding or collapsing timeline details. */
function Collapsible({ open, className, children }: { open: boolean; className?: string; children: ReactNode }) {
  const [mounted, setMounted] = useState(open);
  const [shown, setShown] = useState(open);
  if (open && !mounted) setMounted(true);
  if (!open && shown) setShown(false);

  useEffect(() => {
    if (!open) return;
    let inner = 0;
    const outer = requestAnimationFrame(() => {
      inner = requestAnimationFrame(() => setShown(true));
    });
    return () => {
      cancelAnimationFrame(outer);
      cancelAnimationFrame(inner);
    };
  }, [open]);

  if (!mounted) return null;
  return (
    <div
      onTransitionEnd={(event) => {
        if (event.target === event.currentTarget && event.propertyName === "grid-template-rows" && !open) {
          setMounted(false);
        }
      }}
      className={cn(
        "grid transition-[grid-template-rows,opacity] duration-200 ease-out motion-reduce:transition-none",
        shown ? "grid-rows-[1fr] opacity-100" : "grid-rows-[0fr] opacity-0",
        className,
      )}
    >
      <div className="min-h-0 overflow-hidden">{children}</div>
    </div>
  );
}

/** A post, push or force push on the vertical timeline rail. Compact events sit lightly beside the rail; open posts render as cards. */
function ActivityItem({
  entry,
  isFirst,
  isLast,
  threads,
  hasPendingReview,
  onOpenThread,
  onOpenComments,
  onOpenCommits,
  onComment,
  onReply,
  onReact,
  onEdit,
  onDelete,
  isDeletingComment,
}: {
  entry: ActivityEntry;
  isFirst: boolean;
  isLast: boolean;
  threads: ReviewThread[];
  hasPendingReview: boolean;
  onOpenThread: (threadId: string) => void;
  onOpenComments: (threadIds: string[]) => void;
  onOpenCommits: (oids: string[]) => void;
  onComment: (body: string) => Promise<void>;
  onReply?: (threadId: string, body: string, publish: boolean) => Promise<void>;
  onReact?: (subjectId: string, content: ReactionContent, reacted: boolean) => void;
  onEdit?: (commentId: string, kind: CommentKind, body: string) => Promise<void>;
  onDelete?: (commentId: string, kind?: CommentKind) => Promise<void>;
  isDeletingComment: (commentId: string) => boolean;
}) {
  const [expanded, setOpen] = useState(() => !collapsedByDefault(entry));
  const deleting = isDeletingComment(entry.id);
  const open = expanded && !deleting;
  const [showBoilerplate, setShowBoilerplate] = useState(false);
  const [editingEntry, setEditingEntry] = useState(false);
  const [replyingEntry, setReplyingEntry] = useState(false);
  const [editingInlineId, setEditingInlineId] = useState<string | null>(null);
  const [replyingInlineId, setReplyingInlineId] = useState<string | null>(null);
  const { kind } = entry;
  const reactions = entry.reactions ?? [];
  const canReact = Boolean(entry.viewerCanReact && !entry.isSending && !deleting && onReact);
  const canQuoteReplyEntry =
    !entry.isSending && (kind.type === "comment" || (kind.type === "review" && Boolean(entry.bodyHTML)));
  const editableEntryKind: CommentKind | null =
    entry.viewerCanUpdate && entry.body !== undefined && !entry.isSending && onEdit
      ? kind.type === "comment"
        ? "issue-comment"
        : kind.type === "review" && entry.bodyHTML
          ? "review"
          : null
      : null;
  const inline = kind.type === "review" ? kind.inline : [];
  const reviewInlineCount = kind.type === "review" ? kind.inlineComments : 0;
  const reviewState = kind.type === "review" ? kind.state : null;
  const cardCapable = !!entry.bodyHTML || inline.length > 0 || replyingEntry;
  const expandable = !deleting && (cardCapable || kind.type === "push");
  const isCard = open && cardCapable;
  const hidesBodyAsBoilerplate = entry.automated && !!entry.bodyHTML && inline.length > 0;
  const replyOnly =
    reviewState === "COMMENTED" && !entry.bodyHTML && inline.length > 0 && inline.every((item) => item.replyTo !== null);
  const author = entry.author?.login ?? "ghost";
  const displayName = entry.author ? (botDisplayName(entry.author.login) ?? entry.author.login) : "ghost";
  let collapsedText = "";
  if (!open && entry.bodyHTML && !hidesBodyAsBoilerplate) collapsedText = excerpt(entry);
  else if (!open && kind.type === "push" && kind.commits.length === 1) collapsedText = kind.commits[0].headline;

  const reviewCommentSuffix =
    reviewInlineCount > 0 ? `with ${reviewInlineCount} ${reviewInlineCount === 1 ? "comment" : "comments"}` : null;

  const railIcon = (() => {
    switch (kind.type) {
      case "opened":
        return kind.draft ? (
          <GitPullDraftIcon size={12} className="text-fg-3" />
        ) : (
          <GitPullOpenIcon size={12} className="text-add" />
        );
      case "push":
        return <ArrowUp size={13} />;
      case "force-push":
        return <RefreshCw size={12} />;
      case "comment":
        return <MessageSquare size={12} />;
      case "review":
        if (reviewState === "APPROVED") return <Check size={13} strokeWidth={2.25} className="text-add" />;
        if (reviewState === "CHANGES_REQUESTED") return <X size={13} strokeWidth={2.25} className="text-del" />;
        if (reviewState === "COMMENTED" && replyOnly) return <Reply size={13} />;
        if (reviewState === "COMMENTED") return <ClipboardList size={13} />;
        return <Minus size={12} />;
      case "ready-for-review":
        return <Eye size={12} className="text-add" />;
      case "converted-to-draft":
        return <GitPullDraftIcon size={12} />;
      case "review-requested":
        return <Eye size={12} />;
      case "review-request-removed":
        return <EyeOff size={12} />;
      case "review-dismissed":
        return <Minus size={12} />;
      case "merged":
        return <GitMergeIcon size={12} className="text-done" />;
      case "closed":
        return <GitPullClosedIcon size={12} className="text-del" />;
      case "reopened":
        return <GitPullOpenIcon size={12} className="text-add" />;
      case "renamed":
        return <Pencil size={11} />;
      case "base-ref-changed":
      case "head-ref-deleted":
      case "head-ref-restored":
        return <GitBranchIcon size={12} />;
      case "auto-merge":
        return kind.enabled ? <Zap size={12} /> : <ZapOff size={12} />;
      case "merge-queue":
        return <ListOrdered size={12} />;
      case "cross-referenced":
        return <Link2 size={12} />;
      case "labeled":
        return <Tag size={11} />;
      case "assigned":
        return <User size={12} />;
    }
  })();

  const railNode = (
    <span className="relative z-10 mt-[6px] flex size-5 items-center justify-center rounded-full bg-bg text-fg-3">
      {railIcon}
    </span>
  );

  const hasTruncatingDetail = kind.type === "renamed" || kind.type === "cross-referenced";

  const headerContent = (
    <>
      <Avatar src={entry.author?.avatarUrl} name={displayName} size={16} invertInDark={author === CODEX_LOGIN} />
      <span className="shrink-0 font-medium text-fg">{displayName}</span>
      {entry.automated && reviewState === null && botDisplayName(author) === null && <Badge>Bot</Badge>}
      <span className="shrink-0">
        <span
          className={cn(
            reviewState === "APPROVED" && "font-medium text-add",
            (reviewState === "CHANGES_REQUESTED" || kind.type === "closed") && "font-medium text-del",
            kind.type === "merged" && "font-medium text-done",
          )}
        >
          {activityVerb(kind, replyOnly)}
        </span>
        {reviewCommentSuffix && <> {reviewCommentSuffix}</>}
      </span>
      {kind.type === "force-push" && (
        <span className="shrink-0 rounded bg-active px-1.5 py-0.5 font-mono text-[11px] text-fg-2">
          {kind.before ?? "?"} → {kind.after ?? "?"}
        </span>
      )}
      {(kind.type === "review-requested" || kind.type === "review-request-removed") && (
        <span className="shrink-0 font-medium text-fg">{kind.reviewer}</span>
      )}
      {kind.type === "assigned" && <span className="shrink-0 font-medium text-fg">{kind.assignee}</span>}
      {kind.type === "merged" && (
        <>
          {kind.commit && (
            <span className="shrink-0 rounded bg-active px-1.5 py-0.5 font-mono text-[11px] text-fg-2">
              {kind.commit}
            </span>
          )}
          {kind.target && (
            <>
              <span className="shrink-0">into</span>
              <span className="shrink-0 rounded bg-active px-1.5 py-0.5 font-mono text-[11px] text-fg-2">
                {kind.target}
              </span>
            </>
          )}
        </>
      )}
      {kind.type === "renamed" && (
        <span className="min-w-0 flex-1 truncate text-fg" title={`"${kind.from}" → "${kind.to}"`}>
          &ldquo;{kind.to}&rdquo;
        </span>
      )}
      {kind.type === "base-ref-changed" && (
        <span className="shrink-0 rounded bg-active px-1.5 py-0.5 font-mono text-[11px] text-fg-2">
          {kind.from} → {kind.to}
        </span>
      )}
      {kind.type === "head-ref-deleted" && (
        <span className="shrink-0 rounded bg-active px-1.5 py-0.5 font-mono text-[11px] text-fg-2">
          {kind.branch}
        </span>
      )}
      {kind.type === "cross-referenced" && (() => {
        const refLabel = kind.repo ? `${kind.repo}#${kind.number}` : `#${kind.number}`;
        const pullRef = kind.url ? parsePullLink(kind.url) : null;
        return (
          <>
            {pullRef ? (
              <Link
                href={pullHref(pullRef)}
                title={kind.title}
                className="shrink-0 font-mono text-[11.5px] font-medium text-accent hover:underline"
              >
                {refLabel}
              </Link>
            ) : kind.url ? (
              <a
                href={kind.url}
                target="_blank"
                rel="noopener noreferrer"
                title={kind.title}
                className="shrink-0 font-mono text-[11.5px] font-medium text-accent hover:underline"
              >
                {refLabel}
              </a>
            ) : (
              <span className="shrink-0 rounded bg-active px-1.5 py-0.5 font-mono text-[11px] text-fg-2">
                {refLabel}
              </span>
            )}
            <span className="min-w-0 flex-1 truncate text-fg-3">{kind.title}</span>
          </>
        );
      })()}
      {kind.type === "labeled" && (
        <span className="flex shrink-0 items-center gap-1.5 rounded-full bg-active px-2 py-0.5 text-[11px] font-medium text-fg-2">
          {kind.color && /^[0-9a-f]{6}$/i.test(kind.color) && (
            <span className="size-1.5 rounded-full" style={{ backgroundColor: `#${kind.color}` }} />
          )}
          {kind.name}
        </span>
      )}
      {collapsedText && (
        <>
          <span className="shrink-0 text-fg-3/60" aria-hidden>
            ·
          </span>
          <span className="min-w-0 flex-1 truncate text-fg-3">{collapsedText}</span>
        </>
      )}
      {!isCard && !deleting && reactions.length > 0 && (
        <ReactionsBar
          reactions={reactions}
          canReact={canReact}
          showAddButton={false}
          compact
          onToggle={onReact ? (content, reacted) => onReact(entry.id, content, reacted) : undefined}
          className="shrink-0"
        />
      )}
      {!collapsedText && !hasTruncatingDetail && <span className="min-w-0 flex-1" />}
      {entry.hiddenReason !== null && (
        <Badge>{entry.hiddenReason ? `Hidden as ${entry.hiddenReason}` : "Hidden"}</Badge>
      )}
    </>
  );

  const trailingMetaContent = (
    <>
      {entry.isSending ? (
        <span className="inline-flex shrink-0 items-center gap-1.5 text-xs whitespace-nowrap text-fg-2">
          <Spinner size={11} />
          <span>Posting…</span>
        </span>
      ) : (
        <span
          className="shrink-0 text-right text-xs whitespace-nowrap text-fg-3 tabular-nums"
          title={new Date(entry.at).toLocaleString()}
        >
          <Ago at={entry.at} phrase />
        </span>
      )}
      <ChevronRight
        size={12}
        aria-hidden
        className={cn(
          "shrink-0 text-fg-3 transition-transform",
          open && "rotate-90",
          !expandable && "invisible",
        )}
      />
    </>
  );

  return (
    <div
      className={cn(
        "relative flex gap-1 transition-[padding] duration-200 ease-out motion-reduce:transition-none",
        !isLast && (isCard ? "pb-2.5" : "pb-0.5"),
      )}
    >
      <div className="relative flex w-5 shrink-0 justify-center">
        {!isFirst && <span aria-hidden className="absolute top-0 left-1/2 h-4 w-px -translate-x-1/2 bg-line" />}
        {!isLast && <span aria-hidden className="absolute top-4 bottom-0 left-1/2 w-px -translate-x-1/2 bg-line" />}
        {railNode}
      </div>

      <div className="min-w-0 flex-1">
        <div
          className={cn(
            "overflow-hidden rounded-lg border transition-colors duration-200 ease-out motion-reduce:transition-none",
            isCard ? "border-line bg-bg" : "border-transparent",
          )}
        >
          <div
            className={cn(
              "group/comment flex h-8 w-full items-center text-fg-2 transition-colors duration-200 ease-out motion-reduce:transition-none",
              isCard
                ? reviewState === "APPROVED"
                  ? "bg-add-bg/45"
                  : reviewState === "CHANGES_REQUESTED"
                    ? "bg-del-bg/45"
                    : "bg-panel"
                : expandable && "hover:bg-hover/60",
            )}
          >
            {expandable ? (
              <button
                type="button"
                aria-expanded={open}
                onClick={() => setOpen((value) => !value)}
                className={cn(
                  "flex h-full min-w-0 flex-1 items-center gap-2 pr-2 pl-2.5 text-left",
                  isCard && "hover:bg-hover/60",
                )}
              >
                {headerContent}
              </button>
            ) : (
              <div className="flex h-full min-w-0 flex-1 items-center gap-2 pr-2 pl-2.5">{headerContent}</div>
            )}
            {(!editingEntry || deleting) && (
              <CommentActions
                className="mr-1.5"
                comment={entry}
                deleting={deleting}
                collapsed={!expanded || !cardCapable}
                onReply={
                  canQuoteReplyEntry
                    ? () => {
                        setOpen(true);
                        setReplyingEntry(true);
                      }
                    : undefined
                }
                onEdit={
                  editableEntryKind
                    ? () => {
                        setOpen(true);
                        setEditingEntry(true);
                      }
                    : undefined
                }
                onDelete={kind.type === "comment" && onDelete ? () => onDelete(entry.id, "issue-comment") : undefined}
                onReact={onReact ? (content, reacted) => onReact(entry.id, content, reacted) : undefined}
              />
            )}
            {expandable ? (
              <button
                type="button"
                aria-label={open ? "Collapse" : "Expand"}
                onClick={() => setOpen((value) => !value)}
                className="flex h-full shrink-0 items-center gap-1.5 pr-2.5"
              >
                {trailingMetaContent}
              </button>
            ) : (
              <div className="flex h-full shrink-0 items-center gap-1.5 pr-2.5">{trailingMetaContent}</div>
            )}
          </div>
          {cardCapable && (
            <Collapsible open={isCard}>
              {(entry.bodyHTML || editingEntry) &&
                (hidesBodyAsBoilerplate && !editingEntry ? (
                  <div className="border-t border-line-soft">
                    <button
                      type="button"
                      aria-expanded={showBoilerplate}
                      onClick={() => setShowBoilerplate((value) => !value)}
                      className="flex h-7 w-full items-center gap-1.5 px-2.5 text-left text-[11.5px] text-fg-3 hover:bg-hover/60 hover:text-fg-2"
                    >
                      <ChevronRight
                        size={11}
                        aria-hidden
                        className={cn("shrink-0 transition-transform duration-200", showBoilerplate && "rotate-90")}
                      />
                      <span>{showBoilerplate ? "Hide bot summary" : "Show bot summary"}</span>
                    </button>
                    <Collapsible open={showBoilerplate}>
                      <div className="border-t border-line-soft px-2.5 py-2.5">
                        <Markdown html={entry.bodyHTML} />
                      </div>
                    </Collapsible>
                  </div>
                ) : (
                  <div className={cn("border-t border-line-soft px-2.5 py-3", entry.isSending && "opacity-75")}>
                    {editingEntry && editableEntryKind && onEdit ? (
                      <CommentEditForm
                        initialBody={entry.body ?? ""}
                        onSave={(body) => onEdit(entry.id, editableEntryKind, body)}
                        onCancel={() => setEditingEntry(false)}
                      />
                    ) : (
                      <Markdown html={entry.bodyHTML} />
                    )}
                    {reactions.length > 0 && (
                      <ReactionsBar
                        reactions={reactions}
                        canReact={canReact}
                        onToggle={onReact ? (content, reacted) => onReact(entry.id, content, reacted) : undefined}
                        className="mt-2.5"
                      />
                    )}
                  </div>
                ))}
              {!entry.bodyHTML && !editingEntry && reactions.length > 0 && (
                <div className="border-t border-line-soft px-2.5 py-2">
                  <ReactionsBar
                    reactions={reactions}
                    canReact={canReact}
                    onToggle={onReact ? (content, reacted) => onReact(entry.id, content, reacted) : undefined}
                  />
                </div>
              )}
              {inline.length > 0 && (
                <div className="border-t border-line-soft">
                  <div className="flex h-8 items-center justify-between gap-2 bg-panel/40 px-2.5">
                    <span className="text-[11.5px] text-fg-3">
                      {inline.length} inline {inline.length === 1 ? "comment" : "comments"}
                    </span>
                    <button
                      type="button"
                      title="Open comments in the Reviews tab"
                      onClick={() => onOpenComments(inline.map((item) => item.threadId))}
                      className="inline-flex h-6 shrink-0 items-center gap-1 rounded border border-line bg-bg px-2 text-[11.5px] font-medium text-fg hover:bg-hover"
                    >
                      <span>Open in Reviews</span>
                      <ArrowUpRight size={11} aria-hidden />
                    </button>
                  </div>
                  <div className="divide-y divide-line-soft border-t border-line-soft">
                  {inline.map(({ threadId, path, line, replyTo, comment, isResolved, isOutdated }) => {
                    const { dir, file } = splitPath(path);
                    const commentReactions = comment.reactions ?? [];
                    const commentCanReact = Boolean(comment.viewerCanReact && !comment.isSending && onReact);
                    const isEditingInline = editingInlineId === comment.id;
                    const isReplyingInline = replyingInlineId === comment.id;
                    const deletingInline = isDeletingComment(comment.id);
                    const thread = threads.find((t) => t.id === threadId);
                    const canReplyInline = Boolean(!comment.isSending && thread?.viewerCanReply && onReply);
                    const sendingReplies = thread?.comments.filter((c) => c.isSending) ?? [];
                    return (
                      <div key={comment.id} className="group/comment px-2.5 py-2.5">
                        <div className={cn("flex items-center gap-2", !deletingInline && "mb-1.5")}>
                          <button
                            type="button"
                            disabled={deletingInline}
                            onClick={() => onOpenThread(threadId)}
                            title={`Open ${path}`}
                            className="flex min-w-0 flex-1 items-center gap-2 text-left text-[11.5px] hover:text-fg"
                          >
                            <span className="flex min-w-0 items-baseline font-mono">
                              {dir && <span className="truncate text-fg-3">{dir}</span>}
                              <span className="shrink-0 font-medium text-fg-2">
                                {file}
                                {line !== null && `:${line}`}
                              </span>
                            </span>
                            {replyTo && (
                              <span className="shrink-0 text-[11px] text-fg-3">
                                replying to {botDisplayName(replyTo) ?? replyTo}
                              </span>
                            )}
                            <span className="min-w-0 flex-1" />
                            {isResolved && (
                              <span className="flex shrink-0 items-center gap-1 text-[11px] text-fg-3">
                                <Check size={11} className="text-add" />
                                Resolved
                              </span>
                            )}
                            {isOutdated && <Badge>Outdated</Badge>}
                          </button>
                          {(!isEditingInline || deletingInline) && (
                            <CommentActions
                              comment={comment}
                              deleting={deletingInline}
                              onReply={canReplyInline ? () => setReplyingInlineId(comment.id) : undefined}
                              onEdit={onEdit ? () => setEditingInlineId(comment.id) : undefined}
                              onDelete={onDelete ? () => onDelete(comment.id, "review-comment") : undefined}
                              onReact={onReact ? (content, reacted) => onReact(comment.id, content, reacted) : undefined}
                            />
                          )}
                        </div>
                        {deletingInline ? null : isEditingInline && onEdit ? (
                          <CommentEditForm
                            initialBody={comment.body ?? ""}
                            onSave={(body) => onEdit(comment.id, "review-comment", body)}
                            onCancel={() => setEditingInlineId(null)}
                          />
                        ) : (
                          <Markdown html={comment.bodyHTML} />
                        )}
                        {!deletingInline && commentReactions.length > 0 && (
                          <ReactionsBar
                            reactions={commentReactions}
                            canReact={commentCanReact}
                            onToggle={
                              onReact ? (content, reacted) => onReact(comment.id, content, reacted) : undefined
                            }
                            className="mt-2"
                          />
                        )}
                        {!deletingInline && sendingReplies.length > 0 && (
                          <div className="mt-2 space-y-2 border-l-2 border-line pl-2.5">
                            {sendingReplies.map((reply) => (
                              <div key={reply.id} className="space-y-1">
                                <div className="flex items-center gap-1.5 text-xs">
                                  <Avatar src={reply.author?.avatarUrl} name={reply.author?.login ?? "You"} size={16} />
                                  <span className="font-medium text-fg">{reply.author?.login ?? "You"}</span>
                                  <Spinner size={11} />
                                  <span className="text-fg-3">Posting…</span>
                                </div>
                                <div className="opacity-75">
                                  <Markdown html={reply.bodyHTML} />
                                </div>
                              </div>
                            ))}
                          </div>
                        )}
                        {!deletingInline && isReplyingInline && thread && onReply && (
                          <div className="mt-2.5">
                            <Composer
                              draftKey={`reply:${thread.id}`}
                              placeholder="Reply…"
                              hasPendingReview={hasPendingReview}
                              onSubmit={(body, publish) => {
                                setReplyingInlineId(null);
                                return onReply(thread.id, body, publish).catch((error) => {
                                  restoreDraft(`reply:${thread.id}`, body);
                                  setReplyingInlineId(comment.id);
                                  throw error;
                                });
                              }}
                              onCancel={() => setReplyingInlineId(null)}
                            />
                          </div>
                        )}
                      </div>
                    );
                  })}
                  </div>
                </div>
              )}
              {replyingEntry && (
                <div className="border-t border-line-soft bg-panel/40 px-2.5 py-2.5">
                  <CommentReplyForm
                    draftKey={`quote-reply:${entry.id}`}
                    initialQuote={quoteReplyPrefix(entry.body ?? excerpt(entry))}
                    placeholder={`Reply to ${displayName}…`}
                    onSubmit={onComment}
                    onCancel={() => setReplyingEntry(false)}
                  />
                </div>
              )}
            </Collapsible>
          )}
        </div>
        {kind.type === "push" && (
          <Collapsible open={open}>
            <div className="mt-1 mb-1 overflow-hidden rounded-lg border border-line-soft bg-panel/50">
              {kind.commits.length === 1 ? (
                kind.commits.map((commit) => (
                  <div key={commit.oid} className="flex h-8 items-center gap-2 px-2.5 hover:bg-hover">
                    <button
                      type="button"
                      title="View this commit's changes"
                      onClick={() => onOpenCommits([commit.oid])}
                      className="flex h-full min-w-0 flex-1 items-center gap-2 text-left"
                    >
                      <code className="shrink-0 font-mono text-[11px] text-fg-3">{commit.shortOid}</code>
                      <span className="truncate">{commit.headline}</span>
                    </button>
                    <button
                      type="button"
                      title="View this commit's changes"
                      onClick={() => onOpenCommits([commit.oid])}
                      className="inline-flex h-6 shrink-0 items-center gap-1 rounded border border-line bg-bg px-2 text-[11.5px] font-medium text-fg hover:bg-hover"
                    >
                      <span>View Changes</span>
                      <ArrowUpRight size={11} aria-hidden />
                    </button>
                  </div>
                ))
              ) : (
                <>
                  <div className="flex h-8 items-center justify-between gap-2 border-b border-line-soft px-2.5">
                    <span className="text-[11.5px] text-fg-3">{kind.commits.length} commits</span>
                    <button
                      type="button"
                      title={`View changes of these ${kind.commits.length} commits`}
                      onClick={() => onOpenCommits(kind.commits.map((commit) => commit.oid))}
                      className="inline-flex h-6 shrink-0 items-center gap-1 rounded border border-line bg-bg px-2 text-[11.5px] font-medium text-fg hover:bg-hover"
                    >
                      <span>View Changes</span>
                      <ArrowUpRight size={11} aria-hidden />
                    </button>
                  </div>
                  <div className="py-1">
                    {kind.commits.map((commit) => (
                      <div key={commit.oid} className="flex h-6 items-center hover:bg-hover">
                        <button
                          type="button"
                          title="View this commit's changes"
                          onClick={() => onOpenCommits([commit.oid])}
                          className="flex h-full min-w-0 flex-1 items-center gap-2 px-2.5 text-left"
                        >
                          <code className="shrink-0 font-mono text-[11px] text-fg-3">{commit.shortOid}</code>
                          <span className="truncate">{commit.headline}</span>
                          <span className="ml-auto shrink-0 text-xs text-fg-3" title={new Date(commit.at).toLocaleString()}>
                            <Ago at={commit.at} phrase />
                          </span>
                        </button>
                      </div>
                    ))}
                  </div>
                </>
              )}
            </div>
          </Collapsible>
        )}
      </div>
    </div>
  );
}

interface OverviewProps {
  pull: PullDetail;
  reviewReadyRules?: ReviewReadyRules;
  onOpenThread: (thread: ReviewThread) => void;
  /** Opens the Comments tab focused on the conversations from a review. */
  onOpenComments: (threadIds: string[]) => void;
  /** Shows the changes of the run of commits that holds them all. */
  onOpenCommits: (oids: string[]) => void;
  onComment: (body: string) => Promise<void>;
  onReply?: (threadId: string, body: string, publish: boolean) => Promise<void>;
  /** Closing it or changing whether it is a draft, opened from its state; plain text without any. */
  stateMenu: MenuItem[];
  /** A change from `stateMenu` is slow to reach GitHub. */
  stateSlow: boolean;
  editingTitle?: boolean;
  onEditingTitleChange?: (editing: boolean) => void;
  onRename?: (title: string) => Promise<void>;
  onRequestReviewer?: (login: string, isTeam?: boolean) => Promise<void>;
  onRemoveReviewer?: (login: string, isTeam?: boolean) => Promise<void>;
  onReact?: (subjectId: string, content: ReactionContent, reacted: boolean) => Promise<void>;
  onEditComment?: (commentId: string, kind: CommentKind, body: string) => Promise<void>;
  onDeleteComment?: (commentId: string, kind?: CommentKind) => Promise<void>;
  isDeletingComment: (commentId: string) => boolean;
}

/** The pull request's state, which opens what can change it. */
function StateBadge({ pull, menu, slow }: { pull: PullDetail; menu: MenuItem[]; slow: boolean }) {
  const anchored = useAnchoredMenu("left");
  const badge = "flex h-6 items-center gap-1.5 rounded-full border border-line px-2 text-xs font-medium";
  const content = (
    <>
      <SlowSwap slow={slow} size={13}>
        <PullStateIcon state={pull.state} isDraft={pull.isDraft} size={13} />
      </SlowSwap>
      {stateLabel(pull)}
    </>
  );
  if (menu.length === 0) return <span className={badge}>{content}</span>;
  return (
    <>
      <button
        type="button"
        aria-haspopup="menu"
        aria-expanded={anchored.at !== null}
        title="Change the pull request's state"
        onClick={(event) => anchored.open(event.currentTarget)}
        className={cn(badge, "hover:bg-hover hover:text-fg", anchored.at && "bg-active text-fg")}
      >
        {content}
        <ChevronDown size={12} className="-mr-0.5 text-fg-3" />
      </button>
      {anchored.at && (
        <ContextMenu at={anchored.at} items={menu} label="Pull request state" onClose={anchored.close} />
      )}
    </>
  );
}

/** The pull request's description, status and discussion: what to read before the code. */
export function Overview({
  pull,
  reviewReadyRules = DEFAULT_REVIEW_READY_RULES,
  onOpenThread,
  onOpenComments,
  onOpenCommits,
  onComment,
  onReply,
  stateMenu,
  stateSlow,
  editingTitle: editingTitleProp,
  onEditingTitleChange,
  onRename,
  onRequestReviewer,
  onRemoveReviewer,
  onReact,
  onEditComment,
  onDeleteComment,
  isDeletingComment,
}: OverviewProps) {
  const [addingReviewer, setAddingReviewer] = useState(false);
  const [localEditingTitleFor, setLocalEditingTitleFor] = useState<string | null>(null);
  const [titleDraft, setTitleDraft] = useState<string | null>(null);
  const [titleMenuAt, setTitleMenuAt] = useState<{ x: number; y: number } | null>(null);
  const titleInputRef = useRef<HTMLInputElement>(null);
  const titleDoneRef = useRef(false);
  const [openReviewerComments, setOpenReviewerComments] = useState<string | null>(null);
  const [reviewerMenu, setReviewerMenu] = useState<{ at: { x: number; y: number }; entry: ReviewerState } | null>(null);
  const addReviewerRoot = useRef<HTMLDivElement>(null);
  const reviewerCommentsRoot = useRef<HTMLDivElement>(null);
  useDismiss(addingReviewer, addReviewerRoot, () => setAddingReviewer(false));
  useDismiss(openReviewerComments !== null, reviewerCommentsRoot, () => setOpenReviewerComments(null));

  const editingTitle = editingTitleProp ?? localEditingTitleFor === pull.id;
  const setEditingTitle = (open: boolean) => {
    if (!open) setTitleDraft(null);
    if (onEditingTitleChange) onEditingTitleChange(open);
    else setLocalEditingTitleFor(open ? pull.id : null);
  };

  useEffect(() => {
    if (!editingTitle) return;
    titleDoneRef.current = false;
    const input = titleInputRef.current;
    if (!input) return;
    input.focus();
    input.select();
  }, [editingTitle]);

  const canRename = pull.viewerCanUpdate && Boolean(onRename);
  const titleValue = titleDraft ?? pull.title;
  const startTitleEdit = () => {
    if (!canRename) return;
    titleDoneRef.current = false;
    setTitleDraft(pull.title);
    setEditingTitle(true);
  };
  const cancelTitleEdit = () => {
    titleDoneRef.current = true;
    setEditingTitle(false);
  };
  const submitTitleEdit = () => {
    if (titleDoneRef.current) return;
    titleDoneRef.current = true;
    const trimmed = titleValue.trim();
    setEditingTitle(false);
    if (trimmed && onRename && trimmed !== pull.title) void onRename(trimmed).catch(() => {});
  };

  const partial = Boolean(pull.isPartial);
  const partialSpinner = useDelayed(partial, 150);
  const reviewBots = pull.bots.filter((bot) => REVIEWING_BOTS.has(bot.name));
  const otherBots = pull.bots.filter((bot) => !REVIEWING_BOTS.has(bot.name));
  const commentsByReviewer = reviewerComments(pull.reviewers, pull.activity, pull.threads);
  const canEditReviewers = !partial && pull.state === "OPEN" && Boolean(onRequestReviewer && onRemoveReviewer);
  const hasSide =
    partial
      ? pull.state === "OPEN"
      : Boolean(pull.stack) ||
        pull.reviewers.length > 0 ||
        pull.checks.length > 0 ||
        pull.bots.length > 0 ||
        canEditReviewers;
  const showReviewers = !partial && (pull.reviewers.length > 0 || reviewBots.length > 0 || canEditReviewers);
  const noReviewersYet = pull.reviewers.length === 0 && reviewBots.length === 0;
  const showPullReactions = !partial && ((pull.reactions?.length ?? 0) > 0 || Boolean(pull.viewerCanReact && onReact));
  const partialReview =
    pull.reviewDecision === "APPROVED"
      ? { label: "Approved", color: "text-add" }
      : pull.reviewDecision === "CHANGES_REQUESTED"
        ? { label: "Changes requested", color: "text-del" }
        : pull.reviewDecision === "REVIEW_REQUIRED"
          ? { label: "Review required", color: "text-fg-2" }
          : null;
  const partialChecks =
    pull.checkState === "SUCCESS"
      ? { label: "Checks passing", color: "text-add" }
      : pull.checkState === "FAILURE" || pull.checkState === "ERROR"
        ? { label: "Checks failing", color: "text-del" }
        : pull.checkState === "PENDING" || pull.checkState === "EXPECTED"
          ? { label: "Checks running", color: "text-warn" }
          : null;
  return (
    <div className="@container h-full overflow-y-auto bg-bg">
      <div className={cn("mx-auto px-8 pt-8 pb-[50vh]", hasSide ? "max-w-[1276px]" : "max-w-[944px]")}>
        <div className="flex items-center gap-2 text-fg-2">
          <StateBadge pull={pull} menu={stateMenu} slow={stateSlow} />
          <span className="selectable">
            {pull.owner}/{pull.repo} #{pull.number}
          </span>
          <a
            href={pull.url}
            target="_blank"
            rel="noopener noreferrer"
            className="ml-auto flex items-center gap-1 hover:text-fg"
          >
            Open on GitHub <ExternalLink size={12} />
          </a>
        </div>

        {editingTitle && canRename ? (
          <input
            ref={titleInputRef}
            type="text"
            value={titleValue}
            onChange={(event) => setTitleDraft(event.target.value)}
            onBlur={submitTitleEdit}
            onKeyDown={(event) => {
              if (event.key === "Enter") {
                event.preventDefault();
                submitTitleEdit();
              } else if (event.key === "Escape") {
                event.stopPropagation();
                cancelTitleEdit();
              }
            }}
            aria-label="Pull request title"
            className="mt-2 -mr-2 -mb-1 -ml-2 block w-[calc(100%+1rem)] rounded-lg border-0 bg-bg px-2 py-1 text-[22px] leading-tight font-semibold text-fg ring-1 ring-accent outline-none"
          />
        ) : (
          <>
            <h1
              className="selectable mt-3 text-[22px] leading-tight font-semibold"
              onDoubleClick={canRename ? startTitleEdit : undefined}
              onContextMenu={
                canRename
                  ? (event) => {
                      event.preventDefault();
                      event.stopPropagation();
                      setTitleMenuAt({ x: event.clientX, y: event.clientY });
                    }
                  : undefined
              }
            >
              {pull.title}
            </h1>
            {titleMenuAt && (
              <ContextMenu
                at={titleMenuAt}
                label="Pull request title"
                onClose={() => setTitleMenuAt(null)}
                items={[
                  { label: "Rename pull request", onSelect: startTitleEdit },
                  {
                    label: "Copy title",
                    onSelect: () => void navigator.clipboard?.writeText(pull.title),
                  },
                ]}
              />
            )}
          </>
        )}

        <div className="mt-2 flex flex-wrap items-center gap-x-2 gap-y-1 text-fg-2">
          {pull.author && <Avatar src={pull.author.avatarUrl} name={pull.author.login} size={16} />}
          <span className="font-medium text-fg">{pull.author?.login ?? "ghost"}</span>
          {partial ? (
            <>
              {pull.headLabel && (
                <>
                  <span>from</span>
                  <code className="selectable rounded bg-hover px-1.5 py-px font-mono text-xs">{pull.headLabel}</code>
                </>
              )}
              <span className="text-fg-3">·</span>
              <span title={new Date(pull.updatedAt).toLocaleString()}>
                updated <Ago at={pull.updatedAt} phrase />
              </span>
              {partialReview && (
                <>
                  <span className="text-fg-3">·</span>
                  <span className={cn("inline-flex items-center gap-1", partialReview.color)}>
                    {partialReview.label}
                  </span>
                </>
              )}
              {partialChecks && pull.checkState && (
                <>
                  <span className="text-fg-3">·</span>
                  <span className={cn("inline-flex items-center gap-1", partialChecks.color)}>
                    <CheckIcon state={pull.checkState} size={12} />
                    {partialChecks.label}
                  </span>
                </>
              )}
              {pull.openThreadCount != null && pull.openThreadCount > 0 && (
                <>
                  <span className="text-fg-3">·</span>
                  <span className="inline-flex items-center gap-1">
                    <MessageSquare size={12} />
                    {pull.openThreadCount} open {pull.openThreadCount === 1 ? "comment" : "comments"}
                  </span>
                </>
              )}
            </>
          ) : (
            <>
              <span>wants to merge</span>
              <code className="selectable rounded bg-hover px-1.5 py-px font-mono text-xs">{pull.headLabel}</code>
              <ArrowRight size={12} />
              <code className="selectable rounded bg-hover px-1.5 py-px font-mono text-xs">{pull.baseRefName}</code>
              <span className="text-fg-3">·</span>
              <span>
                {pull.commitCount} {pull.commitCount === 1 ? "commit" : "commits"}
              </span>
              <span className="text-fg-3">·</span>
              <span>
                {pull.changedFiles} {pull.changedFiles === 1 ? "file" : "files"}
              </span>
              <DiffStat additions={pull.additions} deletions={pull.deletions} />
              <span className="text-fg-3">·</span>
              <span title={new Date(pull.updatedAt).toLocaleString()}>updated <Ago at={pull.updatedAt} phrase /></span>
              {showPullReactions && (
                <>
                  <span className="text-fg-3">·</span>
                  <ReactionsBar
                    reactions={pull.reactions ?? []}
                    canReact={Boolean(pull.viewerCanReact && onReact)}
                    compact
                    onToggle={onReact ? (content, reacted) => void onReact(pull.id, content, reacted) : undefined}
                  />
                </>
              )}
            </>
          )}
        </div>

        {partial && pull.labels && pull.labels.length > 0 && (
          <div className="mt-2.5 flex flex-wrap items-center gap-1.5">
            {pull.labels.map((label) => {
              const hex = normalizeLabelHex(label.color);
              return (
                <span
                  key={label.name}
                  className="inline-flex items-center gap-1.5 rounded-full border border-line bg-panel px-2 py-0.5 text-[11px] font-medium text-fg-2"
                >
                  <span
                    className="size-[7px] shrink-0 rounded-full"
                    style={{ backgroundColor: hex ?? "var(--fg-3)" }}
                  />
                  {label.name}
                </span>
              );
            })}
          </div>
        )}

        <div
          className={cn(
            "mt-6 grid grid-cols-1 gap-y-7",
            hasSide &&
              "@[996px]:grid-cols-[minmax(0,1fr)_300px] @[996px]:grid-rows-[auto_1fr] @[996px]:items-start @[996px]:gap-x-8",
          )}
        >
          <div className="min-w-0 rounded-lg border border-line p-4 @[996px]:col-start-1 @[996px]:row-start-1">
            {partial ? (
              <>
                <div className="flex items-center gap-2 text-xs text-fg-2">
                  {partialSpinner && <Spinner size={12} />}
                  <span>Loading description and changes…</span>
                </div>
                <div className="mt-4 space-y-2.5">
                  <div className="h-3 w-3/5 rounded bg-hover/80" />
                  <div className="h-3 w-4/5 rounded bg-hover/60" />
                  <div className="h-3 w-2/5 rounded bg-hover/40" />
                </div>
              </>
            ) : pull.bodyHTML ? (
              <Markdown html={pull.bodyHTML} />
            ) : (
              <span className="text-fg-3">No description provided.</span>
            )}
          </div>

          {!partial && hasSide && (
            <div className="flex min-w-0 flex-col gap-7 @[996px]:col-start-2 @[996px]:row-start-1 @[996px]:row-span-2">
              {pull.stack && (
                <Section title="Stack">
                  <StackList
                    stack={pull.stack}
                    currentNumber={pull.number}
                    owner={pull.owner}
                    repo={pull.repo}
                  />
                </Section>
              )}
              {showReviewers && (
                <Section title="Reviewers">
                  <div className="flex flex-wrap gap-2">
                    {pull.reviewers.map((entry) => {
                      const { reviewer, state } = entry;
                      const approvalIsGreen = reviewerApprovalIsGreen(
                        entry,
                        pull.headRefOid,
                        pull.reviewDecision,
                        reviewReadyRules,
                      );
                      const staleApproval = state === "APPROVED" && !approvalIsGreen;
                      const loginKey = reviewer.login.toLowerCase();
                      const summary = commentsByReviewer.get(loginKey);
                      const openCount = summary?.openThreads.length ?? 0;
                      const hasComments = Boolean(summary && (openCount > 0 || summary.approvalNote !== null));
                      const helpParts: string[] = [];
                      if (staleApproval) helpParts.push("Approved an earlier commit");
                      if (openCount > 0) helpParts.push(`${openCount} open ${openCount === 1 ? "comment" : "comments"}`);
                      if (summary?.approvalNote) helpParts.push(`“${summary.approvalNote.text}”`);
                      const tooltip = helpParts.length > 0 ? helpParts.join(" · ") : undefined;
                      const pillKey = entry.teamSlug ? `team:${entry.teamSlug}` : reviewer.login;
                      const isShowingComments = openReviewerComments === loginKey;

                      const pillInner = (
                        <>
                          <Avatar src={reviewer.avatarUrl} name={reviewer.login} size={18} />
                          <span className="font-medium">{reviewer.login}</span>
                          <ReviewStateIcon state={state} size={12} muted={staleApproval} />
                          <span className="text-fg-2">{state ? REVIEWER_LABEL[state] : "Review requested"}</span>
                          {hasComments && (
                            <span
                              className={cn(
                                "ml-0.5 inline-flex items-center gap-0.5 text-[11px] tabular-nums",
                                openCount > 0 ? "font-medium text-warn" : "text-fg-2",
                              )}
                            >
                              <MessageSquare size={11} />
                              {openCount > 0 && <span>{openCount}</span>}
                            </span>
                          )}
                        </>
                      );

                      if (hasComments && summary) {
                        return (
                          <div
                            key={pillKey}
                            ref={isShowingComments ? reviewerCommentsRoot : undefined}
                            className="relative"
                          >
                            <button
                              type="button"
                              title={tooltip}
                              aria-expanded={isShowingComments}
                              onClick={() => setOpenReviewerComments((cur) => (cur === loginKey ? null : loginKey))}
                              onContextMenu={(event) => {
                                if (!canEditReviewers) return;
                                event.preventDefault();
                                setReviewerMenu({ at: { x: event.clientX, y: event.clientY }, entry });
                              }}
                              className={cn(
                                "flex h-7 items-center gap-1.5 rounded-full border border-line pr-2.5 pl-1 hover:bg-hover",
                                isShowingComments && "bg-hover",
                              )}
                            >
                              {pillInner}
                            </button>
                            {isShowingComments && (
                              <div className="absolute right-0 z-30 mt-1.5 w-[340px] rounded-lg border border-line bg-raised p-3 shadow-popover">
                                <MergeCommentsCallout
                                  comments={{
                                    approvalNotes: summary.approvalNote ? [summary.approvalNote] : [],
                                    openThreads: summary.openThreads,
                                  }}
                                  titleOverride={`${reviewer.login}'s comments`}
                                  onOpenThread={(thread) => {
                                    setOpenReviewerComments(null);
                                    onOpenThread(thread);
                                  }}
                                />
                              </div>
                            )}
                          </div>
                        );
                      }

                      return (
                        <span
                          key={pillKey}
                          title={tooltip}
                          onContextMenu={(event) => {
                            if (!canEditReviewers) return;
                            event.preventDefault();
                            setReviewerMenu({ at: { x: event.clientX, y: event.clientY }, entry });
                          }}
                          className="flex h-7 items-center gap-1.5 rounded-full border border-line pr-2.5 pl-1"
                        >
                          {pillInner}
                        </span>
                      );
                    })}
                    {reviewBots.map((bot) => {
                      const status = botReviewStatus(
                        bot,
                        pull.headRefOid,
                        pull.reviewDecision,
                        reviewReadyRules.bots,
                      );
                      const stale = bot.status === "success" && status !== "success";
                      const text = reviewText(bot.text);
                      const content = (
                        <>
                          <BotFace bot={bot} size={18} />
                          <span className="font-medium">{bot.name}</span>
                          {!(status === "neutral" && text.startsWith("👍")) && <BotStatusIcon status={status} />}
                          <span className="truncate text-fg-2">{text}</span>
                        </>
                      );
                      return bot.url ? (
                        <a
                          key={bot.id}
                          href={bot.url}
                          target="_blank"
                          rel="noopener noreferrer"
                          title={stale ? "Reviewed an earlier commit — open on GitHub" : "Open the review on GitHub"}
                          className="flex h-7 max-w-full items-center gap-1.5 rounded-full border border-line pr-2.5 pl-1 hover:bg-hover"
                        >
                          {content}
                        </a>
                      ) : (
                        <span
                          key={bot.id}
                          title={stale ? "Reviewed an earlier commit" : undefined}
                          className="flex h-7 max-w-full items-center gap-1.5 rounded-full border border-line pr-2.5 pl-1"
                        >
                          {content}
                        </span>
                      );
                    })}
                    {canEditReviewers && onRequestReviewer && (
                      <div ref={addReviewerRoot} className="relative">
                        <button
                          type="button"
                          onClick={() => setAddingReviewer((open) => !open)}
                          title="Add reviewer"
                          aria-label="Add reviewer"
                          aria-expanded={addingReviewer}
                          aria-haspopup="dialog"
                          className={cn(
                            "flex h-7 items-center justify-center gap-1 rounded-full border border-dashed border-line text-fg-2 hover:bg-hover hover:text-fg",
                            noReviewersYet ? "px-2.5" : "w-7",
                            addingReviewer && "bg-active text-fg",
                          )}
                        >
                          <Plus size={12} />
                          {noReviewersYet && <span>Add reviewer</span>}
                        </button>
                        {addingReviewer && (
                          <div
                            role="dialog"
                            aria-label="Add reviewer"
                            className="absolute top-full right-0 z-30 mt-1.5 w-[340px] rounded-xl bg-raised p-3 text-[13px] shadow-popover"
                          >
                            <AddReviewerPicker
                              pull={pull}
                              onRequest={onRequestReviewer}
                              onClose={() => setAddingReviewer(false)}
                            />
                          </div>
                        )}
                      </div>
                    )}
                  </div>
                  {reviewerMenu && onRequestReviewer && onRemoveReviewer && (
                    <ContextMenu
                      at={reviewerMenu.at}
                      items={reviewerMenuItems(reviewerMenu.entry, { onRequestReviewer, onRemoveReviewer })}
                      label={`${reviewerMenu.entry.reviewer.login} reviewer options`}
                      onClose={() => setReviewerMenu(null)}
                    />
                  )}
                </Section>
              )}

              {pull.checks.length > 0 && (
                <Section title="Checks" count={pull.checks.length}>
                  <ChecksList pull={pull} className="max-h-56" />
                </Section>
              )}

              {otherBots.length > 0 && (
                <Section title="Automated">
                  <BotList bots={otherBots} />
                </Section>
              )}
            </div>
          )}

          {!partial && (
          <div className="min-w-0 @[996px]:col-start-1 @[996px]:row-start-2">
            <Section title="Timeline">
              <div className="flex flex-col">
                {pull.activity.map((entry, index) => (
                  <ActivityItem
                    key={entry.id}
                    entry={entry}
                    isFirst={index === 0}
                    isLast={index === pull.activity.length - 1}
                    threads={pull.threads}
                    hasPendingReview={Boolean(pull.pendingReviewId)}
                    onOpenComments={onOpenComments}
                    onOpenCommits={onOpenCommits}
                    onComment={onComment}
                    onReply={onReply}
                    onReact={onReact ? (id, content, reacted) => void onReact(id, content, reacted) : undefined}
                    onEdit={onEditComment}
                    onDelete={onDeleteComment}
                    isDeletingComment={isDeletingComment}
                    onOpenThread={(threadId) => {
                      const thread = pull.threads.find((t) => t.id === threadId);
                      if (thread) onOpenThread(thread);
                    }}
                  />
                ))}
                <div className={cn("mt-2.5", pull.activity.length > 0 && "pl-6")}>
                  <CommentBox draftKey={`comment:${pull.owner}/${pull.repo}#${pull.number}`} onSubmit={onComment} />
                </div>
              </div>
            </Section>
          </div>
          )}
        </div>
      </div>
    </div>
  );
}
