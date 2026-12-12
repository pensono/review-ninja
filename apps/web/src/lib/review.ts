import type {
  ActivityEntry,
  Actor,
  BotStatus,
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
export function commitOidMatches(a: string | null | undefined, b: string | null | undefined): boolean {
  if (!a || !b || a.length < 7 || b.length < 7) return false;
  const la = a.toLowerCase();
  const lb = b.toLowerCase();
  return la === lb || la.startsWith(lb) || lb.startsWith(la);
}

/** Whether a reviewing bot's reviewed commit SHAs all match the pull request's latest commit. */
export function botCoversHead(bot: BotSummary, headRefOid: string | null | undefined): boolean {
  const oids = bot.reviewedOids;
  return Boolean(oids && oids.length > 0 && oids.every((oid) => commitOidMatches(oid, headRefOid)));
}

/**
 * Effective status of a reviewing bot against `headRefOid` and the active bot readiness rule.
 * An affirmative (`"success"`) bot review only counts as green when it satisfies `rule` (by default, covering `headRefOid`).
 */
export function botReviewStatus(
  bot: BotSummary,
  headRefOid: string | null | undefined,
  reviewDecision: PullDetail["reviewDecision"] = null,
  rule: ReviewReadyRule = DEFAULT_BOT_REVIEW_RULE,
): BotStatus {
  if (bot.status !== "success") return bot.status;
  let green = false;
  switch (rule) {
    case "any-commit":
      green = true;
      break;
    case "last-commit":
      green = botCoversHead(bot, headRefOid);
      break;
    case "repository":
      green =
        reviewDecision === "APPROVED"
          ? true
          : reviewDecision === "REVIEW_REQUIRED" || reviewDecision === "CHANGES_REQUESTED"
            ? false
            : true;
      break;
  }
  return green ? "success" : "neutral";
}

/** Whether a reviewer's `APPROVED` state counts as green under the active readiness rules. */
export function reviewerApprovalIsGreen(
  entry: ReviewerState,
  headRefOid: string | null | undefined,
  reviewDecision: PullDetail["reviewDecision"] = null,
  rules: ReviewReadyRules = DEFAULT_REVIEW_READY_RULES,
): boolean {
  if (entry.state !== "APPROVED") return false;
  const rule = entry.isBot ? rules.bots : rules.humans;
  switch (rule) {
    case "any-commit":
      return true;
    case "last-commit":
      return commitOidMatches(entry.reviewedOid, headRefOid);
    case "repository":
      return reviewDecision === "APPROVED"
        ? true
        : reviewDecision === "REVIEW_REQUIRED" || reviewDecision === "CHANGES_REQUESTED"
          ? false
          : true;
  }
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

  const ready =
    reviewingBots.some((bot) => botReviewStatus(bot, pull.headRefOid, pull.reviewDecision, rules.bots) === "success") ||
    pull.reviewers.some((entry) => reviewerApprovalIsGreen(entry, pull.headRefOid, pull.reviewDecision, rules));

  return { people, bots, tone: ready ? "success" : null };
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

/** A non-empty top-level comment body submitted with an `APPROVED` review. */
export interface ApprovalNote {
  id: string;
  reviewer: Actor;
  text: string;
  at: string;
}

/** Open inline threads and any approval body note left by a reviewer. */
export interface ReviewerCommentSummary {
  openThreads: ReviewThread[];
  approvalNote: ApprovalNote | null;
}

/** Approval notes and unresolved inline threads to surface right before merging. */
export interface MergeCommentsSummary {
  approvalNotes: ApprovalNote[];
  openThreads: ReviewThread[];
}

const HTML_ENTITIES: Record<string, string> = {
  "&amp;": "&",
  "&lt;": "<",
  "&gt;": ">",
  "&quot;": '"',
  "&#39;": "'",
  "&#x27;": "'",
  "&nbsp;": " ",
};

/** Strips HTML tags/comments and collapses whitespace into a compact plain-text excerpt. */
export function plainCommentExcerpt(htmlOrText: string): string {
  return htmlOrText
    .replace(/<!--[\s\S]*?-->/g, " ")
    .replace(/<[^>]+>/g, " ")
    .replace(/&(?:amp|lt|gt|quot|#39|#x27|nbsp);/g, (entity) => HTML_ENTITIES[entity] ?? entity)
    .replace(/\s+/g, " ")
    .trim();
}

/** Indexes open inline threads and latest approval body notes by lowercased reviewer login. */
export function reviewerComments(
  reviewers: readonly ReviewerState[],
  activity: readonly ActivityEntry[],
  threads: readonly ReviewThread[],
): Map<string, ReviewerCommentSummary> {
  const approvedLogins = new Set(
    reviewers.filter((entry) => entry.state === "APPROVED").map((entry) => entry.reviewer.login.toLowerCase()),
  );

  const byLogin = new Map<string, ReviewerCommentSummary>();
  const ensure = (key: string): ReviewerCommentSummary => {
    let summary = byLogin.get(key);
    if (!summary) {
      summary = { openThreads: [], approvalNote: null };
      byLogin.set(key, summary);
    }
    return summary;
  };

  for (const entry of activity) {
    if (entry.kind.type !== "review" || entry.kind.state !== "APPROVED") continue;
    if (entry.hiddenReason !== null || !entry.author) continue;
    const key = entry.author.login.toLowerCase();
    if (!approvedLogins.has(key)) continue;
    const excerpt = plainCommentExcerpt(entry.bodyHTML);
    const summary = ensure(key);
    if (!excerpt) {
      // A newer approval without a body supersedes an earlier approval note.
      if (!summary.approvalNote || entry.at >= summary.approvalNote.at) {
        summary.approvalNote = null;
      }
    } else if (!summary.approvalNote || entry.at >= summary.approvalNote.at) {
      summary.approvalNote = {
        id: entry.id,
        reviewer: { login: entry.author.login, avatarUrl: entry.author.avatarUrl ?? "" },
        text: excerpt,
        at: entry.at,
      };
    }
  }

  for (const thread of threads) {
    if (thread.isResolved) continue;
    const first = thread.comments[0];
    if (!first || first.isPending || !first.author) continue;
    ensure(first.author.login.toLowerCase()).openThreads.push(thread);
  }

  return byLogin;
}

/** Collects approval notes and unresolved inline threads to surface in the Merge popover. */
export function mergeComments(
  reviewers: readonly ReviewerState[],
  activity: readonly ActivityEntry[],
  threads: readonly ReviewThread[],
): MergeCommentsSummary {
  const byReviewer = reviewerComments(reviewers, activity, threads);
  const approvedLogins = new Set(
    reviewers.filter((entry) => entry.state === "APPROVED").map((entry) => entry.reviewer.login.toLowerCase()),
  );

  const approvalNotes: ApprovalNote[] = [];
  const seen = new Set<string>();
  for (const entry of reviewers) {
    if (entry.state !== "APPROVED") continue;
    const key = entry.reviewer.login.toLowerCase();
    if (seen.has(key)) continue;
    seen.add(key);
    const note = byReviewer.get(key)?.approvalNote;
    if (note) approvalNotes.push(note);
  }

  const open = threads.filter((thread) => {
    const first = thread.comments[0];
    return !thread.isResolved && Boolean(first && !first.isPending);
  });
  const fromApproved = open.filter((thread) => {
    const login = thread.comments[0]?.author?.login.toLowerCase();
    return Boolean(login && approvedLogins.has(login));
  });
  const fromOthers = open.filter((thread) => {
    const login = thread.comments[0]?.author?.login.toLowerCase();
    return !(login && approvedLogins.has(login));
  });

  return { approvalNotes, openThreads: [...fromApproved, ...fromOthers] };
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
