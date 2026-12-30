import {
  useMutation,
  useMutationState,
  useQuery,
  useQueryClient,
  type QueryClient,
  type QueryKey,
  type UseQueryOptions,
} from "@tanstack/react-query";
import { useCallback, useEffect, useMemo, useState } from "react";

import { ApiFailure, api, keys, type Session } from "@/lib/api";
import { firstChangeToShow } from "@/lib/diff/first-change";
import { buildFileDiff, type DiffInput, type FileDiff } from "@/lib/diff/model";
import { computeStickyScopes, type StickyModel } from "@/lib/diff/sticky-scopes";
import { prefetchHighlight } from "@/lib/highlight/client";
import {
  affects,
  isOn,
  isOnIn,
  toggleKey,
  turned,
  withToggle,
  type PullRecord,
  type PullToggle,
} from "@/lib/github/changes";
import type {
  ActivityEntry,
  Actor,
  ChangedFile,
  CommentKind,
  DiffSide,
  FileContent,
  InboxSection,
  MergeMethod,
  PullAction,
  PullDetail,
  PullRef,
  PullStateAction,
  PullSummary,
  PullTags,
  ReactionContent,
  ReviewComment,
  ReviewEvent,
  ReviewThread,
} from "@/lib/github/types";
import { renameSavedPull, savedPullsOnly, useSavedPulls } from "@/lib/saved-pulls";
import { inOrder, sendOptimistic, toggle, useSlow, withUnsent } from "@/lib/send";
import { readCachedQuery, seedPullDetail } from "@/lib/sync";
import { showToast } from "@/lib/toast";

const PULL_STALE_MS = 30_000;

export function pullQueryOptions(ref: PullRef) {
  return {
    queryKey: keys.pull(ref),
    queryFn: async () => withUnsent(keys.pull(ref), await api.pull(ref)),
    staleTime: PULL_STALE_MS,
  };
}

/** Some changes, like a conversation being resolved, change none of the tags `useWatchPull` asks after. */
const PULL_REFRESH_MS = 2 * 60_000;

export function usePull(ref: PullRef) {
  const client = useQueryClient();
  const saved = useSavedPulls();
  const cached = readCachedQuery<PullDetail>(keys.pull(ref));
  return useQuery({
    ...pullQueryOptions(ref),
    refetchInterval: PULL_REFRESH_MS,
    ...(cached ? { initialData: cached.data, initialDataUpdatedAt: cached.updatedAt } : {}),
    placeholderData: () =>
      seedPullDetail(client, ref, [...savedPullsOnly(saved.pinned), ...savedPullsOnly(saved.recent)]),
  });
}

/** GitHub doesn't count an answer that nothing changed, so asking this often costs nothing until something does. */
const WATCH_MS = 10_000;
/** Relaxed ETag backstop while GitHub Event Streams SSE is connected (covers legacy commit statuses & in-progress checks). */
const WATCH_STREAM_CONNECTED_MS = 45_000;
const STREAM_EVENT_DEBOUNCE_MS = 350;

/** Sticky browser-session opt-out once the server reports Event Streams is unavailable (e.g. GHE or 403). */
let eventStreamsUnavailableForSession = false;

/**
 * Loads the pull request again as soon as GitHub says it, the checks on its head or their statuses changed.
 *
 * Uses GitHub Event Streams (SSE) via `/api/pulls/.../stream` when enabled for the viewer's account, relaxing ETag
 * polling from 10 s to 45 s while connected and falling back seamlessly to 10 s ETag polling whenever disconnected
 * or unavailable.
 */
export function useWatchPull(ref: PullRef, head: string) {
  const client = useQueryClient();
  const [streamConnected, setStreamConnected] = useState(false);

  const enabled = Boolean(head);

  useEffect(() => {
    if (!enabled || eventStreamsUnavailableForSession || typeof EventSource === "undefined") {
      return;
    }

    const pullRef: PullRef = { owner: ref.owner, repo: ref.repo, number: ref.number };
    const url = `/api/pulls/${encodeURIComponent(pullRef.owner)}/${encodeURIComponent(pullRef.repo)}/${pullRef.number}/stream`;
    const source = new EventSource(url);
    let debounceTimer: ReturnType<typeof setTimeout> | null = null;

    const scheduleReload = () => {
      if (debounceTimer) clearTimeout(debounceTimer);
      debounceTimer = setTimeout(() => {
        debounceTimer = null;
        void client.invalidateQueries({ queryKey: keys.pull(pullRef) });
        void client.invalidateQueries({ queryKey: keys.mergeOptions(pullRef) });
      }, STREAM_EVENT_DEBOUNCE_MS);
    };

    const onConnected = () => {
      setStreamConnected(true);
      // Event Streams has no replay: run one catch-up ETag check after attach/reconnect.
      void client.refetchQueries({ queryKey: keys.pullTags(pullRef), type: "active" });
    };

    const onChange = () => {
      scheduleReload();
    };

    const onDisconnected = () => {
      setStreamConnected(false);
    };

    const onUnavailable = () => {
      eventStreamsUnavailableForSession = true;
      setStreamConnected(false);
      source.close();
    };

    const onAuthFailed = () => {
      setStreamConnected(false);
      source.close();
    };

    source.addEventListener("connected", onConnected);
    source.addEventListener("change", onChange);
    source.addEventListener("disconnected", onDisconnected);
    source.addEventListener("unavailable", onUnavailable);
    source.addEventListener("auth_failed", onAuthFailed);
    source.onerror = () => {
      setStreamConnected(false);
    };

    return () => {
      if (debounceTimer) clearTimeout(debounceTimer);
      source.removeEventListener("connected", onConnected);
      source.removeEventListener("change", onChange);
      source.removeEventListener("disconnected", onDisconnected);
      source.removeEventListener("unavailable", onUnavailable);
      source.removeEventListener("auth_failed", onAuthFailed);
      source.close();
      setStreamConnected(false);
    };
  }, [client, enabled, ref.owner, ref.repo, ref.number]);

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
    enabled,
    refetchInterval: enabled && streamConnected ? WATCH_STREAM_CONNECTED_MS : WATCH_MS,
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
  if (file.status !== "removed") {
    void client.prefetchQuery(fileQueryOptions(ref, file.path, revision.head));
  }
  const hasLineChanges = file.additions + file.deletions > 0;
  if (file.status === "removed" || (file.patch === null && hasLineChanges && file.status !== "added")) {
    void client.prefetchQuery(fileQueryOptions(ref, file.previousPath ?? file.path, revision.head, revision.base));
  }
}

const DIFF_CACHE_SIZE = 350;
const diffCache = new Map<string, { input: DiffInput; diff: FileDiff | null }>();

/**
 * Builds a diff, reusing the previous result for the same file and inputs.
 * Returning the identical object matters beyond speed: syntax tokens and sticky scopes
 * are cached per diff object, so visiting a warmed file shows it fully coloured at once.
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

/** Pre-builds a file's cached diff, sticky scopes, and low-priority highlight so opening it renders on frame 1. */
export function prebuildFileDiff(
  cacheKey: string,
  file: ChangedFile,
  headText: string | null,
  baseText: string | null,
  stickyModel: StickyModel | null,
): void {
  const key = baseText !== null ? `${cacheKey}:base` : `${cacheKey}:head`;
  const diff = cachedDiff(key, {
    status: file.status,
    patch: file.patch,
    headText,
    baseText,
  });
  if (!diff || diff.rows.length === 0) return;
  firstChangeToShow(diff, true);
  if (stickyModel) computeStickyScopes(diff, file.path, stickyModel);
  prefetchHighlight(file.path, diff);
}

/**
 * Loads all files' contents for the Changes tab in parallel 15-file GraphQL batches, then pre-builds
 * each file's diff, sticky scopes, and background syntax highlight so every first-time switch is instant.
 */
const warmedPullBatches = new Set<string>();

export function warmPullFiles(
  client: QueryClient,
  ref: PullRef,
  revision: Revision,
  files: readonly ChangedFile[],
  stickyModel: StickyModel | null,
): () => void {
  if (files.length === 0) return () => {};
  const batchKey = `${ref.owner}/${ref.repo}@${revision.base}:${revision.head}:${files.length}:${files[0].path}`;
  if (warmedPullBatches.has(batchKey)) return () => {};
  warmedPullBatches.add(batchKey);

  // Keep large or patchless files in smaller separate chunks so one multi-MB blob never stalls 14 small files.
  const regular: ChangedFile[] = [];
  const heavy: ChangedFile[] = [];
  for (const file of files) {
    if (file.patch === null || file.additions + file.deletions > 1000) heavy.push(file);
    else regular.push(file);
  }
  const chunks: ChangedFile[][] = [];
  for (let start = 0; start < regular.length; start += 15) {
    chunks.push(regular.slice(start, start + 15));
  }
  for (let start = 0; start < heavy.length; start += 5) {
    chunks.push(heavy.slice(start, start + 5));
  }

  let cancelled = false;
  const runChunk = async (chunk: ChangedFile[]) => {
    if (cancelled) return;
    const toFetch = chunk
      .filter((file) => file.status !== "removed" && !client.getQueryData(keys.file(ref, file.path, revision.head)))
      .map((file) => file.path);
    if (toFetch.length > 0) {
      const results = await api.filesBatch(ref, revision.head, toFetch);
      if (cancelled) return;
      for (const [path, content] of Object.entries(results)) {
        client.setQueryData(keys.file(ref, path, revision.head), content);
      }
    }
    for (const file of chunk) {
      if (cancelled) return;
      const cacheKey = `${ref.owner}/${ref.repo}:${revision.base}:${revision.head}:${file.path}`;
      const head =
        file.status === "removed"
          ? undefined
          : client.getQueryData<FileContent>(keys.file(ref, file.path, revision.head));
      const headText = head?.text ?? null;
      const hasLineChanges = file.additions + file.deletions > 0;
      if (file.status === "removed" || (file.patch === null && hasLineChanges && file.status !== "added")) {
        void client.prefetchQuery(
          fileQueryOptions(ref, file.previousPath ?? file.path, revision.head, revision.base),
        );
      }
      // Skip synchronous main-thread prebuild for patchless files (which may invoke a slow Myers diff);
      // their raw content is still warmed in TanStack Query.
      if (file.patch !== null && (file.status === "removed" || head !== undefined)) {
        prebuildFileDiff(cacheKey, file, headText, null, stickyModel);
        await new Promise((resolve) => setTimeout(resolve, 0));
      }
    }
  };

  void (async () => {
    try {
      let next = 0;
      const workers = Array.from({ length: Math.min(3, chunks.length) }, async () => {
        while (!cancelled && next < chunks.length) {
          const chunk = chunks[next++];
          await runChunk(chunk);
        }
      });
      await Promise.all(workers);
    } catch {
      warmedPullBatches.delete(batchKey);
    }
  })();

  return () => {
    cancelled = true;
    warmedPullBatches.delete(batchKey);
  };
}

export type FileDiffState =
  | { status: "loading" }
  | { status: "ready"; diff: FileDiff; preview?: boolean }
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

  const preview = useMemo(
    () =>
      !headSettled && file.patch !== null
        ? cachedDiff(`${cacheKey}:preview`, {
            status: file.status,
            patch: file.patch,
            headText: null,
            baseText: null,
          })
        : null,
    [headSettled, cacheKey, file.status, file.patch],
  );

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
  const needsBaseUpfront = file.patch === null && hasLineChanges && file.status !== "added";
  const wantsBase =
    needsBaseUpfront ||
    (headSettled && incomplete && hasLineChanges && !headUnreadable && file.status !== "added");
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

  if (!headSettled || (wantsBase && base.isPending)) {
    if (preview && preview.rows.length > 0) return { status: "ready", diff: preview, preview: true };
    return { status: "loading" };
  }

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

/** Lists direct files and subdirectories in `path` at commit `sha`. */
export function directoryQueryOptions(ref: PullRef, path: string, sha: string) {
  return {
    queryKey: keys.directory(ref, path, sha),
    queryFn: () => api.directoryEntries(ref, path, sha),
    staleTime: Infinity,
    gcTime: 10 * 60_000,
    meta: { persist: false },
  };
}

/** Warms the cache for an unchanged file the user is hovering in the tree. */
export function prefetchUnchangedFile(client: QueryClient, ref: PullRef, sha: string, path: string) {
  void client.prefetchQuery(fileQueryOptions(ref, path, sha));
}

/** Loads a file that the pull request does not change, as it is at `sha` (defaulting to the head commit). */
export function useUnchangedFile(ref: PullRef, pull: PullDetail, path: string, sha = pull.headRefOid): FileDiffState {
  const head = useQuery(fileQueryOptions(ref, path, sha));
  const text = head.data?.text ?? null;
  const diff = useMemo(
    () =>
      text === null
        ? null
        : cachedDiff(`${ref.owner}/${ref.repo}:${sha}:${path}:unchanged`, {
            status: "unchanged",
            patch: null,
            headText: text,
            baseText: null,
          }),
    [ref.owner, ref.repo, sha, path, text],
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
  merge(
    method: MergeMethod,
    headOid: string,
    options?: { bypass?: boolean; isStacked?: boolean; useMergeQueue?: boolean },
  ): Promise<void>;
  enableAutoMerge(method: MergeMethod, headOid: string, options?: { isStacked?: boolean }): Promise<void>;
  disableAutoMerge(options?: { isStacked?: boolean }): Promise<void>;
  setClosed(closed: boolean): Promise<void>;
  setDraft(draft: boolean): Promise<void>;
  rename(title: string): Promise<void>;
  updateComment(commentId: string, kind: CommentKind, body: string): Promise<void>;
  deleteComment(commentId: string, kind?: CommentKind): Promise<void>;
  isDeletingComment(commentId: string): boolean;
  setResolved(threadId: string, resolved: boolean): Promise<void>;
  setViewed(path: string, viewed: boolean): Promise<void>;
  setReaction(subjectId: string, content: ReactionContent, reacted: boolean): Promise<void>;
  submitReview(event: ReviewEvent, body: string): Promise<void>;
  discardReview(): Promise<void>;
  requestReviewer(login: string, isTeam?: boolean): Promise<void>;
  removeReviewer(login: string, isTeam?: boolean): Promise<void>;
  /** Whether a change that turns what `toggle` turns, either way, is slow to reach GitHub. */
  isSlow(toggle: PullToggle): boolean;
}

function describe(error: unknown): string {
  return error instanceof ApiFailure ? error.message : "Something went wrong";
}

/** Loads again what a change to `ref` on GitHub made out of date. */
function invalidate(client: QueryClient, ref: PullRef, records: PullRecord[]) {
  const queryKeys: Record<PullRecord, QueryKey> = {
    pull: keys.pull(ref),
    "merge-options": keys.mergeOptions(ref),
    inbox: keys.inbox,
  };
  return Promise.all(records.map((record) => client.invalidateQueries({ queryKey: queryKeys[record] })));
}

/** Shows an on/off change at once and sends it on, as `toggle` does. */
async function sendToggle(client: QueryClient, ref: PullRef, action: PullToggle) {
  const queryKey = keys.pull(ref);
  const pull = client.getQueryData<PullDetail>(queryKey);
  const viewerLogin = client.getQueryData<{ signedIn: boolean; viewer?: { login: string } }>(keys.session)?.viewer?.login;
  const on = isOn(action);
  try {
    const changed = await toggle<PullDetail>(client, {
      queryKey,
      key: toggleKey(action),
      on,
      current: pull ? isOnIn(pull, action) : !on,
      show: (pull, on) => withToggle(pull, turned(action, on), viewerLogin),
      send: (on) => api.act(ref, turned(action, on)),
    });
    if (changed) await invalidate(client, ref, affects(action));
  } catch (error) {
    showToast(describe(error), "error");
    throw error;
  }
}

/**
 * Sends a change whose result only GitHub can tell, after any sent to the same pull request before it, so that a
 * comment added just before submitting the review is in it. Then loads again what it made out of date.
 */
async function sendOnce(client: QueryClient, ref: PullRef, action: PullAction) {
  try {
    await inOrder(`${ref.owner}/${ref.repo}#${ref.number}`, () => api.act(ref, action));
  } catch (error) {
    showToast(describe(error), "error");
    throw error;
  }
  await invalidate(client, ref, affects(action));
}

let nextOptimisticId = 0;

function makeOptimisticId() {
  return `optimistic:${++nextOptimisticId}`;
}

function escapeHTML(text: string): string {
  return text
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;")
    .replaceAll("'", "&#39;");
}

function formatInlineMarkdown(escaped: string): string {
  return escaped.replace(/`([^`\n]+)`/g, "<code>$1</code>");
}

/**
 * Renders plain comment text into safe temporary HTML while GitHub processes the real comment.
 * Replaced by GitHub's rendered `bodyHTML` as soon as the post completes.
 */
export function optimisticBodyHTML(markdown: string): string {
  const normalized = markdown.replace(/\r\n?/g, "\n").trim();
  if (!normalized) return "";
  const parts: string[] = [];
  const fence = /```([^\n`]*)\n([\s\S]*?)```/g;
  let lastIndex = 0;

  const pushProse = (segment: string) => {
    for (const block of segment.split(/\n{2,}/)) {
      const trimmed = block.trim();
      if (!trimmed) continue;
      const html = trimmed
        .split("\n")
        .map((line) => formatInlineMarkdown(escapeHTML(line)))
        .join("<br />");
      parts.push(`<p>${html}</p>`);
    }
  };

  for (const match of normalized.matchAll(fence)) {
    const start = match.index ?? 0;
    if (start > lastIndex) pushProse(normalized.slice(lastIndex, start));
    const code = escapeHTML(match[2].replace(/\n$/, ""));
    parts.push(`<pre><code>${code}</code></pre>`);
    lastIndex = start + match[0].length;
  }
  if (lastIndex < normalized.length) pushProse(normalized.slice(lastIndex));
  return parts.join("");
}

function viewerActor(client: QueryClient): Actor | null {
  const viewer = client.getQueryData<Session>(keys.session)?.viewer;
  return viewer ? { login: viewer.login, avatarUrl: viewer.avatarUrl } : null;
}

/**
 * Sends a comment optimistically: shows it in the pull request cache right away with `isSending: true`,
 * sends the request in order, and replaces it with GitHub's confirmed comment on refresh.
 */
async function sendCommentOptimistic(
  client: QueryClient,
  ref: PullRef,
  action: PullAction,
  id: string,
  apply: (pull: PullDetail) => PullDetail,
  remove: (pull: PullDetail) => PullDetail,
) {
  try {
    await sendOptimistic<PullDetail>(client, {
      queryKey: keys.pull(ref),
      queue: `${ref.owner}/${ref.repo}#${ref.number}`,
      id,
      apply,
      remove,
      send: () => api.act(ref, action),
      refresh: () => invalidate(client, ref, affects(action)),
    });
  } catch (error) {
    showToast(describe(error), "error");
    throw error;
  }
}

/**
 * Closes or reopens a pull request, or changes whether it is a draft. Shown at once where the pull request is
 * open; the inbox, and whether it can merge, follow from GitHub.
 */
export function usePullStateChange(): (ref: PullRef, action: PullStateAction) => Promise<void> {
  const client = useQueryClient();
  return useCallback((ref, action) => sendToggle(client, ref, action), [client]);
}

function applyPullTitle(client: QueryClient, ref: PullRef, title: string) {
  client.setQueryData<PullDetail>(keys.pull(ref), (pull) =>
    pull && pull.title !== title ? { ...pull, title } : pull,
  );
  client.setQueriesData<InboxSection>({ queryKey: keys.inbox }, (section) => {
    if (!section || !("pulls" in section) || !Array.isArray(section.pulls)) return section;
    let changed = false;
    const pulls = section.pulls.map((pull) => {
      if (pull.owner !== ref.owner || pull.repo !== ref.repo || pull.number !== ref.number || pull.title === title) {
        return pull;
      }
      changed = true;
      return { ...pull, title };
    });
    return changed ? { ...section, pulls } : section;
  });
  renameSavedPull(ref, title);
}

async function sendRename(client: QueryClient, ref: PullRef, title: string, fallbackPrevious?: string) {
  const trimmed = title.trim();
  if (!trimmed) return;
  const previous = client.getQueryData<PullDetail>(keys.pull(ref))?.title ?? fallbackPrevious;
  if (previous === trimmed) return;
  applyPullTitle(client, ref, trimmed);
  try {
    await inOrder(`${ref.owner}/${ref.repo}#${ref.number}`, () =>
      api.act(ref, { type: "rename", title: trimmed }),
    );
  } catch (error) {
    if (previous !== undefined) applyPullTitle(client, ref, previous);
    showToast(describe(error), "error");
    throw error;
  }
  await invalidate(client, ref, affects({ type: "rename", title: trimmed }));
}

/** Renames a pull request on GitHub, updating the open view, inbox sections, and saved lists optimistically. */
export function useRenamePull(): (pull: PullSummary, title: string) => Promise<void> {
  const client = useQueryClient();
  return useCallback(
    (pull, title) =>
      sendRename(client, { owner: pull.owner, repo: pull.repo, number: pull.number }, title, pull.title),
    [client],
  );
}

export function usePullActions(ref: PullRef): PullActions {
  const client = useQueryClient();
  const slow = useSlow(keys.pull(ref));
  // A comment can appear in the timeline, a thread, and the pending review at the same time.
  type DeleteComment = Extract<PullAction, { type: "delete-comment" }>;
  const deletionKey = [...keys.pull(ref), "delete-comment"];
  const { mutateAsync: remove } = useMutation({
    mutationKey: deletionKey,
    mutationFn: (action: DeleteComment) => sendOnce(client, ref, action),
    networkMode: "always",
  });
  const deleting = useMutationState({
    filters: { mutationKey: deletionKey, status: "pending" },
    select: (mutation) => (mutation.state.variables as DeleteComment).commentId,
  });

  return useMemo(() => {
    const once = (action: PullAction) => sendOnce(client, ref, action);
    const turn = (action: PullToggle) => sendToggle(client, ref, action);
    return {
      addThread: (thread) => {
        const id = makeOptimisticId();
        const author = viewerActor(client);
        const now = new Date().toISOString();
        const bodyHTML = optimisticBodyHTML(thread.body);
        const makeThread = (pull: PullDetail): ReviewThread => {
          const comment: ReviewComment = {
            id,
            author,
            bodyHTML,
            createdAt: now,
            isPending: !thread.publish || pull.pendingReviewId !== null,
            viewerCanDelete: false,
            url: "",
            isSending: true,
          };
          return {
            id,
            path: thread.path,
            line: thread.line ?? null,
            startLine: thread.startLine ?? null,
            side: thread.side ?? "RIGHT",
            startSide: thread.startSide ?? null,
            subjectType: thread.line === undefined ? "FILE" : "LINE",
            isResolved: false,
            isOutdated: false,
            viewerCanReply: false,
            viewerCanResolve: false,
            viewerCanUnresolve: false,
            comments: [comment],
          };
        };
        return sendCommentOptimistic(
          client,
          ref,
          { type: "add-thread", ...thread },
          id,
          (pull) =>
            pull.threads.some((existing) => existing.id === id)
              ? pull
              : { ...pull, threads: [...pull.threads, makeThread(pull)] },
          (pull) => ({ ...pull, threads: pull.threads.filter((existing) => existing.id !== id) }),
        );
      },
      reply: (threadId, body, publish) => {
        const id = makeOptimisticId();
        const author = viewerActor(client);
        const now = new Date().toISOString();
        const bodyHTML = optimisticBodyHTML(body);
        return sendCommentOptimistic(
          client,
          ref,
          { type: "reply", threadId, body, publish },
          id,
          (pull) => {
            const comment: ReviewComment = {
              id,
              author,
              bodyHTML,
              createdAt: now,
              isPending: !publish || pull.pendingReviewId !== null,
              viewerCanDelete: false,
              url: "",
              isSending: true,
            };
            let changed = false;
            const threads = pull.threads.map((thread) => {
              if (thread.id !== threadId || thread.comments.some((c) => c.id === id)) return thread;
              changed = true;
              return { ...thread, comments: [...thread.comments, comment] };
            });
            return changed ? { ...pull, threads } : pull;
          },
          (pull) => ({
            ...pull,
            threads: pull.threads.map((thread) =>
              thread.id === threadId
                ? { ...thread, comments: thread.comments.filter((c) => c.id !== id) }
                : thread,
            ),
          }),
        );
      },
      comment: (body) => {
        const id = makeOptimisticId();
        const author = viewerActor(client);
        const entry: ActivityEntry = {
          id,
          author,
          at: new Date().toISOString(),
          kind: { type: "comment" },
          bodyHTML: optimisticBodyHTML(body),
          automated: false,
          hiddenReason: null,
          isSending: true,
        };
        return sendCommentOptimistic(
          client,
          ref,
          { type: "comment", body },
          id,
          (pull) =>
            pull.activity.some((existing) => existing.id === id)
              ? pull
              : { ...pull, activity: [...pull.activity, entry] },
          (pull) => ({ ...pull, activity: pull.activity.filter((existing) => existing.id !== id) }),
        );
      },
      merge: (method, headOid, options) =>
        once({
          type: "merge",
          method,
          headOid,
          ...(options?.bypass ? { bypass: true } : {}),
          ...(options?.isStacked ? { isStacked: true } : {}),
          ...(options?.useMergeQueue ? { useMergeQueue: true } : {}),
        }),
      enableAutoMerge: (method, headOid, options) =>
        once({
          type: "enable-auto-merge",
          method,
          headOid,
          ...(options?.isStacked ? { isStacked: true } : {}),
        }),
      disableAutoMerge: (options) =>
        once({
          type: "disable-auto-merge",
          ...(options?.isStacked ? { isStacked: true } : {}),
        }),
      setClosed: (closed) => turn({ type: "closed", closed }),
      setDraft: (draft) => turn({ type: "draft", draft }),
      rename: (title) => sendRename(client, ref, title),
      updateComment: (commentId, kind, body) => {
        const id = makeOptimisticId();
        const nextHTML = optimisticBodyHTML(body);
        const current = client.getQueryData<PullDetail>(keys.pull(ref));
        let prevBody: string | undefined;
        let prevHTML: string | undefined;
        if (current) {
          if (kind === "review-comment") {
            for (const thread of current.threads) {
              const found = thread.comments.find((c) => c.id === commentId);
              if (found) {
                prevBody = found.body;
                prevHTML = found.bodyHTML;
                break;
              }
            }
          } else {
            const found = current.activity.find((entry) => entry.id === commentId);
            if (found) {
              prevBody = found.body;
              prevHTML = found.bodyHTML;
            }
          }
        }
        const applyBody = (pull: PullDetail, nextRaw: string | undefined, html: string): PullDetail => {
          if (kind === "review-comment") {
            return {
              ...pull,
              threads: pull.threads.map((thread) =>
                thread.comments.some((c) => c.id === commentId)
                  ? {
                      ...thread,
                      comments: thread.comments.map((c) =>
                        c.id === commentId ? { ...c, body: nextRaw, bodyHTML: html } : c,
                      ),
                    }
                  : thread,
              ),
              activity: pull.activity.map((entry) =>
                entry.kind.type === "review" && entry.kind.inline.some((item) => item.comment.id === commentId)
                  ? {
                      ...entry,
                      kind: {
                        ...entry.kind,
                        inline: entry.kind.inline.map((item) =>
                          item.comment.id === commentId
                            ? { ...item, comment: { ...item.comment, body: nextRaw, bodyHTML: html } }
                            : item,
                        ),
                      },
                    }
                  : entry,
              ),
            };
          }
          return {
            ...pull,
            activity: pull.activity.map((entry) =>
              entry.id === commentId ? { ...entry, body: nextRaw, bodyHTML: html } : entry,
            ),
          };
        };
        return sendCommentOptimistic(
          client,
          ref,
          { type: "update-comment", commentId, kind, body },
          id,
          (pull) => applyBody(pull, body, nextHTML),
          (pull) => (prevHTML !== undefined ? applyBody(pull, prevBody, prevHTML) : pull),
        );
      },
      deleteComment: (commentId, kind) => remove({ type: "delete-comment", commentId, kind }),
      isDeletingComment: (commentId) => deleting.includes(commentId),
      setResolved: (threadId, resolved) => turn({ type: "resolve", threadId, resolved }),
      setViewed: (path, viewed) => turn({ type: "viewed", path, viewed }),
      setReaction: (subjectId, content, reacted) => turn({ type: "react", subjectId, content, reacted }),
      submitReview: (event, body) => once({ type: "submit-review", event, body }),
      discardReview: () => once({ type: "discard-review" }),
      requestReviewer: (login, isTeam) => once({ type: "request-reviewer", login, ...(isTeam ? { isTeam: true } : {}) }),
      removeReviewer: (login, isTeam) => once({ type: "remove-reviewer", login, ...(isTeam ? { isTeam: true } : {}) }),
      isSlow: (toggle) => slow(toggleKey(toggle)),
    };
  }, [client, ref, slow, remove, deleting]);
}

/** Comments the viewer has written but not yet submitted. */
export function pendingCommentCount(pull: PullDetail): number {
  let count = 0;
  for (const thread of pull.threads) {
    for (const comment of thread.comments) if (comment.isPending) count++;
  }
  return count;
}
