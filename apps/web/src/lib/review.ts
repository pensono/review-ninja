import type {
  Actor,
  BotSummary,
  PullDetail,
  ReviewComment,
  ReviewerCandidate,
  ReviewerState,
  ReviewThread,
} from "@/lib/github/types";
import { fuzzyScore } from "@/lib/util";

/** Who started each unresolved conversation. A pending comment is not open to anyone yet. */
export function openThreadStarters(threads: readonly ReviewThread[]): Set<string> {
  const starters = new Set<string>();
  for (const thread of threads) {
    const first = thread.comments[0];
    if (!thread.isResolved && first && !first.isPending && first.author) starters.add(first.author.login);
  }
  return starters;
}

/** What makes a group of reviewers (humans or bots) count as ready (green) on the Reviews status dot. */
export type ReviewReadyRule = "any-commit" | "last-commit" | "repository";

export const REVIEW_READY_RULES: readonly { value: ReviewReadyRule; label: string }[] = [
  { value: "any-commit", label: "Any commit approves" },
  { value: "last-commit", label: "Last commit approves" },
  { value: "repository", label: "Follow repository requirements" },
];

export const DEFAULT_HUMAN_REVIEW_RULE: ReviewReadyRule = "any-commit";
export const DEFAULT_BOT_REVIEW_RULE: ReviewReadyRule = "last-commit";

export interface ReviewReadyRules {
  humans: ReviewReadyRule;
  bots: ReviewReadyRule;
}

export const DEFAULT_REVIEW_READY_RULES: ReviewReadyRules = {
  humans: DEFAULT_HUMAN_REVIEW_RULE,
  bots: DEFAULT_BOT_REVIEW_RULE,
};

export function isReviewReadyRule(value: unknown): value is ReviewReadyRule {
  return value === "any-commit" || value === "last-commit" || value === "repository";
}

/** Matches two commit SHAs when either is an abbreviated prefix (at least 7 chars) of the other. */
function commitOidMatches(a: string | null | undefined, b: string | null | undefined): boolean {
  if (!a || !b || a.length < 7 || b.length < 7) return false;
  const la = a.toLowerCase();
  const lb = b.toLowerCase();
  return la === lb || la.startsWith(lb) || lb.startsWith(la);
}

export interface FeaturedReviewers {
  people: ReviewerState[];
  bots: BotSummary[];
  /**
   * Red with changes requested, amber with anything else shown or anyone yet to review, and green once someone
   * approved under the active readiness rules and no one is left.
   */
  tone: "failure" | "warning" | "success" | null;
}

/**
 * Who the Reviews button shows: only reviewers with a problem, a change request or a finding or comment still
 * open, so a pull request in good standing shows just its dot.
 */
export function featuredReviewers(
  pull: PullDetail,
  reviewingBots: readonly BotSummary[],
  rules: ReviewReadyRules = DEFAULT_REVIEW_READY_RULES,
): FeaturedReviewers {
  const open = openThreadStarters(pull.threads);
  const people = pull.reviewers.filter(
    ({ reviewer, state }) => state === "CHANGES_REQUESTED" || open.has(reviewer.login),
  );
  const bots = reviewingBots.filter((bot) => bot.status === "warning" || bot.status === "failure");
  if (people.some(({ state }) => state === "CHANGES_REQUESTED")) return { people, bots, tone: "failure" };
  if (people.length > 0 || bots.length > 0) return { people, bots, tone: "warning" };
  const waiting =
    pull.reviewers.some(({ state }) => state === null) || reviewingBots.some((bot) => bot.status === "pending");
  if (waiting) return { people, bots, tone: "warning" };

  const humanReviewers = pull.reviewers.filter((r) => !r.isBot);
  const botReviewers = pull.reviewers.filter((r) => r.isBot);

  const humanAnyApproved = humanReviewers.some(({ state }) => state === "APPROVED");
  let humanReady = false;
  switch (rules.humans) {
    case "any-commit":
      humanReady = humanAnyApproved;
      break;
    case "last-commit":
      humanReady = humanReviewers.some(
        ({ state, reviewedOid }) => state === "APPROVED" && commitOidMatches(reviewedOid, pull.headRefOid),
      );
      break;
    case "repository":
      humanReady =
        pull.reviewDecision === "APPROVED"
          ? humanAnyApproved
          : pull.reviewDecision === "REVIEW_REQUIRED" || pull.reviewDecision === "CHANGES_REQUESTED"
            ? false
            : humanAnyApproved;
      break;
  }

  const botAnyApproved =
    reviewingBots.some((bot) => bot.status === "success") || botReviewers.some(({ state }) => state === "APPROVED");
  let botReady = false;
  switch (rules.bots) {
    case "any-commit":
      botReady = botAnyApproved;
      break;
    case "last-commit":
      botReady =
        reviewingBots.some(
          (bot) =>
            bot.status === "success" &&
            (bot.reviewedOids?.length ?? 0) > 0 &&
            bot.reviewedOids!.every((oid) => commitOidMatches(oid, pull.headRefOid)),
        ) ||
        botReviewers.some(
          ({ state, reviewedOid }) => state === "APPROVED" && commitOidMatches(reviewedOid, pull.headRefOid),
        );
      break;
    case "repository":
      botReady =
        pull.reviewDecision === "APPROVED"
          ? botAnyApproved
          : pull.reviewDecision === "REVIEW_REQUIRED" || pull.reviewDecision === "CHANGES_REQUESTED"
            ? false
            : botAnyApproved;
      break;
  }

  return { people, bots, tone: humanReady || botReady ? "success" : null };
}

export interface PendingComment {
  thread: ReviewThread;
  comment: ReviewComment;
  /** The login of who started the conversation, when the comment replies to a published thread. */
  replyTo: string | null;
}

/**
 * The viewer's unsubmitted comments, by file in `order` and then by line.
 * Files missing from `order` come last, alphabetically.
 */
export function pendingComments(threads: readonly ReviewThread[], order: readonly string[]): PendingComment[] {
  const items: PendingComment[] = [];
  for (const thread of threads) {
    const first = thread.comments[0];
    const replyTo = first && !first.isPending ? (first.author?.login ?? "ghost") : null;
    for (const comment of thread.comments) {
      if (comment.isPending) items.push({ thread, comment, replyTo });
    }
  }

  const byFile = fileOrder(order);
  return items.sort(
    (a, b) =>
      byFile(a.thread.path, b.thread.path) ||
      lineOf(a.thread) - lineOf(b.thread) ||
      a.comment.createdAt.localeCompare(b.comment.createdAt),
  );
}

/** One reviewer's look at one commit: the conversations they started in their reviews of it. */
export interface ReviewPass {
  key: string;
  reviewer: Actor | null;
  /** Null when GitHub doesn't say which commit was reviewed. */
  oid: string | null;
  /** When its latest review was submitted, or its first comment left while the review is pending. */
  at: string;
  threads: ReviewThread[];
}

/**
 * Conversations by who started them and the commit they reviewed, the latest pass first. In a pass the open ones
 * come before the resolved ones, each by file in `order` and then by line.
 */
export function threadsByPass(threads: readonly ReviewThread[], order: readonly string[]): ReviewPass[] {
  const passes = new Map<string, ReviewPass>();
  for (const thread of threads) {
    const first = thread.comments[0];
    const reviewer = first?.author ?? null;
    const oid = thread.reviewedOid ?? null;
    const key = `${reviewer?.login ?? ""}@${oid ?? ""}`;
    const at = thread.reviewedAt ?? first?.createdAt ?? "";
    let pass = passes.get(key);
    if (!pass) {
      pass = { key, reviewer, oid, at, threads: [] };
      passes.set(key, pass);
    }
    pass.threads.push(thread);
    if (at > pass.at) pass.at = at;
  }
  const byFile = fileOrder(order);
  const started = (thread: ReviewThread) => thread.comments[0]?.createdAt ?? "";
  for (const pass of passes.values()) {
    pass.threads.sort(
      (a, b) =>
        Number(a.isResolved) - Number(b.isResolved) ||
        byFile(a.path, b.path) ||
        lineOf(a) - lineOf(b) ||
        started(a).localeCompare(started(b)),
    );
  }
  return [...passes.values()].sort((a, b) => b.at.localeCompare(a.at) || a.key.localeCompare(b.key));
}

function fileOrder(order: readonly string[]): (a: string, b: string) => number {
  const rank = new Map(order.map((path, index) => [path, index]));
  const fileRank = (path: string) => rank.get(path) ?? Infinity;
  return (a, b) => fileRank(a) - fileRank(b) || a.localeCompare(b);
}

function lineOf(thread: ReviewThread): number {
  return thread.subjectType === "FILE" ? -1 : (thread.line ?? Infinity);
}

/** Where a thread sits in its file, in a few words. */
export function threadPlace(thread: ReviewThread): string {
  if (thread.subjectType === "FILE") return "File";
  if (thread.line === null) return "Outdated";
  if (thread.startLine !== null && thread.startLine !== thread.line) {
    return `Lines ${thread.startLine}–${thread.line}`;
  }
  return `Line ${thread.line}`;
}

/** Scores how well `query` matches a reviewer candidate's login or display name (substring and fuzzy). */
export function reviewerMatchScore(query: string, candidate: ReviewerCandidate): number | null {
  const needle = query.trim().replace(/^@/, "").toLowerCase();
  if (!needle) return 0;

  const scoreField = (text: string, bonus: number): number | null => {
    const base = fuzzyScore(needle, text);
    if (base === null) return null;
    const lowered = text.toLowerCase();
    const exactBonus = lowered === needle ? 40 : lowered.startsWith(needle) ? 24 : lowered.includes(needle) ? 12 : 0;
    return base + exactBonus + bonus;
  };

  const loginScore = scoreField(candidate.login, 4);
  const nameScore = candidate.name ? scoreField(candidate.name, 0) : null;
  if (loginScore !== null && nameScore !== null) return Math.max(loginScore, nameScore);
  return loginScore ?? nameScore;
}

/**
 * Filters and ranks `candidates` against `query` using substring and fuzzy matching, keeping org members
 * and teams ahead of repository participants.
 */
export function filterReviewerCandidates(
  candidates: readonly ReviewerCandidate[],
  query: string,
  authorLogin: string | null,
  pendingKeys: ReadonlySet<string>,
): { org: ReviewerCandidate[]; participants: ReviewerCandidate[] } {
  const author = authorLogin?.toLowerCase() ?? null;
  const hasQuery = query.trim().replace(/^@/, "").length > 0;

  const rank = (group: "org" | "participant") => {
    const scored: { index: number; score: number; candidate: ReviewerCandidate }[] = [];
    candidates.forEach((candidate, index) => {
      if (candidate.group !== group) return;
      const key = candidate.isTeam ? `team:${candidate.login.toLowerCase()}` : candidate.login.toLowerCase();
      if (!candidate.isTeam && key === author) return;
      if (pendingKeys.has(key)) return;
      const score = reviewerMatchScore(query, candidate);
      if (score !== null) scored.push({ index, score, candidate });
    });
    if (!hasQuery) return scored.map((entry) => entry.candidate);
    return scored.sort((a, b) => b.score - a.score || a.index - b.index).map((entry) => entry.candidate);
  };

  return { org: rank("org"), participants: rank("participant") };
}
