"use client";

import { ArrowRight, Check, CircleDot, ExternalLink, Minus, TriangleAlert, X } from "lucide-react";
import { useMemo, useState } from "react";

import {
  Avatar,
  CheckIcon,
  DiffStat,
  PullStateIcon,
  ReviewStateIcon,
} from "@/components/ui";
import type { BotStatus, PullDetail, ReviewState, ReviewThread } from "@/lib/github/types";
import { timeAgoPhrase } from "@/lib/util";

import { excerpt, Markdown } from "./thread";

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

function BotStatusIcon({ status }: { status: BotStatus }) {
  const props = { size: 13, "aria-label": status };
  if (status === "success") return <Check {...props} className="shrink-0 text-add" />;
  if (status === "failure") return <X {...props} className="shrink-0 text-del" />;
  if (status === "warning") return <TriangleAlert {...props} className="shrink-0 text-warn" />;
  if (status === "pending") return <CircleDot {...props} className="shrink-0 text-warn" />;
  return <Minus {...props} className="shrink-0 text-fg-3" />;
}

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

interface OverviewProps {
  pull: PullDetail;
  onOpenThread: (thread: ReviewThread) => void;
}

/** The pull request's description, status and discussion: what to read before the code. */
export function Overview({ pull, onOpenThread }: OverviewProps) {
  const [showResolved, setShowResolved] = useState(false);

  const openThreads = pull.threads.filter((thread) => !thread.isResolved);
  const resolvedCount = pull.threads.length - openThreads.length;
  const listedThreads = showResolved ? pull.threads : openThreads;

  // Failing and running checks first: they are the ones that need attention.
  const checks = useMemo(() => {
    const rank = (state: string | null) =>
      state === "FAILURE" || state === "ERROR" ? 0 : state === "SUCCESS" ? 2 : 1;
    return [...pull.checks].sort((a, b) => rank(a.state) - rank(b.state));
  }, [pull.checks]);
  const passing = pull.checks.filter((check) => check.state === "SUCCESS").length;

  const activity = useMemo(() => {
    const entries = [
      ...pull.comments.map((comment) => ({
        id: comment.id,
        author: comment.author,
        at: comment.createdAt,
        verb: "commented",
        bodyHTML: comment.bodyHTML,
      })),
      ...pull.reviews
        .filter((review) => review.submittedAt && (review.bodyHTML || review.state !== "COMMENTED"))
        .map((review) => ({
          id: review.id,
          author: review.author,
          at: review.submittedAt!,
          verb: REVIEW_VERB[review.state],
          bodyHTML: review.bodyHTML,
        })),
    ];
    return entries.sort((a, b) => a.at.localeCompare(b.at));
  }, [pull.comments, pull.reviews]);

  return (
    <div className="h-full overflow-y-auto bg-bg">
      <div className="mx-auto max-w-[820px] px-8 py-8">
        <div className="flex items-center gap-2 text-fg-2">
          <span className="flex h-6 items-center gap-1.5 rounded-full border border-line px-2 text-xs font-medium">
            <PullStateIcon state={pull.state} isDraft={pull.isDraft} size={13} />
            {stateLabel(pull)}
          </span>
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
          <span title={new Date(pull.updatedAt).toLocaleString()}>updated {timeAgoPhrase(pull.updatedAt)}</span>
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

        {checks.length > 0 && (
          <Section title="Checks" count={checks.length}>
            <div className="overflow-hidden rounded-lg border border-line">
              <div className="flex h-8 items-center gap-2 border-b border-line-soft bg-panel px-3 text-fg-2">
                <CheckIcon state={pull.checkState} />
                {passing} of {checks.length} passing
              </div>
              <div className="max-h-56 divide-y divide-line-soft overflow-y-auto">
                {checks.map((check, index) => (
                  <a
                    key={`${check.name}:${index}`}
                    href={check.url ?? undefined}
                    target="_blank"
                    rel="noopener noreferrer"
                    className="flex h-7 items-center gap-2 px-3 hover:bg-hover"
                  >
                    <CheckIcon state={check.state} />
                    <span className="truncate">{check.name}</span>
                  </a>
                ))}
              </div>
            </div>
          </Section>
        )}

        {pull.bots.length > 0 && (
          <Section title="Automated">
            <div className="divide-y divide-line-soft overflow-hidden rounded-lg border border-line">
              {pull.bots.map((bot) => (
                <div key={bot.id} className="flex min-h-8 flex-wrap items-center gap-x-2 gap-y-0.5 px-3 py-1.5">
                  <Avatar src={bot.avatarUrl} name={bot.name} size={16} />
                  <span className="shrink-0 font-medium">{bot.name}</span>
                  <BotStatusIcon status={bot.status} />
                  <span className="selectable text-fg-2">{bot.text}</span>
                  <span className="ml-auto flex shrink-0 flex-wrap items-center justify-end gap-x-3">
                    {bot.links.map((link) => (
                      <a
                        key={link.url}
                        href={link.url}
                        target="_blank"
                        rel="noopener noreferrer"
                        className="text-accent hover:underline"
                      >
                        {link.label}
                      </a>
                    ))}
                    <span className="text-fg-3" title={new Date(bot.at).toLocaleString()}>
                      {timeAgoPhrase(bot.at)}
                    </span>
                    {bot.url && (
                      <a
                        href={bot.url}
                        target="_blank"
                        rel="noopener noreferrer"
                        title="Open the full comment on GitHub"
                        className="text-fg-3 hover:text-fg"
                      >
                        <ExternalLink size={12} />
                      </a>
                    )}
                  </span>
                </div>
              ))}
            </div>
          </Section>
        )}

        {pull.threads.length > 0 && (
          <Section title="Conversations" count={openThreads.length}>
            <div className="overflow-hidden rounded-lg border border-line">
              <div className="divide-y divide-line-soft">
                {listedThreads.map((thread) => {
                  const first = thread.comments[0];
                  return (
                    <button
                      key={thread.id}
                      type="button"
                      onClick={() => onOpenThread(thread)}
                      className="flex w-full flex-col gap-0.5 px-3 py-2 text-left hover:bg-hover"
                    >
                      <span className="flex items-center gap-2 font-mono text-[11px] text-fg-2">
                        {thread.isResolved && <Check size={11} className="shrink-0 text-add" />}
                        <span className="truncate">
                          {thread.path}
                          {thread.line !== null && `:${thread.line}`}
                        </span>
                        {thread.isOutdated && (
                          <span className="shrink-0 rounded bg-active px-1 font-sans">Outdated</span>
                        )}
                        {thread.comments.some((comment) => comment.isPending) && (
                          <span className="shrink-0 rounded bg-warn-bg px-1 font-sans text-warn">Pending</span>
                        )}
                        <span className="ml-auto shrink-0 font-sans text-fg-3">
                          {thread.comments.length > 1 && `${thread.comments.length} comments`}
                        </span>
                      </span>
                      {first && (
                        <span className="truncate">
                          <span className="font-medium">{first.author?.login ?? "ghost"}</span>{" "}
                          <span className="text-fg-2">{excerpt(first)}</span>
                        </span>
                      )}
                    </button>
                  );
                })}
                {listedThreads.length === 0 && (
                  <div className="px-3 py-2 text-fg-3">Every conversation is resolved.</div>
                )}
              </div>
              {resolvedCount > 0 && (
                <button
                  type="button"
                  onClick={() => setShowResolved((value) => !value)}
                  className="h-7 w-full border-t border-line-soft bg-panel px-3 text-left text-fg-2 hover:text-fg"
                >
                  {showResolved ? "Hide" : "Show"} {resolvedCount} resolved
                </button>
              )}
            </div>
          </Section>
        )}

        {activity.length > 0 && (
          <Section title="Activity" count={activity.length}>
            <div className="flex flex-col gap-3">
              {activity.map((entry) => (
                <div key={entry.id} className="rounded-lg border border-line">
                  <div className="flex h-8 items-center gap-2 px-3 text-fg-2">
                    <Avatar src={entry.author?.avatarUrl} name={entry.author?.login ?? "ghost"} size={16} />
                    <span className="font-medium text-fg">{entry.author?.login ?? "ghost"}</span>
                    <span>{entry.verb}</span>
                    <span className="text-fg-3" title={new Date(entry.at).toLocaleString()}>
                      {timeAgoPhrase(entry.at)}
                    </span>
                  </div>
                  {entry.bodyHTML && (
                    <div className="border-t border-line-soft px-3 py-2.5">
                      <Markdown html={entry.bodyHTML} />
                    </div>
                  )}
                </div>
              ))}
            </div>
          </Section>
        )}
      </div>
    </div>
  );
}
