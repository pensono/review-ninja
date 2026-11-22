"use client";

import { Check, CircleDot, ExternalLink, Minus, TriangleAlert, X } from "lucide-react";
import { useMemo } from "react";

import { BOT_LOGOS } from "@/components/logos";
import { Avatar, CheckIcon } from "@/components/ui";
import type { BotStatus, BotSummary, PullDetail } from "@/lib/github/types";
import { cn, timeAgoPhrase } from "@/lib/util";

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
      {timeAgoPhrase(at)}
    </span>
  );
}

/** One automation's summary, as its header button shows it. */
export function BotDetail({ bot }: { bot: BotSummary }) {
  const Logo = BOT_LOGOS[bot.name];
  return (
    <div className="flex w-[340px] flex-col gap-2.5">
      <div className="flex items-center gap-2">
        {Logo && <Logo className="shrink-0 text-fg" />}
        <span className="shrink-0 font-medium">{bot.name}</span>
        <span className="selectable min-w-0 text-fg-2">{bot.text}</span>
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
      {bot.links.length > 0 && (
        <div className="flex flex-col gap-1.5">
          {bot.links.map((link) => (
            <div key={link.url} className="flex items-center gap-3">
              <a
                href={link.url}
                target="_blank"
                rel="noopener noreferrer"
                className="truncate text-accent hover:underline"
              >
                {link.label}
              </a>
              {link.at && <TimeAgo at={link.at} className="ml-auto shrink-0" />}
            </div>
          ))}
        </div>
      )}
    </div>
  );
}

export function BotList({ bots }: { bots: readonly BotSummary[] }) {
  return (
    <div className="divide-y divide-line-soft overflow-hidden rounded-lg border border-line">
      {bots.map((bot) => (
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
  );
}
