import { keepPreviousData, useQuery, useQueryClient, type QueryClient } from "@tanstack/react-query";
import { useCallback, useMemo } from "react";

import { ApiFailure, api, keys } from "@/lib/api";
import { buildFileDiff } from "@/lib/diff/model";
import type { StickyModel } from "@/lib/diff/sticky-scopes";
import type { FileContent, PullDetail } from "@/lib/github/types";
import { prebuildFileDiff, useDiffOfSides, type FileDiffState } from "@/lib/pull-hooks";
import { fileSideParam, type FileSide, type SessionChanges, type SessionFile, type SessionShown } from "@/lib/sessions";
import { toggle, useSlow, withUnsent } from "@/lib/send";
import { showToast } from "@/lib/toast";

/** The sessions pinned in Cursor. Pins change rarely, so they are looked at now and then. */
export function useSessions() {
  return useQuery({ queryKey: keys.sessions, queryFn: api.sessions, staleTime: 10_000, refetchInterval: 30_000 });
}

/**
 * The pinned session working on a pull request, if one is, whose pending changes can be shown with the pull
 * request's. Undefined until that is known.
 */
export function useSessionForPull(pull: PullDetail): string | null | undefined {
  const repos = [`${pull.owner}/${pull.repo}`.toLowerCase()];
  const fork = pull.headLabel.includes(":") ? pull.headLabel.split(":")[0] : null;
  if (fork) repos.push(`${fork}/${pull.repo}`.toLowerCase());
  const query = useQuery({
    queryKey: keys.sessionForPull(pull.headRefName, repos),
    queryFn: () => api.sessionForPull(pull.headRefName, repos),
    staleTime: 30_000,
    refetchInterval: 60_000,
    meta: { persist: false },
    enabled: pull.state === "OPEN",
    retry: false,
  });
  if (pull.state !== "OPEN" || query.error) return null;
  return query.data ? query.data.id : undefined;
}

/** An agent may be at work, so its changes are looked at again every few seconds while they are in view. */
const CHANGES_INTERVAL = 4_000;

export function useSessionChanges(id: string, shown: SessionShown, enabled = true, pushedHead?: string) {
  return useQuery({
    enabled,
    queryKey: keys.sessionChangesIn(id, shown, pushedHead),
    queryFn: async () => withUnsent(keys.sessionChanges(id), await api.sessionChanges(id, shown, pushedHead)),
    staleTime: 0,
    refetchInterval: CHANGES_INTERVAL,
    placeholderData: keepPreviousData,
    meta: { persist: false },
  });
}

function sideKey(side: FileSide): string {
  return fileSideParam(side);
}

function sessionFileQuery(id: string, path: string, side: FileSide, version: string) {
  // A commit's files never change; the working tree's and the index's change with the file's version,
  // which is already part of the query key, so a given key's content is immutable.
  const fixed = typeof side === "object";
  return {
    queryKey: keys.sessionFile(id, path, sideKey(side), fixed ? "" : version),
    queryFn: (): Promise<FileContent> => api.sessionFile(id, path, side),
    staleTime: version === "unchanged" ? 0 : Infinity,
    gcTime: 10 * 60_000,
    meta: { persist: false },
  };
}

/** Warms the cache for a local session file the user is likely to open next. */
export function prefetchSessionFile(client: QueryClient, id: string, changes: SessionChanges, file: SessionFile) {
  if (file.status !== "removed") {
    void client.prefetchQuery(sessionFileQuery(id, file.path, changes.head, file.version));
  }
  const hasLineChanges = file.additions + file.deletions > 0;
  if (file.status === "removed" || (file.patch === null && hasLineChanges && file.status !== "added")) {
    void client.prefetchQuery(
      sessionFileQuery(id, file.previousPath ?? file.path, changes.base, `${file.version}:${file.staged}`),
    );
  }
}

/**
 * Loads all local/session files' contents with bounded concurrency, then pre-builds their diffs,
 * sticky scopes, and low-priority highlights so switching to any file for the first time is instant.
 */
export function warmSessionFiles(
  client: QueryClient,
  id: string,
  changes: SessionChanges,
  files: readonly SessionFile[],
  stickyModel: StickyModel | null,
): () => void {
  if (files.length === 0) return () => {};
  let cancelled = false;
  let next = 0;

  const warmOne = async (file: SessionFile) => {
    if (cancelled) return;
    const { base, head } = changes;
    const headQuery = sessionFileQuery(id, file.path, head, file.version);
    const hasLineChanges = file.additions + file.deletions > 0;
    const needsBase = file.status === "removed" || (file.patch === null && hasLineChanges && file.status !== "added");
    const baseQuery = sessionFileQuery(id, file.previousPath ?? file.path, base, `${file.version}:${file.staged}`);

    const [headContent, baseContent] = await Promise.all([
      file.status === "removed" ? Promise.resolve(undefined) : client.ensureQueryData(headQuery).catch(() => undefined),
      needsBase ? client.ensureQueryData(baseQuery).catch(() => undefined) : Promise.resolve(undefined),
    ]);
    if (cancelled) return;
    const cacheKey = `session:${id}:${sideKey(base)}:${sideKey(head)}:${file.path}:${file.version}`;
    prebuildFileDiff(cacheKey, file, headContent?.text ?? null, baseContent?.text ?? null, stickyModel);
    await new Promise((resolve) => setTimeout(resolve, 0));
  };

  const workers = Array.from({ length: Math.min(6, files.length) }, async () => {
    while (!cancelled && next < files.length) {
      await warmOne(files[next++]);
    }
  });
  void Promise.all(workers);

  return () => {
    cancelled = true;
  };
}

/** Builds a session file's diff between the sides its changes are between. */
export function useSessionFileDiff(id: string, changes: SessionChanges, file: SessionFile): FileDiffState {
  const { base, head } = changes;
  return useDiffOfSides(
    {
      cacheKey: `session:${id}:${sideKey(base)}:${sideKey(head)}:${file.path}:${file.version}`,
      head: sessionFileQuery(id, file.path, head, file.version),
      base: sessionFileQuery(id, file.previousPath ?? file.path, base, `${file.version}:${file.staged}`),
    },
    file,
  );
}

/** Lists direct files and subdirectories of a folder in a pinned local session. */
export function sessionDirectoryQuery(id: string, path: string, side: FileSide) {
  const fixed = typeof side === "object";
  return {
    queryKey: keys.sessionDirectory(id, path, sideKey(side)),
    queryFn: () => api.sessionDirectoryEntries(id, path, side),
    staleTime: fixed ? Infinity : 15_000,
    gcTime: 10 * 60_000,
    meta: { persist: false },
  };
}

/** Warms the cache for an unchanged file in a local session. */
export function prefetchSessionUnchangedFile(client: QueryClient, id: string, path: string, side: FileSide) {
  void client.prefetchQuery(sessionFileQuery(id, path, side, "unchanged"));
}

/** Loads a file from the local session that is not in the current list of changes. */
export function useSessionUnchangedFile(id: string, path: string, side: FileSide = "worktree"): FileDiffState {
  const head = useQuery(sessionFileQuery(id, path, side, "unchanged"));
  const text = head.data?.text ?? null;
  const diff = useMemo(
    () =>
      text === null
        ? null
        : buildFileDiff({
            status: "unchanged",
            patch: null,
            headText: text,
            baseText: null,
          }),
    [text],
  );

  if (head.isPending) return { status: "loading" };
  if (head.error) return { status: "error", message: head.error.message };
  if (head.data?.reason) return { status: "unavailable", reason: head.data.reason };
  return { status: "ready", diff: diff ?? { rows: [], source: "content", gaps: [], changes: [] } };
}

function describe(error: unknown): string {
  return error instanceof ApiFailure ? error.message : "Something went wrong";
}

/** A rename stages the path it came from too, so the index has the move rather than a copy. */
function stagedPaths(files: SessionFile[]): string[] {
  return [...new Set(files.flatMap((file) => (file.previousPath ? [file.path, file.previousPath] : [file.path])))];
}

/** Whether staging a file, or taking it out of the index, is slow to finish. */
export function useSlowStaging(id: string): (file: SessionFile) => boolean {
  const slow = useSlow(keys.sessionChanges(id));
  return useCallback((file) => slow(stagedPaths([file]).join("\n")), [slow]);
}

/** Stages files, or takes them out of the index. Shown at once; taken back if git refuses. */
export function useStage(id: string): (files: SessionFile[], staged: boolean) => Promise<void> {
  const client = useQueryClient();
  return useCallback(
    async (files, staged) => {
      const paths = stagedPaths(files);
      const queryKey = keys.sessionChanges(id);
      const touched = new Set(files.map((file) => file.path));
      try {
        const changed = await toggle<SessionChanges>(client, {
          queryKey,
          key: paths.join("\n"),
          on: staged,
          current: files.every((file) => file.staged),
          show: (changes, on) => ({
            ...changes,
            files: changes.files.map((file) =>
              touched.has(file.path) ? { ...file, viewed: on ? "VIEWED" : "UNVIEWED", staged: on } : file,
            ),
          }),
          send: (on) => api.stage(id, { paths, staged: on }),
        });
        if (changed) void client.invalidateQueries({ queryKey });
      } catch (error) {
        void client.invalidateQueries({ queryKey });
        showToast(describe(error), "error");
        throw error;
      }
    },
    [client, id],
  );
}
