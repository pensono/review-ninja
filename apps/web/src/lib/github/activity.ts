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

/**
 * Leaves out the services' status reports, which their summaries stand for, unless a report is a review that
 * commented on the code.
 */
export function withoutStatusReports(entries: ActivityEntry[], summarized: Set<string>): ActivityEntry[] {
  return entries.filter(
    (entry) => !summarized.has(entry.id) || (entry.kind.type === "review" && entry.kind.inlineComments > 0),
  );
}

/**
 * Orders the posts and force pushes with the commits, gathering each run of
 * commits by one author with nothing between them into a push. GitHub doesn't
 * say when commits were pushed, so their commit dates stand in.
 */
export function buildActivity(entries: ActivityEntry[], commits: TimelineCommit[]): ActivityEntry[] {
  const items = [
    ...entries.map((entry) => ({ at: entry.at, entry })),
    ...commits.map((commit) => ({ at: commit.at, commit })),
  ].sort((a, b) => a.at.localeCompare(b.at));
  const out: ActivityEntry[] = [];
  for (const item of items) {
    if ("entry" in item) {
      out.push(item.entry);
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

/** Pushes, automated posts and hidden posts start collapsed; people's posts start open. */
export function collapsedByDefault(entry: ActivityEntry): boolean {
  return entry.kind.type === "push" || entry.kind.type === "force-push" || entry.automated || entry.hiddenReason !== null;
}
