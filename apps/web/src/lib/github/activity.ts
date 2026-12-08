import type { ActivityAuthor, ActivityEntry, PushedCommit } from "./types";

/** A commit as the timeline lists it, before runs of them are gathered into pushes. */
export interface TimelineCommit extends PushedCommit {
  id: string;
  author: ActivityAuthor | null;
}

/** GitHub's reason for hiding a post, in words: "OFF_TOPIC" is "off topic". */
export function hiddenReason(isMinimized: boolean, reason: string | null): string | null {
  if (!isMinimized) return null;
  return reason ? reason.toLowerCase().replace(/[_-]/g, " ") : "";
}

/** Leaves out only special status comments that dedicated UI stands in for, keeping reviews with inline comments. */
export function withoutStatusReports(entries: ActivityEntry[], handled: Set<string>): ActivityEntry[] {
  return entries.filter(
    (entry) => !handled.has(entry.id) || (entry.kind.type === "review" && entry.kind.inlineComments > 0),
  );
}

function canGroupInlineReviews(a: ActivityEntry, b: ActivityEntry): boolean {
  return (
    !!a.author?.login &&
    a.author.login === b.author?.login &&
    a.automated === b.automated &&
    a.hiddenReason === null &&
    b.hiddenReason === null &&
    (a.reactions?.length ?? 0) === 0 &&
    (b.reactions?.length ?? 0) === 0 &&
    !a.bodyHTML &&
    !b.bodyHTML &&
    a.kind.type === "review" &&
    b.kind.type === "review" &&
    a.kind.state === "COMMENTED" &&
    b.kind.state === "COMMENTED" &&
    a.kind.inlineComments > 0 &&
    b.kind.inlineComments > 0
  );
}

/**
 * Orders the posts and force pushes with the commits, gathering each run of
 * commits by one author with nothing between them into a push, and each run of
 * body-less inline comment reviews by one author into a single review entry.
 * GitHub doesn't say when commits were pushed, so their commit dates stand in.
 */
export function buildActivity(entries: ActivityEntry[], commits: TimelineCommit[]): ActivityEntry[] {
  const items = [
    ...entries.map((entry) => ({ priority: entry.kind.type === "opened" ? 0 : 1, at: entry.at, entry })),
    ...commits.map((commit) => ({ priority: 1, at: commit.at, commit })),
  ].sort((a, b) => a.priority - b.priority || a.at.localeCompare(b.at));
  const out: ActivityEntry[] = [];
  for (const item of items) {
    if ("entry" in item) {
      const last = out.at(-1);
      if (
        last &&
        canGroupInlineReviews(last, item.entry) &&
        last.kind.type === "review" &&
        item.entry.kind.type === "review"
      ) {
        out[out.length - 1] = {
          ...last,
          kind: {
            ...last.kind,
            inlineComments: last.kind.inlineComments + item.entry.kind.inlineComments,
            inline: [...last.kind.inline, ...item.entry.kind.inline],
          },
          at: item.entry.at,
        };
      } else {
        out.push(item.entry);
      }
      continue;
    }
    const { id, author, ...commit } = item.commit;
    const last = out.at(-1);
    if (last?.kind.type === "push" && last.author?.login === author?.login) {
      last.kind.commits.push(commit);
      last.at = commit.at;
      continue;
    }
    out.push({
      id,
      author,
      at: commit.at,
      kind: { type: "push", commits: [commit] },
      bodyHTML: "",
      automated: false,
      hiddenReason: null,
    });
  }
  return out;
}

/** Pushes, lifecycle events, automated posts and hidden posts start collapsed; people's posts start open. */
export function collapsedByDefault(entry: ActivityEntry): boolean {
  if (entry.kind.type === "comment" || entry.kind.type === "review") {
    return entry.automated || entry.hiddenReason !== null;
  }
  if (entry.kind.type === "review-dismissed") {
    return !entry.bodyHTML;
  }
  return true;
}
