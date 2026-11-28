import { restChanged, type Changed } from "./client";
import type { PullRef, PullTags } from "./types";

/**
 * The tags for a pull request with `head` as it is now, asking GitHub only whether each changed since `tags`. GitHub
 * asks anything polling it to use these and to ask one thing at a time.
 */
export async function fetchPullTags(token: string, ref: PullRef, head: string, tags: PullTags): Promise<PullTags> {
  const repo = `/repos/${ref.owner}/${ref.repo}`;
  const pull = await restChanged(token, `${repo}/pulls/${ref.number}`, tags.pull);
  const checks = await restChanged(token, `${repo}/commits/${head}/check-runs?per_page=100`, tags.checks);
  const status = await restChanged(token, `${repo}/commits/${head}/status`, tags.status);
  return { pull: pull.etag, checks: checks.etag, status: status.etag };
}

/** Whether the viewer has a new notification since `etag`, which is how GitHub tells of activity they follow. */
export function fetchNotificationsTag(token: string, etag: string | null): Promise<Changed> {
  return restChanged(token, "/notifications?per_page=1", etag);
}
