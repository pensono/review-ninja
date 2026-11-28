"use client";

import { ArrowRight, Check, ChevronDown, ChevronRight, ExternalLink } from "lucide-react";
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

function activityVerb(kind: ActivityKind): string {
  switch (kind.type) {
    case "comment":
      return "commented";
    case "review":
      return REVIEW_VERB[kind.state];
    case "push":
      return `pushed ${kind.commits.length} ${kind.commits.length === 1 ? "commit" : "commits"}`;
    case "force-push":
      return "force-pushed";
  }
}

/** A post, push or force push; the header toggles whatever it has to show. */
function ActivityItem({
  entry,
  onOpenThread,
  onOpenCommits,
}: {
  entry: ActivityEntry;
  onOpenThread: (threadId: string) => void;
  onOpenCommits: (oids: string[]) => void;
}) {
  const [open, setOpen] = useState(() => !collapsedByDefault(entry));
  const { kind } = entry;
  const inline = kind.type === "review" ? kind.inline : [];
  const expandable = !!entry.bodyHTML || kind.type === "push" || inline.length > 0;
  const author = entry.author?.login ?? "ghost";
  let collapsedText = "";
  if (!open && entry.bodyHTML) collapsedText = excerpt(entry);
  else if (!open && kind.type === "push" && kind.commits.length === 1) collapsedText = kind.commits[0].headline;

  const header = (
    <>
      <ChevronRight
        size={12}
        aria-hidden
        className={cn("-ml-1 shrink-0 text-fg-3", open && "rotate-90", !expandable && "invisible")}
      />
      <Avatar src={entry.author?.avatarUrl} name={author} size={16} invertInDark={author === CODEX_LOGIN} />
      <span className="shrink-0 font-medium text-fg">{author}</span>
      <span className="shrink-0">{activityVerb(kind)}</span>
      {kind.type === "force-push" && (
        <span className="shrink-0 font-mono text-[11px]">
          {kind.before ?? "?"} → {kind.after ?? "?"}
        </span>
      )}
      <span className="shrink-0 text-fg-3" title={new Date(entry.at).toLocaleString()}>
        <Ago at={entry.at} phrase />
      </span>
      <span className="min-w-0 flex-1 truncate text-fg-3">{collapsedText}</span>
      {kind.type === "review" && kind.inlineComments > 0 && (
        <span className="shrink-0 text-fg-3">
          {kind.inlineComments} inline {kind.inlineComments === 1 ? "comment" : "comments"}
        </span>
      )}
      {entry.hiddenReason !== null && (
        <span className="shrink-0 rounded bg-active px-1 text-[11px]">
          {entry.hiddenReason ? `Hidden as ${entry.hiddenReason}` : "Hidden"}
        </span>
      )}
      {entry.automated && <span className="shrink-0 rounded bg-active px-1 text-[11px]">Bot</span>}
    </>
  );

  return (
    <div className="rounded-lg border border-line">
      <div className="flex items-center">
        {expandable ? (
          <button
            type="button"
            aria-expanded={open}
            onClick={() => setOpen((value) => !value)}
            className="flex h-8 min-w-0 flex-1 items-center gap-2 rounded-lg px-3 text-left text-fg-2 hover:bg-hover"
          >
            {header}
          </button>
        ) : (
          <div className="flex h-8 min-w-0 flex-1 items-center gap-2 px-3 text-fg-2">{header}</div>
        )}
        {kind.type === "push" && (
          <button
            type="button"
            onClick={() => onOpenCommits(kind.commits.map((commit) => commit.oid))}
            className="mr-1.5 h-6 shrink-0 rounded px-2 text-xs text-fg-2 hover:bg-hover hover:text-fg"
          >
            View changes
          </button>
        )}
      </div>
      {open && entry.bodyHTML && (
        <div className="border-t border-line-soft px-3 py-2.5">
          <Markdown html={entry.bodyHTML} />
        </div>
      )}
      {open && inline.length > 0 && (
        <div className="divide-y divide-line-soft border-t border-line-soft">
          {inline.map(({ threadId, path, line, replyTo, comment, isResolved, isOutdated }) => (
            <div key={comment.id} className="px-3 py-2.5">
              <button
                type="button"
                onClick={() => onOpenThread(threadId)}
                title="Open in the file"
                className="mb-1.5 flex max-w-full items-center gap-2 font-mono text-[11px] text-fg-2 hover:text-fg"
              >
                <span className="truncate">
                  {path}
                  {line !== null && `:${line}`}
                </span>
                {replyTo && <span className="shrink-0 font-sans text-fg-3">replying to {replyTo}</span>}
                {isResolved && (
                  <span className="flex shrink-0 items-center gap-1 font-sans text-fg-3">
                    <Check size={11} className="text-add" />
                    Resolved
                  </span>
                )}
                {isOutdated && <span className="shrink-0 rounded bg-active px-1 font-sans">Outdated</span>}
              </button>
              <Markdown html={comment.bodyHTML} />
            </div>
          ))}
        </div>
      )}
      {open && kind.type === "push" && (
        <div className="border-t border-line-soft py-1">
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
                <span className="ml-auto shrink-0 text-fg-3" title={new Date(commit.at).toLocaleString()}>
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

        <Section title="Activity">
          <div className="flex flex-col gap-2">
            {pull.activity.map((entry) => (
              <ActivityItem
                key={entry.id}
                entry={entry}
                onOpenCommits={onOpenCommits}
                onOpenThread={(threadId) => {
                  const thread = pull.threads.find((t) => t.id === threadId);
                  if (thread) onOpenThread(thread);
                }}
              />
            ))}
            <div className="mt-2">
              <CommentBox draftKey={`comment:${pull.owner}/${pull.repo}#${pull.number}`} onSubmit={onComment} />
            </div>
          </div>
        </Section>
      </div>
    </div>
  );
}
