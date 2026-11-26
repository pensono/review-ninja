import { keepPreviousData, useQuery, useQueryClient } from "@tanstack/react-query";
import { useCallback } from "react";

import { ApiFailure, api, keys } from "@/lib/api";
import type { FileContent, PullDetail } from "@/lib/github/types";
import { useDiffOfSides, type FileDiffState } from "@/lib/pull-hooks";
import type { FileSide, SessionChanges, SessionFile, SessionShown } from "@/lib/sessions";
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

export function useSessionChanges(id: string, shown: SessionShown, enabled = true) {
  return useQuery({
    enabled,
    queryKey: keys.sessionChangesIn(id, shown),
    queryFn: () => api.sessionChanges(id, shown),
    staleTime: 0,
    refetchInterval: CHANGES_INTERVAL,
    placeholderData: keepPreviousData,
    meta: { persist: false },
  });
}

function sideKey(side: FileSide): string {
  return typeof side === "object" ? side.oid : side;
}

function sessionFileQuery(id: string, path: string, side: FileSide, version: string) {
  // A commit's files never change; the working tree's and the index's change with the file's version.
  const fixed = typeof side === "object";
  return {
    queryKey: keys.sessionFile(id, path, sideKey(side), fixed ? "" : version),
    queryFn: (): Promise<FileContent> => api.sessionFile(id, path, side),
    staleTime: fixed ? Infinity : 0,
    gcTime: 10 * 60_000,
    meta: { persist: false },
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

function describe(error: unknown): string {
  return error instanceof ApiFailure ? error.message : "Something went wrong";
}

/**
 * Stages files, or takes them out of the index. Shown at once; taken back if git refuses. A rename stages the path
 * it came from too, so the index has the move rather than a copy.
 */
export function useStage(id: string): (files: SessionFile[], staged: boolean) => Promise<void> {
  const client = useQueryClient();
  return useCallback(
    async (files, staged) => {
      const paths = [
        ...new Set(files.flatMap((file) => (file.previousPath ? [file.path, file.previousPath] : [file.path]))),
      ];
      const queryKey = keys.sessionChanges(id);
      const touched = new Set(files.map((file) => file.path));
      const apply = (value: boolean) =>
        client.setQueriesData<SessionChanges>({ queryKey }, (changes) =>
          changes
            ? {
                ...changes,
                files: changes.files.map((file) =>
                  touched.has(file.path)
                    ? { ...file, viewed: value ? ("VIEWED" as const) : ("UNVIEWED" as const), staged: value }
                    : file,
                ),
              }
            : changes,
        );
      // A look at the changes already on its way would undo the change with what git said before it.
      await client.cancelQueries({ queryKey });
      apply(staged);
      try {
        await api.stage(id, { paths, staged });
      } catch (error) {
        apply(!staged);
        showToast(describe(error), "error");
        throw error;
      } finally {
        void client.invalidateQueries({ queryKey });
      }
    },
    [client, id],
  );
}
