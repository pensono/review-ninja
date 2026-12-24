import { hashKey, type QueryClient, type QueryKey, type QueryPersister } from "@tanstack/react-query";

import { keys, type Session } from "@/lib/api";
import type { InboxSection, PullDetail, PullRef, PullSummary } from "@/lib/github/types";
import { clearReviewerCandidatesCache } from "@/lib/reviewer-candidates-cache";

import { clear, read, readSync, removeMatching, write } from "./store";

declare module "@tanstack/react-query" {
  interface Register {
    queryMeta: {
      /** Set to false for queries whose results are not worth keeping between visits. */
      persist?: boolean;
      /** Set for data that never changes, like a file at a commit, so a kept copy is used without asking GitHub. */
      immutable?: boolean;
    };
  }
}

/**
 * Keeps a local copy of every query's last result. The first fetch of a query in
 * a visit shows that copy at once, with its real age, and then asks GitHub.
 */
export const syncPersister: QueryPersister = async (queryFn, context, query) => {
  if (query.meta?.persist === false) return queryFn(context);
  if (query.state.data === undefined) {
    const stored = await read(query.queryHash);
    if (stored && query.state.data === undefined) {
      if (query.meta?.immutable) return stored.data;
      query.setState({ data: stored.data, dataUpdatedAt: stored.updatedAt, status: "success", error: null });
    }
  }
  const data = await queryFn(context);
  if (!(data && typeof data === "object" && (data as { isPartial?: boolean }).isPartial)) {
    void write(query.queryHash, data);
  }
  return data;
};

/** Synchronously reads a recently synced query value from the in-memory store mirror, if present. */
export function readCachedQuery<T>(key: QueryKey): { data: T; updatedAt: number } | undefined {
  const stored = readSync(hashKey(key));
  return stored ? { data: stored.data as T, updatedAt: stored.updatedAt } : undefined;
}

/** Builds a partial `PullDetail` from an already-synced `PullSummary` for immediate frame-1 rendering. */
export function partialPullDetail(summary: PullSummary, viewerLogin?: string): PullDetail {
  const viewerDidAuthor = Boolean(
    summary.author?.login && viewerLogin && summary.author.login.toLowerCase() === viewerLogin.toLowerCase(),
  );
  return {
    ...summary,
    additions: 0,
    deletions: 0,
    changedFiles: 0,
    bodyHTML: "",
    reactions: [],
    viewerCanReact: false,
    baseRefName: "",
    baseRefOid: "",
    headRefName: summary.headRefName ?? "",
    headRefOid: "",
    headLabel: summary.headRefName ?? "",
    commitCount: 0,
    commits: [],
    viewerDidAuthor,
    pendingReviewId: null,
    viewerHasReviewed: false,
    viewerLatestReview: null,
    files: [],
    filesTruncated: false,
    threads: [],
    reviewers: [],
    activity: [],
    bots: [],
    checks: [],
    previewPages: [],
    isPartial: true,
  };
}

/**
 * Looks up a pull request summary already synced in the sidebar inbox, triage lists, or saved pulls,
 * returning a partial `PullDetail` that the sync layer can surface while full detail loads.
 */
export function seedPullDetail(
  client: QueryClient,
  ref: PullRef,
  extraSummaries: readonly PullSummary[] = [],
): PullDetail | undefined {
  const owner = ref.owner.toLowerCase();
  const repo = ref.repo.toLowerCase();
  const matches = (pull: PullSummary) =>
    pull.number === ref.number && pull.owner.toLowerCase() === owner && pull.repo.toLowerCase() === repo;
  const viewerLogin = client.getQueryData<Session>(keys.session)?.viewer?.login;

  for (const key of [keys.inbox, keys.triage]) {
    for (const [, data] of client.getQueriesData<InboxSection | PullSummary[]>({ queryKey: key })) {
      if (!data) continue;
      const pulls = Array.isArray(data) ? data : data.pulls;
      const found = pulls.find(matches);
      if (found) return partialPullDetail(found, viewerLogin);
    }
  }
  const extra = extraSummaries.find(matches);
  return extra ? partialPullDetail(extra, viewerLogin) : undefined;
}

/** Forgets the local copies of every query whose key starts with `prefix`. */
export function forgetQueries(prefix: QueryKey) {
  return removeMatching(JSON.stringify(prefix).slice(0, -1));
}

/** Forgets everything kept locally, for when the user signs out. */
export function forgetEverything() {
  for (const key of Object.keys(localStorage)) {
    if (key === ACCOUNT_KEY || key.startsWith(LEGACY_INBOX_PREFIX)) localStorage.removeItem(key);
  }
  clearReviewerCandidatesCache();
  return clear();
}

/** Where inbox lists were kept before this store existed. */
const LEGACY_INBOX_PREFIX = "review-ninja:inbox:";

const ACCOUNT_KEY = "review-ninja:account";

/**
 * Records who the local copy belongs to. When a different account signs in, what
 * was kept for the previous one is dropped, along with anything already shown.
 */
export async function claimAccount(client: QueryClient, login: string, sessionKey: QueryKey) {
  const previous = localStorage.getItem(ACCOUNT_KEY);
  if (previous === login) return;
  localStorage.setItem(ACCOUNT_KEY, login);
  if (previous === null) return;
  clearReviewerCandidatesCache();
  await clear();
  const session = JSON.stringify(sessionKey);
  client.removeQueries({ predicate: (query) => query.queryHash !== session });
}
