"use client";

import { Check, CircleDot, ExternalLink, Minus, TriangleAlert, X } from "lucide-react";
import { useMemo } from "react";

import { BOT_LOGOS } from "@/components/logos";
import { Ago, Avatar, CheckIcon, ReviewStateIcon, reviewDecisionLabel } from "@/components/ui";
import type { BotStatus, BotSummary, PullDetail, ReviewState } from "@/lib/github/types";
import { cn } from "@/lib/util";

export function BotStatusIcon({ status }: { status: BotStatus }) {
  const props = { size: 13, "aria-label": status };
  if (status === "success") return <Check {...props} className="shrink-0 text-add" />;
  if (status === "failure") return <X {...props} className="shrink-0 text-del" />;
  if (status === "warning") return <TriangleAlert {...props} className="shrink-0 text-warn" />;
  if (status === "pending") return <CircleDot {...props} className="shrink-0 text-warn" />;
  return <Minus {...props} className="shrink-0 text-fg-3" />;
}

export function passingChecks(pull: PullDetail): number {
  return pull.checks.filter((check) => check.state === "SUCCESS").length;
}

/** The pull request's checks, failing and running ones first since they need attention. */
export function ChecksList({ pull, className }: { pull: PullDetail; className?: string }) {
  const checks = useMemo(() => {
    const rank = (state: string | null) =>
      state === "FAILURE" || state === "ERROR" ? 0 : state === "SUCCESS" ? 2 : 1;
    return [...pull.checks].sort((a, b) => rank(a.state) - rank(b.state));
  }, [pull.checks]);

  return (
    <div className="overflow-hidden rounded-lg border border-line">
      <div className="flex h-8 items-center gap-2 border-b border-line-soft bg-panel px-3 text-fg-2">
        <CheckIcon state={pull.checkState} />
        {passingChecks(pull)} of {checks.length} passing
      </div>
      <div className={cn("divide-y divide-line-soft overflow-y-auto", className)}>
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
  );
}

function TimeAgo({ at, className }: { at: string; className?: string }) {
  return (
    <span className={cn("text-fg-3", className)} title={new Date(at).toLocaleString()}>
      <Ago at={at} phrase />
    </span>
  );
}

/** Automations whose popover links open in the Preview tab by default. */
export const PREVIEWABLE_BOTS = new Set(["Supabase", "Vercel"]);

/** One automation's summary, as its header button shows it. */
export function BotDetail({ bot, onOpenInPreview }: { bot: BotSummary; onOpenInPreview?: (url: string) => void }) {
  const Logo = BOT_LOGOS[bot.name];
  // The status and links line up with the name, past the logo.
  const indent = Logo ? "pl-[22px]" : "";
  return (
    <div className="flex w-[340px] flex-col gap-2.5">
      <div className="flex flex-col gap-0.5">
        <div className="flex items-center gap-2">
          {Logo && <Logo className="shrink-0 text-fg" />}
          <span className="min-w-0 truncate font-medium">{bot.name}</span>
          <span className="ml-auto flex shrink-0 items-center gap-2 pl-2">
            {/* Dated links carry their own times, so the comment's time is shown only without them. */}
            {!bot.links.some((link) => link.at) && <TimeAgo at={bot.at} />}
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
        <span className={cn("selectable text-fg-2", indent)}>{bot.text}</span>
      </div>
      {bot.links.length > 0 && (
        <div className={cn("flex flex-col gap-1.5", indent)}>
          {bot.links.map((link) => (
            <div key={link.url} className="flex items-center gap-1.5">
              {onOpenInPreview ? (
                <>
                  <button
                    type="button"
                    onClick={() => onOpenInPreview(link.url)}
                    title="Open in Preview"
                    className="min-w-0 truncate text-left text-accent hover:underline"
                  >
                    {link.label}
                  </button>
                  <a
                    href={link.url}
                    target="_blank"
                    rel="noopener noreferrer"
                    title="Open in a new tab"
                    aria-label={`Open ${link.label} in a new tab`}
                    className="shrink-0 text-fg-3 hover:text-fg"
                  >
                    <ExternalLink size={11} />
                  </a>
                </>
              ) : (
                <a
                  href={link.url}
                  target="_blank"
                  rel="noopener noreferrer"
                  className="truncate text-accent hover:underline"
                >
                  {link.label}
                </a>
              )}
              {link.at && <TimeAgo at={link.at} className="ml-auto shrink-0 pl-2" />}
            </div>
          ))}
        </div>
      )}
    </div>
  );
}

/** Automations that review code, which are shown among the reviewers rather than on their own. */
export const REVIEWING_BOTS = new Set(["Codex"]);

const REVIEW_LABEL: Record<ReviewState, string> = {
  APPROVED: "Approved",
  CHANGES_REQUESTED: "Changes requested",
  COMMENTED: "Commented",
  DISMISSED: "Dismissed",
  PENDING: "Pending",
};

/** A reviewing bot's summary without the "Code review:" its row already implies. */
function reviewText(text: string): string {
  const rest = text.replace(/^Code review: /, "");
  return rest.charAt(0).toUpperCase() + rest.slice(1);
}

/** A bot's logo in place of an avatar. */
export function BotFace({ bot, size }: { bot: BotSummary; size: number }) {
  const Logo = BOT_LOGOS[bot.name];
  if (!Logo) return <Avatar src={bot.avatarUrl} name={bot.name} size={size} />;
  return (
    <span
      style={{ width: size, height: size }}
      // Opaque under the tint, as the faces overlap.
      className="flex shrink-0 items-center justify-center rounded-full bg-panel bg-[image:linear-gradient(var(--active),var(--active))] text-fg"
      title={bot.name}
    >
      <Logo size={Math.round(size * 0.62)} />
    </span>
  );
}

/** Everyone reviewing the pull request, people and automations alike. */
export function ReviewsDetail({ pull, bots }: { pull: PullDetail; bots: readonly BotSummary[] }) {
  const decision = reviewDecisionLabel(pull.reviewDecision);
  return (
    <div className="flex w-[340px] flex-col">
      <div className="flex items-center justify-between gap-3 pb-2">
        <span className="font-medium">Reviews</span>
        {decision && (
          <span
            className={cn(
              pull.reviewDecision === "APPROVED"
                ? "text-add"
                : pull.reviewDecision === "CHANGES_REQUESTED"
                  ? "text-del"
                  : "text-fg-3",
            )}
          >
            {decision}
          </span>
        )}
      </div>
      {pull.reviewers.length === 0 && bots.length === 0 && <span className="py-1 text-fg-3">No reviewers yet</span>}
      <div className="-mx-1.5 flex flex-col">
        {pull.reviewers.map(({ reviewer, state }) => (
          <div key={reviewer.login} className="flex h-8 items-center gap-2 px-1.5">
            <Avatar src={reviewer.avatarUrl} name={reviewer.login} size={20} />
            <span className="truncate font-medium">{reviewer.login}</span>
            <span className="ml-auto flex shrink-0 items-center gap-1.5 text-fg-2">
              <ReviewStateIcon state={state} size={12} />
              {state ? REVIEW_LABEL[state] : "Requested"}
            </span>
          </div>
        ))}
        {bots.map((bot) => {
          const row = (
            <>
              <BotFace bot={bot} size={20} />
              <span className="shrink-0 font-medium">{bot.name}</span>
              <span className="ml-auto flex min-w-0 items-center gap-1.5 text-right text-fg-2">
                <BotStatusIcon status={bot.status} />
                <span className="selectable">{reviewText(bot.text)}</span>
              </span>
            </>
          );
          return bot.url ? (
            <a
              key={bot.id}
              href={bot.url}
              target="_blank"
              rel="noopener noreferrer"
              title="Open the review on GitHub"
              className="flex min-h-8 items-center gap-2 rounded-md px-1.5 py-1 hover:bg-hover"
            >
              {row}
            </a>
          ) : (
            <div key={bot.id} className="flex min-h-8 items-center gap-2 px-1.5 py-1">
              {row}
            </div>
          );
        })}
      </div>
    </div>
  );
}

export function BotList({ bots }: { bots: readonly BotSummary[] }) {
  return (
    <div className="divide-y divide-line-soft overflow-hidden rounded-lg border border-line">
      {bots.map((bot) => (
        <div key={bot.id} className="flex min-h-8 flex-wrap items-center gap-x-2 gap-y-0.5 px-3 py-1.5">
          <Avatar src={bot.avatarUrl} name={bot.name} size={16} invertInDark={bot.name === "Codex"} />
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
              <Ago at={bot.at} phrase />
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
  );
}
