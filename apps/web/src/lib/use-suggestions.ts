"use client";

import { keepPreviousData, useQuery, useQueryClient } from "@tanstack/react-query";
import { useEffect, useState } from "react";

import { api, keys } from "@/lib/api";
import type { InboxSection, PullSummary } from "@/lib/github/types";
import { matchSuggestions, suggestionRepos, type SuggestionKind, typedEntry } from "@/lib/suggestions";

const STALE = 10 * 60_000;

/**
 * What to offer for the entry being typed in a rule field while it is focused: people and repositories
 * from the inbox first, then what GitHub knows. `listedRepos` scopes people and labels to the rule's
 * repositories when it has any.
 */
export function useSuggestions(
  kind: SuggestionKind | undefined,
  text: string,
  listedRepos: readonly string[],
  active: boolean,
): string[] {
  const client = useQueryClient();
  const entry = typedEntry(text).replace(/^@/, "");
  const [query, setQuery] = useState(entry);
  useEffect(() => {
    const timer = setTimeout(() => setQuery(entry), 200);
    return () => clearTimeout(timer);
  }, [entry]);

  const known = active
    ? client
        .getQueriesData<InboxSection | PullSummary[]>({ queryKey: keys.inbox })
        .flatMap(([, data]) => (!data ? [] : Array.isArray(data) ? data : data.pulls))
    : [];
  const seenRepos = known.map((pull) => `${pull.owner}/${pull.repo}`);
  const scope = suggestionRepos(listedRepos, seenRepos);

  const repos = useQuery({
    queryKey: keys.suggestions("repos", "", []),
    queryFn: () => api.suggestions("repos", "", []),
    enabled: active && kind === "repos",
    staleTime: STALE,
  });
  const labels = useQuery({
    queryKey: keys.suggestions("labels", "", scope),
    queryFn: () => api.suggestions("labels", "", scope),
    enabled: active && kind === "labels" && scope.length > 0,
    staleTime: STALE,
  });
  const people = useQuery({
    queryKey: keys.suggestions("people", query, scope),
    queryFn: () => api.suggestions("people", query, scope),
    enabled: active && kind === "people" && query.length > 0,
    staleTime: STALE,
    placeholderData: keepPreviousData,
    meta: { persist: false },
  });

  if (!active || !kind) return [];
  const candidates =
    kind === "people"
      ? [...known.flatMap((pull) => (pull.author ? [pull.author.login] : [])), ...(people.data ?? [])]
      : kind === "repos"
        ? [...seenRepos, ...(repos.data ?? [])]
        : (labels.data ?? []);
  return matchSuggestions(candidates, text);
}
