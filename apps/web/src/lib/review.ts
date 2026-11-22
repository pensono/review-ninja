import type { ReviewComment, ReviewThread } from "@/lib/github/types";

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
