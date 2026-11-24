import type { BotSummary, PullDetail, ReviewComment, ReviewerState, ReviewThread } from "@/lib/github/types";

/** Who started each unresolved conversation. A pending comment is not open to anyone yet. */
export function openThreadStarters(threads: readonly ReviewThread[]): Set<string> {
  const starters = new Set<string>();
  for (const thread of threads) {
    const first = thread.comments[0];
    if (!thread.isResolved && first && !first.isPending && first.author) starters.add(first.author.login);
  }
  return starters;
}

export interface FeaturedReviewers {
  people: ReviewerState[];
  bots: BotSummary[];
  /**
   * Red with changes requested, amber with anything else shown or anyone yet to review, and green once someone
   * approved and no one is left.
   */
  tone: "failure" | "warning" | "success" | null;
}

/**
 * Who the Reviews button shows: only reviewers with a problem, a change request or a finding or comment still
 * open, so a pull request in good standing shows just its dot.
 */
export function featuredReviewers(pull: PullDetail, reviewingBots: readonly BotSummary[]): FeaturedReviewers {
  const open = openThreadStarters(pull.threads);
  const people = pull.reviewers.filter(
    ({ reviewer, state }) => state === "CHANGES_REQUESTED" || open.has(reviewer.login),
  );
  const bots = reviewingBots.filter((bot) => bot.status === "warning" || bot.status === "failure");
  if (people.some(({ state }) => state === "CHANGES_REQUESTED")) return { people, bots, tone: "failure" };
  if (people.length > 0 || bots.length > 0) return { people, bots, tone: "warning" };
  const waiting =
    pull.reviewers.some(({ state }) => state === null) || reviewingBots.some((bot) => bot.status === "pending");
  const approved =
    pull.reviewers.some(({ state }) => state === "APPROVED") || reviewingBots.some((bot) => bot.status === "success");
  return { people, bots, tone: waiting ? "warning" : approved ? "success" : null };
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

  const rank = new Map(order.map((path, index) => [path, index]));
  const fileRank = (path: string) => rank.get(path) ?? Infinity;
  const lineOf = (thread: ReviewThread) => (thread.subjectType === "FILE" ? -1 : (thread.line ?? Infinity));
  return items.sort(
    (a, b) =>
      fileRank(a.thread.path) - fileRank(b.thread.path) ||
      a.thread.path.localeCompare(b.thread.path) ||
      lineOf(a.thread) - lineOf(b.thread) ||
      a.comment.createdAt.localeCompare(b.comment.createdAt),
  );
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
