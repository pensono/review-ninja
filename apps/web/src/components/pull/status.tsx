"use client";

import {
  Check,
  CircleDot,
  ExternalLink,
  Globe,
  MessageSquare,
  Minus,
  Plus,
  Search,
  TriangleAlert,
  UserPlus,
  X,
} from "lucide-react";
import { useEffect, useMemo, useRef, useState } from "react";

import { BOT_LOGOS } from "@/components/logos";
import { PersonCandidateRow } from "@/components/token-selector";
import {
  Ago,
  Avatar,
  CheckIcon,
  ContextMenu,
  type MenuItem,
  ReviewStateIcon,
  Spinner,
  reviewDecisionLabel,
} from "@/components/ui";
import { api } from "@/lib/api";
import type {
  BotStatus,
  BotSummary,
  PullDetail,
  ReviewState,
  ReviewerCandidate,
  ReviewerState,
} from "@/lib/github/types";
import {
  botReviewStatus,
  DEFAULT_REVIEW_READY_RULES,
  filterReviewerCandidates,
  reviewerApprovalIsGreen,
  reviewerComments,
  type ReviewReadyRules,
} from "@/lib/review";
import { getCachedReviewerCandidates, loadReviewerCandidates, reviewerRepoKey } from "@/lib/reviewer-candidates-cache";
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

function BotLinkAction({
  label,
  url,
  browserLabel,
  onOpenInPreview,
}: {
  label: string;
  url: string;
  browserLabel: string;
  onOpenInPreview?: (url: string) => void;
}) {
  if (!onOpenInPreview) {
    return (
      <a href={url} target="_blank" rel="noopener noreferrer" className="truncate text-accent hover:underline">
        {label}
      </a>
    );
  }
  return (
    <span className="inline-flex min-w-0 items-center gap-1.5">
      <button
        type="button"
        onClick={() => onOpenInPreview(url)}
        title="Open in Preview"
        className="min-w-0 truncate text-left text-accent hover:underline"
      >
        {label}
      </button>
      <a
        href={url}
        target="_blank"
        rel="noopener noreferrer"
        title="Open in a new tab"
        aria-label={browserLabel}
        className="shrink-0 text-fg-3 hover:text-fg"
      >
        <ExternalLink size={11} />
      </a>
    </span>
  );
}

/** One automation's summary, as its header button shows it. */
export function BotDetail({ bot, onOpenInPreview }: { bot: BotSummary; onOpenInPreview?: (url: string) => void }) {
  const Logo = BOT_LOGOS[bot.name];
  // The status and links line up with the name, past the logo.
  const indent = Logo ? "pl-[22px]" : "";
  const projects = bot.projects ?? [];
  const hasItemDates = projects.some((p) => p.at) || bot.links.some((link) => link.at);
  return (
    <div className="flex w-[340px] flex-col gap-2.5">
      <div className="flex flex-col gap-0.5">
        <div className="flex items-center gap-2">
          {Logo && <Logo className="shrink-0 text-fg" />}
          <span className="min-w-0 truncate font-medium">{bot.name}</span>
          <span className="ml-auto flex shrink-0 items-center gap-2 pl-2">
            {/* Dated items carry their own times, so the comment's time is shown only without them. */}
            {!hasItemDates && <TimeAgo at={bot.at} />}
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
      {projects.length > 0 ? (
        <div className={cn("flex flex-col gap-2.5", indent)}>
          {projects.map((project, index) => (
            <div key={`${project.name}-${index}`} className="flex flex-col gap-0.5">
              <div className="flex items-center gap-1.5">
                <BotStatusIcon status={project.status} />
                <span className="min-w-0 truncate font-medium">{project.name}</span>
                {project.at && <TimeAgo at={project.at} className="ml-auto shrink-0 pl-2" />}
              </div>
              {(project.deploymentUrl || project.logsUrl) && (
                <div className="flex items-center gap-3.5 pl-[19px]">
                  {project.deploymentUrl && (
                    <BotLinkAction
                      label="Deployment"
                      url={project.deploymentUrl}
                      browserLabel={`Open ${project.name} deployment in a new tab`}
                      onOpenInPreview={onOpenInPreview}
                    />
                  )}
                  {project.logsUrl && (
                    <BotLinkAction
                      label="Logs"
                      url={project.logsUrl}
                      browserLabel={`Open ${project.name} logs in a new tab`}
                      onOpenInPreview={onOpenInPreview}
                    />
                  )}
                </div>
              )}
            </div>
          ))}
        </div>
      ) : (
        bot.links.length > 0 && (
          <div className={cn("flex flex-col gap-1.5", indent)}>
            {bot.links.map((link) => (
              <div key={link.url} className="flex items-center gap-1.5">
                <BotLinkAction
                  label={link.label}
                  url={link.url}
                  browserLabel={`Open ${link.label} in a new tab`}
                  onOpenInPreview={onOpenInPreview}
                />
                {link.at && <TimeAgo at={link.at} className="ml-auto shrink-0 pl-2" />}
              </div>
            ))}
          </div>
        )
      )}
    </div>
  );
}

/** Automations that review code, which are shown among the reviewers rather than on their own. */
export const REVIEWING_BOTS = new Set(["Codex", "Greptile"]);

const REVIEW_LABEL: Record<ReviewState, string> = {
  APPROVED: "Approved",
  CHANGES_REQUESTED: "Changes requested",
  COMMENTED: "Commented",
  DISMISSED: "Dismissed",
  PENDING: "Pending",
};

/** A reviewing bot's summary without the "Code review:" its row already implies. */
export function reviewText(text: string): string {
  const rest = text.replace(/^Code review: /, "");
  return rest.replace(/^[a-z]/, (c) => c.toUpperCase());
}

/** Right-click / Ctrl-click menu items for a human or team reviewer. */
export function reviewerMenuItems(
  entry: ReviewerState,
  handlers: {
    onRequestReviewer: (login: string, isTeam?: boolean) => Promise<void>;
    onRemoveReviewer: (login: string, isTeam?: boolean) => Promise<void>;
  },
): MenuItem[] {
  const isTeam = Boolean(entry.teamSlug);
  if (entry.state === null) {
    return [
      {
        label: "Remove reviewer",
        danger: true,
        onSelect: () => {
          handlers.onRemoveReviewer(entry.teamSlug ?? entry.reviewer.login, isTeam).catch(() => {});
        },
      },
    ];
  }
  return [
    {
      label: "Re-request review",
      onSelect: () => {
        handlers.onRequestReviewer(entry.reviewer.login, isTeam).catch(() => {});
      },
    },
  ];
}

const VALID_LOGIN = /^[A-Za-z0-9](?:[A-Za-z0-9-]{0,37}[A-Za-z0-9])?$/;

/** Searchable list of org members, repo participants, and (on demand) other GitHub users. */
export function AddReviewerPicker({
  pull,
  onRequest,
  onClose,
}: {
  pull: PullDetail;
  onRequest: (login: string, isTeam?: boolean) => Promise<void>;
  onClose: () => void;
}) {
  const repoKey = reviewerRepoKey(pull.owner, pull.repo);
  const [query, setQuery] = useState("");
  const [loaded, setLoaded] = useState<{ key: string; list: ReviewerCandidate[] } | null>(() => {
    const cached = getCachedReviewerCandidates(pull.owner, pull.repo);
    return cached ? { key: repoKey, list: cached.candidates } : null;
  });
  const [settledKey, setSettledKey] = useState<string | null>(() =>
    getCachedReviewerCandidates(pull.owner, pull.repo) ? repoKey : null,
  );
  const [githubResults, setGithubResults] = useState<ReviewerCandidate[]>([]);
  const [githubSearchedQuery, setGithubSearchedQuery] = useState<string | null>(null);
  const [searchingGitHub, setSearchingGitHub] = useState(false);
  const inputRef = useRef<HTMLInputElement>(null);
  const searchSeqRef = useRef(0);

  const cachedForRepo = getCachedReviewerCandidates(pull.owner, pull.repo);
  const candidates = loaded?.key === repoKey ? loaded.list : (cachedForRepo?.candidates ?? []);
  const loading = settledKey !== repoKey && loaded?.key !== repoKey && cachedForRepo === null;

  useEffect(() => {
    inputRef.current?.focus();
  }, []);

  useEffect(() => {
    let active = true;
    const cached = getCachedReviewerCandidates(pull.owner, pull.repo);
    if (cached && !cached.isStale) return;
    loadReviewerCandidates({ owner: pull.owner, repo: pull.repo, number: pull.number })
      .then((fetched) => {
        if (active && (fetched.length > 0 || !cached)) {
          setLoaded({ key: repoKey, list: fetched });
        }
      })
      .catch(() => {})
      .finally(() => {
        if (active) setSettledKey(repoKey);
      });
    return () => {
      active = false;
    };
  }, [repoKey, pull.owner, pull.repo, pull.number]);

  const stripped = query.trim().replace(/^@/, "");
  const needle = stripped.toLowerCase();

  const authorLogin = pull.author?.login.toLowerCase() ?? null;
  const pendingKeys = new Set(
    pull.reviewers
      .filter((entry) => entry.state === null)
      .map((entry) => (entry.teamSlug ? `team:${entry.teamSlug.toLowerCase()}` : entry.reviewer.login.toLowerCase())),
  );
  const reviewedLogins = new Set(
    pull.reviewers.filter((entry) => entry.state !== null).map((entry) => entry.reviewer.login.toLowerCase()),
  );

  const { org, participants } = filterReviewerCandidates(candidates, query, authorLogin, pendingKeys);
  const githubExpanded = Boolean(stripped) && githubSearchedQuery === needle;

  const knownLogins = new Set(candidates.filter((c) => !c.isTeam).map((c) => c.login.toLowerCase()));
  const external = githubExpanded
    ? githubResults.filter((candidate) => {
        const key = candidate.login.toLowerCase();
        return key !== authorLogin && !pendingKeys.has(key) && !knownLogins.has(key);
      })
    : [];

  const directLogin =
    githubExpanded &&
    !searchingGitHub &&
    stripped &&
    VALID_LOGIN.test(stripped) &&
    needle !== authorLogin &&
    !pendingKeys.has(needle) &&
    !org.some((candidate) => !candidate.isTeam && candidate.login.toLowerCase() === needle) &&
    !participants.some((candidate) => candidate.login.toLowerCase() === needle) &&
    !external.some((candidate) => candidate.login.toLowerCase() === needle)
      ? stripped
      : null;

  const expandGitHubSearch = () => {
    if (!stripped) return;
    const seq = ++searchSeqRef.current;
    const target = stripped;
    setSearchingGitHub(true);
    setGithubSearchedQuery(needle);
    setGithubResults([]);
    api
      .searchGitHubUsers({ owner: pull.owner, repo: pull.repo, number: pull.number }, target)
      .then((results) => {
        if (searchSeqRef.current !== seq) return;
        setGithubResults(results);
      })
      .catch(() => {})
      .finally(() => {
        if (searchSeqRef.current === seq) setSearchingGitHub(false);
      });
  };

  const pick = (login: string, isTeam?: boolean) => {
    onClose();
    onRequest(login, isTeam).catch(() => {});
  };

  const renderCandidate = (candidate: ReviewerCandidate) => {
    const key = candidate.isTeam ? `team:${candidate.login.toLowerCase()}` : candidate.login.toLowerCase();
    const reviewed = !candidate.isTeam && reviewedLogins.has(candidate.login.toLowerCase());
    const badge = candidate.isTeam ? "Team" : reviewed ? "Re-request" : candidate.suggested ? "Suggested" : null;
    return (
      <button
        key={key}
        type="button"
        onClick={() => pick(candidate.login, candidate.isTeam)}
        className="flex w-full items-center gap-2 rounded-md px-2 py-1.5 text-left text-[13px] hover:bg-hover"
      >
        <PersonCandidateRow
          login={candidate.login}
          name={candidate.name}
          avatarUrl={candidate.avatarUrl}
          isTeam={candidate.isTeam}
          badge={badge}
          avatarSize={22}
        />
      </button>
    );
  };

  return (
    <div className="flex flex-col gap-2">
      <div className="flex items-center gap-1.5 rounded-md bg-hover px-2.5 py-1.5">
        <Search size={13} className="shrink-0 text-fg-3" />
        <input
          ref={inputRef}
          type="text"
          value={query}
          onChange={(event) => {
            const next = event.target.value;
            setQuery(next);
            const nextNeedle = next.trim().replace(/^@/, "").toLowerCase();
            if (githubSearchedQuery !== nextNeedle) {
              searchSeqRef.current++;
              setGithubSearchedQuery(null);
              setGithubResults([]);
              setSearchingGitHub(false);
            }
          }}
          onKeyDown={(event) => {
            if (event.key === "Escape") {
              event.stopPropagation();
              onClose();
            } else if (event.key === "Enter") {
              event.preventDefault();
              const first = org[0] ?? participants[0] ?? external[0];
              if (first) pick(first.login, first.isTeam);
              else if (directLogin) pick(directLogin);
              else if (stripped && !githubExpanded) expandGitHubSearch();
            }
          }}
          placeholder="Search org & repo reviewers…"
          aria-label="Search reviewers"
          className="w-full bg-transparent text-[13px] text-fg outline-none placeholder:text-fg-3"
        />
        {query && (
          <button
            type="button"
            onClick={() => {
              searchSeqRef.current++;
              setQuery("");
              setGithubSearchedQuery(null);
              setGithubResults([]);
              setSearchingGitHub(false);
            }}
            aria-label="Clear search"
            className="text-fg-3 hover:text-fg"
          >
            <X size={12} />
          </button>
        )}
      </div>

      <div className="max-h-72 min-h-[180px] overflow-y-auto">
        {loading && org.length === 0 && participants.length === 0 ? (
          <div className="flex items-center gap-2 px-2 py-2.5 text-[12.5px] text-fg-2">
            <Spinner size={12} />
            Loading reviewers…
          </div>
        ) : org.length === 0 && participants.length === 0 && !githubExpanded ? (
          <div className="px-2 py-2 text-[12.5px] text-fg-3">
            {stripped ? "No matching org or repo reviewers" : "No reviewers to add"}
          </div>
        ) : null}

        {org.map(renderCandidate)}

        {participants.length > 0 && (
          <>
            {org.length > 0 && <div className="mx-1.5 my-1.5 h-px bg-line-soft" />}
            <div className="px-2 pt-0.5 pb-1 text-[10.5px] font-semibold tracking-wide text-fg-3 uppercase">
              Repo participants
            </div>
            {participants.map(renderCandidate)}
          </>
        )}

        {stripped && (
          <>
            {!githubExpanded ? (
              <>
                {(org.length > 0 || participants.length > 0) && <div className="mx-1.5 my-1.5 h-px bg-line-soft" />}
                <button
                  type="button"
                  onClick={expandGitHubSearch}
                  className="flex w-full items-center gap-2 rounded-md bg-hover/60 px-2 py-1.5 text-left text-[12.5px] font-medium text-fg hover:bg-hover"
                >
                  <Globe size={13} className="shrink-0 text-fg-2" />
                  <span className="truncate">Search all of GitHub for “{stripped}”</span>
                </button>
              </>
            ) : (
              <>
                {(org.length > 0 || participants.length > 0) && <div className="mx-1.5 my-1.5 h-px bg-line-soft" />}
                <div className="px-2 pt-0.5 pb-1 text-[10.5px] font-semibold tracking-wide text-fg-3 uppercase">
                  Other GitHub users
                </div>
                {searchingGitHub ? (
                  <div className="flex items-center gap-2 px-2 py-2 text-[12.5px] text-fg-2">
                    <Spinner size={12} />
                    Searching GitHub…
                  </div>
                ) : external.length === 0 && !directLogin ? (
                  <div className="px-2 py-1.5 text-[12.5px] text-fg-3">No other GitHub users found</div>
                ) : (
                  <>
                    {external.map(renderCandidate)}
                    {directLogin && (
                      <button
                        type="button"
                        onClick={() => pick(directLogin)}
                        className="flex w-full items-center gap-2 rounded-md px-2 py-1.5 text-left text-[13px] hover:bg-hover"
                      >
                        <UserPlus size={14} className="shrink-0 text-fg-2" />
                        <span className="truncate font-medium text-fg">Request @{directLogin}</span>
                      </button>
                    )}
                  </>
                )}
              </>
            )}
          </>
        )}
      </div>
    </div>
  );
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
export function ReviewsDetail({
  pull,
  bots,
  reviewReadyRules = DEFAULT_REVIEW_READY_RULES,
  onRequestReviewer,
  onRemoveReviewer,
}: {
  pull: PullDetail;
  bots: readonly BotSummary[];
  reviewReadyRules?: ReviewReadyRules;
  onRequestReviewer?: (login: string, isTeam?: boolean) => Promise<void>;
  onRemoveReviewer?: (login: string, isTeam?: boolean) => Promise<void>;
}) {
  const [adding, setAdding] = useState(false);
  const [menu, setMenu] = useState<{ at: { x: number; y: number }; entry: ReviewerState } | null>(null);
  const decision = reviewDecisionLabel(pull.reviewDecision);
  const canEdit = pull.state === "OPEN" && Boolean(onRequestReviewer && onRemoveReviewer);

  return (
    <div className="flex w-[340px] flex-col">
      <div className="flex items-center justify-between gap-2 pb-2">
        <span className="font-medium">Reviews</span>
        <div className="ml-auto flex items-center gap-2">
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
          {canEdit && (
            <button
              type="button"
              onClick={() => setAdding((open) => !open)}
              title={adding ? "Cancel" : "Add reviewer"}
              aria-label={adding ? "Cancel" : "Add reviewer"}
              className="flex h-5 w-5 items-center justify-center rounded-full bg-hover text-fg-2 hover:bg-active hover:text-fg"
            >
              {adding ? <X size={11} /> : <Plus size={12} />}
            </button>
          )}
        </div>
      </div>

      {adding && canEdit && onRequestReviewer && (
        <div className="mb-2 border-y border-line-soft py-2">
          <AddReviewerPicker pull={pull} onRequest={onRequestReviewer} onClose={() => setAdding(false)} />
        </div>
      )}

      {pull.reviewers.length === 0 && bots.length === 0 && <span className="py-1 text-fg-3">No reviewers yet</span>}
      <div className="-mx-1.5 flex flex-col">
        {(() => {
          const commentsByReviewer = reviewerComments(pull.reviewers, pull.activity, pull.threads);
          return pull.reviewers.map((entry) => {
            const { reviewer, state } = entry;
            const approvalIsGreen = reviewerApprovalIsGreen(
              entry,
              pull.headRefOid,
              pull.reviewDecision,
              reviewReadyRules,
            );
            const staleApproval = state === "APPROVED" && !approvalIsGreen;
            const summary = commentsByReviewer.get(reviewer.login.toLowerCase());
            const openCount = summary?.openThreads.length ?? 0;
            const hasComments = Boolean(summary && (openCount > 0 || summary.approvalNote !== null));
            const helpParts: string[] = [];
            if (staleApproval) helpParts.push("Approved an earlier commit");
            if (openCount > 0) helpParts.push(`${openCount} open ${openCount === 1 ? "comment" : "comments"}`);
            if (summary?.approvalNote) helpParts.push(`“${summary.approvalNote.text}”`);
            return (
              <div
                key={entry.teamSlug ? `team:${entry.teamSlug}` : reviewer.login}
                title={helpParts.length > 0 ? helpParts.join(" · ") : undefined}
                onContextMenu={(event) => {
                  if (!canEdit) return;
                  event.preventDefault();
                  setMenu({ at: { x: event.clientX, y: event.clientY }, entry });
                }}
                className="flex h-8 items-center gap-2 rounded-md px-1.5 hover:bg-hover/60"
              >
                <Avatar src={reviewer.avatarUrl} name={reviewer.login} size={20} />
                <span className="truncate font-medium">{reviewer.login}</span>
                <span className="ml-auto flex shrink-0 items-center gap-1.5 text-fg-2">
                  <ReviewStateIcon state={state} size={12} muted={staleApproval} />
                  {state ? REVIEW_LABEL[state] : "Requested"}
                  {hasComments && (
                    <span
                      className={cn(
                        "inline-flex items-center gap-0.5 text-[11px] tabular-nums",
                        openCount > 0 ? "font-medium text-warn" : "text-fg-3",
                      )}
                    >
                      <MessageSquare size={11} />
                      {openCount > 0 && <span>{openCount}</span>}
                    </span>
                  )}
                </span>
              </div>
            );
          });
        })()}
        {bots.map((bot) => {
          const status = botReviewStatus(bot, pull.headRefOid, pull.reviewDecision, reviewReadyRules.bots);
          const stale = bot.status === "success" && status !== "success";
          const text = reviewText(bot.text);
          const row = (
            <>
              <BotFace bot={bot} size={20} />
              <span className="shrink-0 font-medium">{bot.name}</span>
              <span className="ml-auto flex min-w-0 items-center gap-1.5 text-right text-fg-2">
                {!(status === "neutral" && text.startsWith("👍")) && <BotStatusIcon status={status} />}
                <span className="selectable">{text}</span>
              </span>
            </>
          );
          return bot.url ? (
            <a
              key={bot.id}
              href={bot.url}
              target="_blank"
              rel="noopener noreferrer"
              title={stale ? "Reviewed an earlier commit — open on GitHub" : "Open the review on GitHub"}
              className="flex min-h-8 items-center gap-2 rounded-md px-1.5 py-1 hover:bg-hover"
            >
              {row}
            </a>
          ) : (
            <div
              key={bot.id}
              title={stale ? "Reviewed an earlier commit" : undefined}
              className="flex min-h-8 items-center gap-2 px-1.5 py-1"
            >
              {row}
            </div>
          );
        })}
      </div>

      {menu && onRequestReviewer && onRemoveReviewer && (
        <ContextMenu
          at={menu.at}
          items={reviewerMenuItems(menu.entry, { onRequestReviewer, onRemoveReviewer })}
          label={`${menu.entry.reviewer.login} reviewer options`}
          onClose={() => setMenu(null)}
        />
      )}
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
