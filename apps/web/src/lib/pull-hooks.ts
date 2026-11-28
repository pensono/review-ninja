import {
  useQuery,
  useQueryClient,
  type QueryClient,
  type QueryKey,
  type UseQueryOptions,
} from "@tanstack/react-query";
import { useCallback, useMemo } from "react";

import { ApiFailure, api, keys } from "@/lib/api";
import { buildFileDiff, type DiffInput, type FileDiff } from "@/lib/diff/model";
import type {
  ChangedFile,
  DiffSide,
  FileContent,
  MergeMethod,
  PullAction,
  PullDetail,
  PullRef,
  PullStateAction,
  PullTags,
  ReviewEvent,
} from "@/lib/github/types";
import { showToast } from "@/lib/toast";

const PULL_STALE_MS = 30_000;

export function pullQueryOptions(ref: PullRef) {
  return {
    queryKey: keys.pull(ref),
    queryFn: () => api.pull(ref),
    staleTime: PULL_STALE_MS,
  };
}

/** Some changes, like a conversation being resolved, change none of the tags `useWatchPull` asks after. */
const PULL_REFRESH_MS = 2 * 60_000;

export function usePull(ref: PullRef) {
  return useQuery({ ...pullQueryOptions(ref), refetchInterval: PULL_REFRESH_MS });
}

/** GitHub doesn't count an answer that nothing changed, so asking this often costs nothing until something does. */
const WATCH_MS = 10_000;

/**
 * Loads the pull request again as soon as GitHub says it, the checks on its head or their statuses changed. Asks
 * only while the page is in view.
 */
export function useWatchPull(ref: PullRef, head: string) {
  const client = useQueryClient();
  useQuery({
    queryKey: keys.pullTags(ref),
    queryFn: async () => {
      const previous = client.getQueryData<{ head: string; tags: PullTags }>(keys.pullTags(ref));
      // Another head has its own checks, which say nothing about whether those of the last one changed.
      const sameHead = previous?.head === head;
      const asked: PullTags = {
        pull: previous?.tags.pull ?? null,
        checks: sameHead ? previous.tags.checks : null,
        status: sameHead ? previous.tags.status : null,
      };
      const tags = await api.pullTags(ref, head, asked);
      const changed =
        previous !== undefined &&
        (tags.pull !== asked.pull || (sameHead && (tags.checks !== asked.checks || tags.status !== asked.status)));
      if (changed) {
        void client.invalidateQueries({ queryKey: keys.pull(ref) });
        void client.invalidateQueries({ queryKey: keys.mergeOptions(ref) });
      }
      return { head, tags };
    },
    refetchInterval: WATCH_MS,
    staleTime: 0,
    retry: false,
    meta: { persist: false },
  });
}

/**
 * How the viewer may merge, looked up while `enabled`. GitHub works out whether a pull request can merge
 * only once asked, so an unknown answer is asked again a few times.
 */
export function useMergeOptions(ref: PullRef, enabled: boolean) {
  return useQuery({
    queryKey: keys.mergeOptions(ref),
    queryFn: () => api.mergeOptions(ref),
    enabled,
    staleTime: 0,
    refetchInterval: (query) =>
      query.state.data?.status === "UNKNOWN" && query.state.dataUpdateCount < 4 ? 1500 : false,
    meta: { persist: false },
  });
}

/** File content at a commit never changes, so it is fetched once and kept. */
function fileQueryOptions(ref: PullRef, path: string, sha: string, base?: string) {
  return {
    queryKey: keys.file(ref, path, sha, base),
    queryFn: () => api.file(ref, path, sha, base),
    staleTime: Infinity,
    gcTime: 30 * 60_000,
    meta: { immutable: true },
  };
}

/**
 * The two commits a diff is between. For the whole pull request `base` is
 * the base branch's tip, and the diff starts at its merge base with `head`;
 * for a run of commits it is the commit before the first, which is its own
 * merge base with `head`.
 */
export interface Revision {
  base: string;
  head: string;
}

export function pullRevision(pull: PullDetail): Revision {
  return { base: pull.baseRefOid, head: pull.headRefOid };
}

/** The files a run of commits changes; disabled while `revision` is null. */
export function useCompare(ref: PullRef, revision: Revision | null) {
  return useQuery({
    queryKey: keys.compare(ref, revision?.base ?? "", revision?.head ?? ""),
    queryFn: () => api.compare(ref, revision!.base, revision!.head),
    enabled: revision !== null,
    staleTime: Infinity,
    gcTime: 30 * 60_000,
    meta: { immutable: true },
  });
}

/** Warms the cache for a file the user is likely to open next. */
export function prefetchFile(client: QueryClient, ref: PullRef, revision: Revision, file: ChangedFile) {
  if (file.status === "removed") return;
  void client.prefetchQuery(fileQueryOptions(ref, file.path, revision.head));
}

const DIFF_CACHE_SIZE = 60;
const diffCache = new Map<string, { input: DiffInput; diff: FileDiff | null }>();

/**
 * Builds a diff, reusing the previous result for the same file and inputs.
 * Returning the identical object matters beyond speed: syntax tokens are
 * cached per diff object, so revisiting a file shows it fully coloured at once.
 */
function cachedDiff(key: string, input: DiffInput): FileDiff | null {
  const hit = diffCache.get(key);
  if (
    hit &&
    hit.input.patch === input.patch &&
    hit.input.headText === input.headText &&
    hit.input.baseText === input.baseText &&
    hit.input.status === input.status
  ) {
    return hit.diff;
  }
  const diff = buildFileDiff(input);
  diffCache.delete(key);
  diffCache.set(key, { input, diff });
  if (diffCache.size > DIFF_CACHE_SIZE) {
    // Maps iterate in insertion order, so the first key is the oldest.
    diffCache.delete(diffCache.keys().next().value!);
  }
  return diff;
}

export type FileDiffState =
  | { status: "loading" }
  | { status: "ready"; diff: FileDiff }
  | { status: "unavailable"; reason: "binary" | "too-large" | "missing" }
  | { status: "error"; message: string };

/** Where the two sides of a changed file are loaded from. */
export interface FileSides {
  /** Names the two sides, for reusing a diff built from them before. */
  cacheKey: string;
  head: { queryKey: QueryKey; queryFn: () => Promise<FileContent> } & Partial<UseQueryOptions<FileContent>>;
  base: { queryKey: QueryKey; queryFn: () => Promise<FileContent> } & Partial<UseQueryOptions<FileContent>>;
}

/**
 * Loads what is needed to show a changed file and builds its diff.
 *
 * The head file plus GitHub's patch is enough in the common case. The base
 * file is fetched only when that fails: GitHub sent no patch, or the file was
 * deleted without one.
 */
export function useFileDiff(ref: PullRef, revision: Revision, file: ChangedFile): FileDiffState {
  return useDiffOfSides(
    {
      cacheKey: `${ref.owner}/${ref.repo}:${revision.base}:${revision.head}:${file.path}`,
      head: fileQueryOptions(ref, file.path, revision.head),
      base: fileQueryOptions(ref, file.previousPath ?? file.path, revision.head, revision.base),
    },
    file,
  );
}

/** Builds a changed file's diff from its patch and its head, and its base only when those are not enough. */
export function useDiffOfSides(sides: FileSides, file: ChangedFile): FileDiffState {
  const wantsHead = file.status !== "removed";
  const head = useQuery({ ...sides.head, enabled: wantsHead });
  const headSettled = !wantsHead || head.isSuccess || head.isError;
  const headText = head.data?.text ?? null;

  const { cacheKey } = sides;

  const fromHead = useMemo(
    () =>
      headSettled
        ? cachedDiff(`${cacheKey}:head`, {
            status: file.status,
            patch: file.patch,
            headText,
            baseText: null,
          })
        : null,
    [headSettled, cacheKey, file.status, file.patch, headText],
  );

  const headUnreadable = head.data?.reason === "binary" || head.data?.reason === "too-large";
  const incomplete = fromHead === null || fromHead.source === "hunks" || fromHead.source === "content";
  // A rename or mode change with no line changes has no diff to recover.
  const hasLineChanges = file.additions + file.deletions > 0;
  const wantsBase =
    headSettled && incomplete && hasLineChanges && !headUnreadable && file.status !== "added";
  const base = useQuery({ ...sides.base, enabled: wantsBase });
  const baseText = base.data?.text ?? null;

  const withBase = useMemo(
    () =>
      wantsBase && baseText !== null
        ? cachedDiff(`${cacheKey}:base`, {
            status: file.status,
            patch: file.patch,
            headText,
            baseText,
          })
        : null,
    [wantsBase, cacheKey, baseText, file.status, file.patch, headText],
  );

  if (!headSettled || (wantsBase && base.isPending)) return { status: "loading" };

  const diff = withBase ?? fromHead;
  if (diff && diff.rows.length > 0) return { status: "ready", diff };

  const reason = unreadableReason(head.data) ?? unreadableReason(base.data);
  if (reason) return { status: "unavailable", reason };
  const error = head.error ?? base.error;
  if (error) return { status: "error", message: error.message };
  // An empty file, or a rename with no content change and nothing to load.
  return { status: "ready", diff: diff ?? { rows: [], source: "patch", gaps: [], changes: [] } };
}

function unreadableReason(content: FileContent | undefined) {
  return content?.reason ?? null;
}

/** Loads a file that the pull request does not change, as it is at the head commit. */
export function useUnchangedFile(ref: PullRef, pull: PullDetail, path: string): FileDiffState {
  const head = useQuery(fileQueryOptions(ref, path, pull.headRefOid));
  const text = head.data?.text ?? null;
  const diff = useMemo(
    () =>
      text === null
        ? null
        : cachedDiff(`${ref.owner}/${ref.repo}:${pull.headRefOid}:${path}:unchanged`, {
            status: "unchanged",
            patch: null,
            headText: text,
            baseText: null,
          }),
    [ref.owner, ref.repo, pull.headRefOid, path, text],
  );

  if (head.isPending) return { status: "loading" };
  if (head.error) return { status: "error", message: head.error.message };
  const reason = unreadableReason(head.data);
  if (reason) return { status: "unavailable", reason };
  return { status: "ready", diff: diff ?? { rows: [], source: "content", gaps: [], changes: [] } };
}

export interface NewThread {
  path: string;
  body: string;
  line?: number;
  side?: DiffSide;
  startLine?: number;
  startSide?: DiffSide;
  publish: boolean;
}

export interface PullActions {
  addThread(thread: NewThread): Promise<void>;
  reply(threadId: string, body: string, publish: boolean): Promise<void>;
  /** Comments on the whole pull request, outside any review. */
  comment(body: string): Promise<void>;
  merge(method: MergeMethod, headOid: string): Promise<void>;
  setClosed(closed: boolean): Promise<void>;
  setDraft(draft: boolean): Promise<void>;
  deleteComment(commentId: string): Promise<void>;
  setResolved(threadId: string, resolved: boolean): Promise<void>;
  setViewed(path: string, viewed: boolean): Promise<void>;
  submitReview(event: ReviewEvent, body: string): Promise<void>;
  discardReview(): Promise<void>;
}

function describe(error: unknown): string {
  return error instanceof ApiFailure ? error.message : "Something went wrong";
}

/**
 * Closes or reopens a pull request, or changes whether it is a draft. Shown at once where the pull request is
 * open; the inbox, and whether it can merge, follow from GitHub.
 */
export function usePullStateChange(): (ref: PullRef, action: PullStateAction) => Promise<void> {
  const client = useQueryClient();
  return useCallback(
    async (ref, action) => {
      const queryKey = keys.pull(ref);
      const on = action.type === "closed" ? action.closed : action.draft;
      const apply = (value: boolean) => (pull: PullDetail | undefined) =>
        pull &&
        (action.type === "closed"
          ? { ...pull, state: value ? ("CLOSED" as const) : ("OPEN" as const) }
          : { ...pull, isDraft: value });
      // A reload already in flight would overwrite the local change with older data.
      await client.cancelQueries({ queryKey });
      client.setQueryData<PullDetail>(queryKey, apply(on));
      try {
        await api.act(ref, action);
      } catch (error) {
        client.setQueryData<PullDetail>(queryKey, apply(!on));
        showToast(describe(error), "error");
        throw error;
      }
      void client.invalidateQueries({ queryKey });
      void client.invalidateQueries({ queryKey: keys.inbox });
      void client.invalidateQueries({ queryKey: keys.mergeOptions(ref) });
    },
    [client],
  );
}

export function usePullActions(ref: PullRef): PullActions {
  const client = useQueryClient();
  const changeState = usePullStateChange();

  return useMemo(() => {
    const queryKey = keys.pull(ref);
    const patch = (apply: (pull: PullDetail) => PullDetail) =>
      client.setQueryData<PullDetail>(queryKey, (pull) => pull && apply(pull));

    /** Runs an action whose result is only knowable from GitHub, then reloads. */
    const thenReload = async (action: PullAction) => {
      try {
        await api.act(ref, action);
      } catch (error) {
        showToast(describe(error), "error");
        throw error;
      }
      await client.invalidateQueries({ queryKey });
    };

    /**
     * Applies a change locally first and reverses it if GitHub refuses. The
     * reversal is its own patch rather than a restored snapshot, so it cannot
     * undo other changes made in the meantime.
     */
    const optimistic = async (
      action: PullAction,
      apply: (pull: PullDetail) => PullDetail,
      revert: (pull: PullDetail) => PullDetail,
    ) => {
      // A reload already in flight would overwrite the local change with older data.
      await client.cancelQueries({ queryKey });
      patch(apply);
      try {
        await api.act(ref, action);
      } catch (error) {
        patch(revert);
        showToast(describe(error), "error");
        throw error;
      }
    };

    const withViewed = (path: string, viewed: boolean) => (pull: PullDetail) => ({
      ...pull,
      files: pull.files.map((file) =>
        file.path === path ? { ...file, viewed: viewed ? ("VIEWED" as const) : ("UNVIEWED" as const) } : file,
      ),
    });
    const withResolved = (threadId: string, resolved: boolean) => (pull: PullDetail) => ({
      ...pull,
      threads: pull.threads.map((thread) =>
        thread.id === threadId
          ? {
              ...thread,
              isResolved: resolved,
              viewerCanResolve: !resolved,
              viewerCanUnresolve: resolved,
            }
          : thread,
      ),
    });

    return {
      addThread: (thread) => thenReload({ type: "add-thread", ...thread }),
      reply: (threadId, body, publish) => thenReload({ type: "reply", threadId, body, publish }),
      comment: (body) => thenReload({ type: "comment", body }),
      merge: async (method, headOid) => {
        await thenReload({ type: "merge", method, headOid });
        void client.invalidateQueries({ queryKey: keys.inbox });
      },
      setClosed: (closed) => changeState(ref, { type: "closed", closed }),
      setDraft: (draft) => changeState(ref, { type: "draft", draft }),
      deleteComment: (commentId) => thenReload({ type: "delete-comment", commentId }),
      setResolved: (threadId, resolved) =>
        optimistic(
          { type: "resolve", threadId, resolved },
          withResolved(threadId, resolved),
          withResolved(threadId, !resolved),
        ),
      setViewed: (path, viewed) =>
        optimistic({ type: "viewed", path, viewed }, withViewed(path, viewed), withViewed(path, !viewed)),
      submitReview: async (event, body) => {
        await thenReload({ type: "submit-review", event, body });
        void client.invalidateQueries({ queryKey: keys.inbox });
      },
      discardReview: () => thenReload({ type: "discard-review" }),
    };
  }, [client, ref, changeState]);
}

/** Comments the viewer has written but not yet submitted. */
export function pendingCommentCount(pull: PullDetail): number {
  let count = 0;
  for (const thread of pull.threads) {
    for (const comment of thread.comments) if (comment.isPending) count++;
  }
  return count;
}
