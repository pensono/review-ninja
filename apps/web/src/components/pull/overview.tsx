"use client";

import { ArrowRight, Check, ChevronDown, ChevronRight, ExternalLink, RefreshCw, X } from "lucide-react";
import { useState } from "react";

import {
  Ago,
  Avatar,
  ContextMenu,
  DiffStat,
  type MenuItem,
  PullStateIcon,
  ReviewStateIcon,
  SlowSwap,
  useAnchoredMenu,
} from "@/components/ui";
import { collapsedByDefault } from "@/lib/github/activity";
import { CODEX_LOGIN } from "@/lib/github/bots";
import type { ActivityEntry, ActivityKind, PullDetail, ReviewState, ReviewThread } from "@/lib/github/types";
import { cn } from "@/lib/util";

import { BotList, ChecksList } from "./status";
import { CommentBox, excerpt, Markdown } from "./thread";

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

function stateLabel(pull: PullDetail): string {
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
    <section className="mt-7">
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
    case "comment":
      return "commented";
    case "review":
      return replyOnly ? "replied" : REVIEW_VERB[kind.state];
    case "push":
      return `pushed ${kind.commits.length} ${kind.commits.length === 1 ? "commit" : "commits"}`;
    case "force-push":
      return "force-pushed";
  }
}

function splitPath(path: string): { dir: string; file: string } {
  const slash = path.lastIndexOf("/");
  if (slash === -1) return { dir: "", file: path };
  return { dir: path.slice(0, slash + 1), file: path.slice(slash + 1) };
}

/** A post, push or force push on the vertical timeline rail. Compact events sit lightly beside the rail; open posts render as cards. */
function ActivityItem({
  entry,
  isFirst,
  isLast,
  onOpenThread,
  onOpenCommits,
}: {
  entry: ActivityEntry;
  isFirst: boolean;
  isLast: boolean;
  onOpenThread: (threadId: string) => void;
  onOpenCommits: (oids: string[]) => void;
}) {
  const [open, setOpen] = useState(() => !collapsedByDefault(entry));
  const { kind } = entry;
  const inline = kind.type === "review" ? kind.inline : [];
  const reviewState = kind.type === "review" ? kind.state : null;
  const isVerdict = reviewState === "APPROVED" || reviewState === "CHANGES_REQUESTED";
  const showsIconNode = isVerdict || kind.type === "force-push";
  const expandable = !!entry.bodyHTML || kind.type === "push" || inline.length > 0;
  const isCard = open && (!!entry.bodyHTML || inline.length > 0);
  const replyOnly =
    reviewState === "COMMENTED" && !entry.bodyHTML && inline.length > 0 && inline.every((item) => item.replyTo !== null);
  const author = entry.author?.login ?? "ghost";
  let collapsedText = "";
  if (!open && entry.bodyHTML) collapsedText = excerpt(entry);
  else if (!open && kind.type === "push" && kind.commits.length === 1) collapsedText = kind.commits[0].headline;

  const inlineCountLabel =
    kind.type === "review" && kind.inlineComments > 0
      ? replyOnly
        ? `${kind.inlineComments} ${kind.inlineComments === 1 ? "reply" : "replies"}`
        : `${kind.inlineComments} inline ${kind.inlineComments === 1 ? "comment" : "comments"}`
      : null;

  const railNode = (() => {
    if (kind.type === "force-push") {
      return (
        <span className="relative z-10 mt-[5px] flex size-[22px] items-center justify-center rounded-full border border-warn/40 bg-bg text-warn">
          <RefreshCw size={11} />
        </span>
      );
    }
    if (reviewState === "APPROVED") {
      return (
        <span className="relative z-10 mt-[5px] flex size-[22px] items-center justify-center rounded-full border border-add/35 bg-add-bg text-add">
          <Check size={12} strokeWidth={2.5} />
        </span>
      );
    }
    if (reviewState === "CHANGES_REQUESTED") {
      return (
        <span className="relative z-10 mt-[5px] flex size-[22px] items-center justify-center rounded-full border border-del/35 bg-del-bg text-del">
          <X size={12} strokeWidth={2.5} />
        </span>
      );
    }
    return (
      <span className="relative z-10 mt-[5px] flex size-[22px] items-center justify-center rounded-full bg-bg ring-1 ring-line">
        <Avatar src={entry.author?.avatarUrl} name={author} size={22} invertInDark={author === CODEX_LOGIN} />
      </span>
    );
  })();

  const headerContent = (inCard: boolean) => (
    <>
      {expandable && (
        <ChevronRight
          size={12}
          aria-hidden
          className={cn("-ml-0.5 shrink-0 text-fg-3 transition-transform", open && "rotate-90")}
        />
      )}
      {showsIconNode && (
        <Avatar src={entry.author?.avatarUrl} name={author} size={16} invertInDark={author === CODEX_LOGIN} />
      )}
      <span className="shrink-0 font-medium text-fg">{author}</span>
      <span
        className={cn(
          "shrink-0",
          reviewState === "APPROVED" && "font-medium text-add",
          reviewState === "CHANGES_REQUESTED" && "font-medium text-del",
        )}
      >
        {activityVerb(kind, replyOnly)}
      </span>
      {kind.type === "force-push" && (
        <span className="shrink-0 rounded bg-active px-1.5 py-0.5 font-mono text-[11px] text-fg-2">
          {kind.before ?? "?"} → {kind.after ?? "?"}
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
      {!collapsedText && <span className="min-w-0 flex-1" />}
      {inlineCountLabel && <span className="shrink-0 text-xs text-fg-3">{inlineCountLabel}</span>}
      {entry.hiddenReason !== null && (
        <span className="shrink-0 rounded bg-active px-1.5 py-0.5 text-[11px]">
          {entry.hiddenReason ? `Hidden as ${entry.hiddenReason}` : "Hidden"}
        </span>
      )}
      {entry.automated && <span className="shrink-0 rounded bg-active px-1.5 py-0.5 text-[11px]">Bot</span>}
      {inCard && (
        <span className="shrink-0 text-xs text-fg-3" title={new Date(entry.at).toLocaleString()}>
          <Ago at={entry.at} phrase />
        </span>
      )}
    </>
  );

  return (
    <div className={cn("relative flex gap-2.5", !isLast && (isCard ? "pb-2.5" : "pb-1"))}>
      <div className="relative flex w-6 shrink-0 justify-center">
        {!isFirst && <span aria-hidden className="absolute top-0 left-1/2 h-4 w-px -translate-x-1/2 bg-line" />}
        {!isLast && <span aria-hidden className="absolute top-4 bottom-0 left-1/2 w-px -translate-x-1/2 bg-line" />}
        {railNode}
      </div>

      <div className="min-w-0 flex-1">
        {isCard ? (
          <div className="overflow-hidden rounded-lg border border-line bg-bg">
            <button
              type="button"
              aria-expanded={open}
              onClick={() => setOpen(false)}
              className={cn(
                "flex h-8 w-full items-center gap-2 px-3 text-left text-fg-2 hover:bg-hover",
                reviewState === "APPROVED"
                  ? "bg-add-bg/45"
                  : reviewState === "CHANGES_REQUESTED"
                    ? "bg-del-bg/45"
                    : "bg-panel",
              )}
            >
              {headerContent(true)}
            </button>
            {entry.bodyHTML && (
              <div className="border-t border-line-soft px-3.5 py-3">
                <Markdown html={entry.bodyHTML} />
              </div>
            )}
            {inline.length > 0 && (
              <div className="divide-y divide-line-soft border-t border-line-soft">
                {inline.map(({ threadId, path, line, replyTo, comment, isResolved, isOutdated }) => {
                  const { dir, file } = splitPath(path);
                  return (
                    <div key={comment.id} className="px-3.5 py-2.5">
                      <button
                        type="button"
                        onClick={() => onOpenThread(threadId)}
                        title={`Open ${path}`}
                        className="mb-1.5 flex w-full items-center gap-2 text-left text-[11.5px] hover:text-fg"
                      >
                        <span className="flex min-w-0 items-baseline font-mono">
                          {dir && <span className="truncate text-fg-3">{dir}</span>}
                          <span className="shrink-0 font-medium text-fg-2">
                            {file}
                            {line !== null && `:${line}`}
                          </span>
                        </span>
                        {replyTo && <span className="shrink-0 text-[11px] text-fg-3">replying to {replyTo}</span>}
                        <span className="min-w-0 flex-1" />
                        {isResolved && (
                          <span className="flex shrink-0 items-center gap-1 text-[11px] text-fg-3">
                            <Check size={11} className="text-add" />
                            Resolved
                          </span>
                        )}
                        {isOutdated && <span className="shrink-0 rounded bg-active px-1 text-[11px]">Outdated</span>}
                      </button>
                      <Markdown html={comment.bodyHTML} />
                    </div>
                  );
                })}
              </div>
            )}
          </div>
        ) : (
          <div className="flex flex-col gap-1">
            <div className="flex items-center rounded-md transition-colors hover:bg-hover/60">
              {expandable ? (
                <button
                  type="button"
                  aria-expanded={open}
                  onClick={() => setOpen((value) => !value)}
                  className="flex h-8 min-w-0 flex-1 items-center gap-2 rounded-md px-2 text-left text-fg-2"
                >
                  {headerContent(false)}
                </button>
              ) : (
                <div className="flex h-8 min-w-0 flex-1 items-center gap-2 px-2 text-fg-2">
                  {headerContent(false)}
                </div>
              )}
              {kind.type === "push" && (
                <button
                  type="button"
                  onClick={() => onOpenCommits(kind.commits.map((commit) => commit.oid))}
                  className="mr-2 h-6 shrink-0 rounded bg-hover px-2 text-[11.5px] text-fg-2 hover:bg-active hover:text-fg"
                >
                  View changes
                </button>
              )}
              <span className="shrink-0 pr-2 text-xs text-fg-3" title={new Date(entry.at).toLocaleString()}>
                <Ago at={entry.at} phrase />
              </span>
            </div>
            {open && kind.type === "push" && (
              <div className="mb-1 overflow-hidden rounded-lg border border-line-soft bg-panel/50 py-1">
                {kind.commits.map((commit) => (
                  <div key={commit.oid} className="group/commit flex h-6 items-center hover:bg-hover">
                    <button
                      type="button"
                      title="View this commit's changes"
                      onClick={() => onOpenCommits([commit.oid])}
                      className="flex h-full min-w-0 flex-1 items-center gap-2 pl-3 text-left"
                    >
                      <code className="shrink-0 font-mono text-[11px] text-fg-3">{commit.shortOid}</code>
                      <span className="truncate">{commit.headline}</span>
                      <span className="ml-auto shrink-0 text-xs text-fg-3" title={new Date(commit.at).toLocaleString()}>
                        <Ago at={commit.at} phrase />
                      </span>
                    </button>
                    <a
                      href={commit.url}
                      target="_blank"
                      rel="noopener noreferrer"
                      aria-label="Open on GitHub"
                      title="Open on GitHub"
                      className="flex h-full w-8 shrink-0 items-center justify-center text-fg-3 opacity-0 group-hover/commit:opacity-100 hover:text-fg focus-visible:opacity-100"
                    >
                      <ExternalLink size={12} />
                    </a>
                  </div>
                ))}
              </div>
            )}
          </div>
        )}
      </div>
    </div>
  );
}

interface OverviewProps {
  pull: PullDetail;
  onOpenThread: (thread: ReviewThread) => void;
  /** Shows the changes of the run of commits that holds them all. */
  onOpenCommits: (oids: string[]) => void;
  onComment: (body: string) => Promise<void>;
  /** Closing it or changing whether it is a draft, opened from its state; plain text without any. */
  stateMenu: MenuItem[];
  /** A change from `stateMenu` is slow to reach GitHub. */
  stateSlow: boolean;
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
export function Overview({ pull, onOpenThread, onOpenCommits, onComment, stateMenu, stateSlow }: OverviewProps) {
  return (
    <div className="h-full overflow-y-auto bg-bg">
      <div className="mx-auto max-w-[820px] px-8 pt-8 pb-[50vh]">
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

        <h1 className="selectable mt-3 text-[22px] leading-tight font-semibold">{pull.title}</h1>

        <div className="mt-2 flex flex-wrap items-center gap-x-2 gap-y-1 text-fg-2">
          {pull.author && <Avatar src={pull.author.avatarUrl} name={pull.author.login} size={16} />}
          <span className="font-medium text-fg">{pull.author?.login ?? "ghost"}</span>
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
        </div>

        <div className="mt-6 rounded-lg border border-line p-4">
          {pull.bodyHTML ? (
            <Markdown html={pull.bodyHTML} />
          ) : (
            <span className="text-fg-3">No description provided.</span>
          )}
        </div>

        {pull.reviewers.length > 0 && (
          <Section title="Reviewers">
            <div className="flex flex-wrap gap-2">
              {pull.reviewers.map(({ reviewer, state }) => (
                <span
                  key={reviewer.login}
                  className="flex h-7 items-center gap-1.5 rounded-full border border-line pr-2.5 pl-1"
                >
                  <Avatar src={reviewer.avatarUrl} name={reviewer.login} size={18} />
                  <span className="font-medium">{reviewer.login}</span>
                  <ReviewStateIcon state={state} size={12} />
                  <span className="text-fg-2">{state ? REVIEWER_LABEL[state] : "Review requested"}</span>
                </span>
              ))}
            </div>
          </Section>
        )}

        {pull.checks.length > 0 && (
          <Section title="Checks" count={pull.checks.length}>
            <ChecksList pull={pull} className="max-h-56" />
          </Section>
        )}

        {pull.bots.length > 0 && (
          <Section title="Automated">
            <BotList bots={pull.bots} />
          </Section>
        )}

        <Section title="Timeline">
          <div className="flex flex-col">
            {pull.activity.map((entry, index) => (
              <ActivityItem
                key={entry.id}
                entry={entry}
                isFirst={index === 0}
                isLast={index === pull.activity.length - 1}
                onOpenCommits={onOpenCommits}
                onOpenThread={(threadId) => {
                  const thread = pull.threads.find((t) => t.id === threadId);
                  if (thread) onOpenThread(thread);
                }}
              />
            ))}
            <div className="mt-3">
              <CommentBox draftKey={`comment:${pull.owner}/${pull.repo}#${pull.number}`} onSubmit={onComment} />
            </div>
          </div>
        </Section>
      </div>
    </div>
  );
}
