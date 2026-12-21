"use client";

import { keepPreviousData, useQuery, useQueryClient } from "@tanstack/react-query";
import { useEffect, useState } from "react";

import { api, keys } from "@/lib/api";
import { actorSearchLogin, type InboxSection, type PullSummary, type ReviewerCandidate, type Viewer } from "@/lib/github/types";
import { isOrgScope, orgScopeName } from "@/lib/priority";
import { reviewerMatchScore } from "@/lib/review";
import { savedPullsOnly, useSavedPulls } from "@/lib/saved-pulls";
import { matchSuggestions, type SuggestionKind, typedEntry } from "@/lib/suggestions";

const STALE = 10 * 60_000;

export type SuggestionItem = {
  value: string;
  name?: string | null;
  avatarUrl?: string | null;
  color?: string | null;
  group?: ReviewerCandidate["group"];
};

function concreteRepoScope(listedRepos: readonly string[], fallback: readonly string[]): string[] {
  const resolved: string[] = [];
  const seen = new Set<string>();
  for (const entry of listedRepos) {
    const org = orgScopeName(entry);
    if (org) {
      const prefix = `${org.toLowerCase()}/`;
      for (const repo of fallback) {
        if (repo.toLowerCase().startsWith(prefix)) {
          const key = repo.toLowerCase();
          if (!seen.has(key)) {
            seen.add(key);
            resolved.push(repo);
          }
        }
      }
    } else {
      const key = entry.toLowerCase();
      if (!seen.has(key)) {
        seen.add(key);
        resolved.push(entry);
      }
    }
  }
  return (resolved.length > 0 ? resolved : fallback).slice(0, 5);
}

/**
 * Rich suggestion items for a rule or triage token field while it is focused:
 * recently active repositories and people first (ordered by recency), then what GitHub knows.
 * `listedRepos` scopes people and labels to the rule's repositories when it has any.
 * `excluding` omits items that are already selected as chips.
 */
export function useSuggestionItems(
  kind: SuggestionKind | undefined,
  text: string,
  listedRepos: readonly string[],
  active: boolean,
  excluding: readonly string[] = [],
): SuggestionItem[] {
  const client = useQueryClient();
  const saved = useSavedPulls();
  const entry = typedEntry(text).replace(/^@/, "");
  const [query, setQuery] = useState(entry);
  useEffect(() => {
    const timer = setTimeout(() => setQuery(entry), 160);
    return () => clearTimeout(timer);
  }, [entry]);

  // Gather all locally known pulls and rank them most-recently-active first.
  const recentPulls: PullSummary[] = [];
  if (active) {
    const byId = new Map<string, { pull: PullSummary; rank: number }>();
    const record = (pull: PullSummary, boostMs = 0) => {
      const rank = Date.parse(pull.updatedAt) + boostMs;
      const existing = byId.get(pull.id);
      if (existing && existing.rank >= rank) return;
      byId.set(pull.id, { pull, rank });
    };
    const recents = savedPullsOnly(saved.recent);
    recents.forEach((pull, idx) => record(pull, Math.max(0, 100 - idx) * 60_000));
    for (const pull of savedPullsOnly(saved.pinned)) record(pull);
    for (const key of [keys.inbox, keys.triage]) {
      for (const [, data] of client.getQueriesData<InboxSection | PullSummary[]>({ queryKey: key })) {
        if (!data) continue;
        const pulls = Array.isArray(data) ? data : data.pulls;
        for (const pull of pulls) record(pull);
      }
    }
    recentPulls.push(
      ...[...byId.values()].sort((a, b) => b.rank - a.rank).map((item) => item.pull),
    );
  }

  const recentUniqueRepos: string[] = [];
  const seenRepoKeys = new Set<string>();
  for (const pull of recentPulls) {
    const repo = `${pull.owner}/${pull.repo}`;
    const key = repo.toLowerCase();
    if (!seenRepoKeys.has(key)) {
      seenRepoKeys.add(key);
      recentUniqueRepos.push(repo);
    }
  }
  const scope = concreteRepoScope(listedRepos, recentUniqueRepos);

  const repos = useQuery({
    queryKey: keys.suggestions("repos", "", []),
    queryFn: () => api.suggestions("repos", "", []),
    enabled: active && kind === "repos",
    staleTime: STALE,
  });
  const labels = useQuery({
    queryKey: keys.suggestions("labels", "", scope),
    queryFn: () => api.labelSuggestions(scope),
    enabled: active && kind === "labels" && scope.length > 0,
    staleTime: STALE,
  });
  const repoPeople = useQuery({
    queryKey: keys.suggestions("people", "", scope),
    queryFn: () => api.peopleSuggestions("", scope),
    enabled: active && kind === "people" && scope.length > 0,
    staleTime: STALE,
  });
  const globalPeople = useQuery({
    queryKey: keys.suggestions("people", query, []),
    queryFn: () => api.peopleSuggestions(query, []),
    enabled: active && kind === "people" && query.length > 0,
    staleTime: STALE,
    placeholderData: keepPreviousData,
    meta: { persist: false },
  });

  if (!active || !kind) return [];

  if (kind === "people") {
    const recencyRank = new Map<string, number>();
    const localAvatars = new Map<string, string>();
    for (const pull of recentPulls) {
      if (!pull.author) continue;
      const key = actorSearchLogin(pull.author).toLowerCase();
      if (!recencyRank.has(key)) {
        recencyRank.set(key, recencyRank.size);
        if (pull.author.avatarUrl) localAvatars.set(key, pull.author.avatarUrl);
      }
    }

    const priority = (group: ReviewerCandidate["group"]) => (group === "org" ? 0 : group === "participant" ? 1 : 2);
    const merged: ReviewerCandidate[] = [];
    const indexByKey = new Map<string, number>();
    const merge = (candidate: ReviewerCandidate) => {
      const key = candidate.login.toLowerCase();
      if (!key) return;
      const idx = indexByKey.get(key);
      if (idx !== undefined) {
        if (priority(candidate.group) < priority(merged[idx].group)) {
          merged[idx] = { ...merged[idx], group: candidate.group };
        }
        if (!merged[idx].name && candidate.name) merged[idx] = { ...merged[idx], name: candidate.name };
        if (!merged[idx].avatarUrl && candidate.avatarUrl) {
          merged[idx] = { ...merged[idx], avatarUrl: candidate.avatarUrl };
        }
      } else {
        indexByKey.set(key, merged.length);
        merged.push(candidate);
      }
    };

    for (const candidate of repoPeople.data ?? []) merge(candidate);
    const session = client.getQueryData<{ signedIn: boolean; viewer?: Viewer }>(keys.session);
    if (session?.viewer) {
      merge({
        login: session.viewer.login,
        name: session.viewer.name,
        avatarUrl: session.viewer.avatarUrl,
        group: "org",
      });
    }
    for (const pull of recentPulls) {
      if (pull.author) {
        merge({
          login: actorSearchLogin(pull.author),
          name: null,
          avatarUrl: pull.author.avatarUrl,
          group: "participant",
        });
      }
    }
    for (const candidate of globalPeople.data ?? []) merge(candidate);

    const taken = new Set([
      ...excluding.map((v) => v.trim().replace(/^@/, "").toLowerCase()),
      ...text
        .split(",")
        .slice(0, -1)
        .map((v) => v.trim().replace(/^@/, "").toLowerCase()),
    ]);
    const stripped = entry.trim();
    const hasQuery = stripped.length > 0;

    const rankGroup = (group: ReviewerCandidate["group"], limit: number): SuggestionItem[] => {
      const scored: { index: number; score: number; recency: number; candidate: ReviewerCandidate }[] = [];
      merged.forEach((candidate, index) => {
        if (candidate.group !== group) return;
        const key = candidate.login.toLowerCase();
        if (taken.has(key)) return;
        const score = reviewerMatchScore(stripped, candidate);
        if (score === null) return;
        scored.push({ index, score, recency: recencyRank.get(key) ?? Number.MAX_SAFE_INTEGER, candidate });
      });
      scored.sort((a, b) => {
        if (hasQuery && a.score !== b.score) return b.score - a.score;
        if (a.recency !== b.recency) return a.recency - b.recency;
        return a.index - b.index;
      });
      return scored.slice(0, limit).map(({ candidate }) => ({
        value: candidate.login,
        name: candidate.name,
        avatarUrl:
          candidate.avatarUrl ??
          localAvatars.get(candidate.login.toLowerCase()) ??
          (candidate.login.toLowerCase().endsWith("[bot]")
            ? `https://github.com/apps/${encodeURIComponent(candidate.login.slice(0, -5))}.png?size=64`
            : candidate.login.includes("[")
              ? null
              : `https://github.com/${encodeURIComponent(candidate.login)}.png?size=64`),
        group: candidate.group,
      }));
    };

    const orgItems = rankGroup("org", 20);
    const participantItems = rankGroup("participant", 10);
    const githubItems = hasQuery ? rankGroup("github", 6) : [];
    return [...orgItems, ...participantItems, ...githubItems];
  }

  if (kind === "labels") {
    const colorByKey = new Map<string, string>();
    const orderedNames: string[] = [];
    const seenNames = new Set<string>();
    const recordLabel = (name: string, color: string | null) => {
      const key = name.toLowerCase();
      if (!colorByKey.has(key) && color) colorByKey.set(key, color);
      if (!seenNames.has(key)) {
        seenNames.add(key);
        orderedNames.push(name);
      }
    };
    for (const pull of recentPulls) {
      for (const label of pull.labels ?? []) recordLabel(label.name, label.color);
    }
    for (const label of labels.data ?? []) recordLabel(label.name, label.color);
    const combinedText = excluding.length > 0 ? `${excluding.join(", ")}, ${text}` : text;
    return matchSuggestions(orderedNames, combinedText, 15).map((value) => ({
      value,
      color: colorByKey.get(value.toLowerCase()) ?? null,
    }));
  }

  const remote = repos.data ?? [];
  const remoteOrgs = remote.filter((entry) => isOrgScope(entry));
  const remoteRepos = remote.filter((entry) => !isOrgScope(entry));

  const knownOrgSet = new Set(remoteOrgs.map((org) => org.toLowerCase()));
  const orderedOrgs: string[] = [];
  const seenOrgs = new Set<string>();
  for (const repo of recentUniqueRepos) {
    const slash = repo.indexOf("/");
    if (slash > 0) {
      const orgEntry = `${repo.slice(0, slash)}/*`;
      const key = orgEntry.toLowerCase();
      if (knownOrgSet.has(key) && !seenOrgs.has(key)) {
        seenOrgs.add(key);
        orderedOrgs.push(orgEntry);
      }
    }
  }
  for (const org of remoteOrgs) {
    const key = org.toLowerCase();
    if (!seenOrgs.has(key)) {
      seenOrgs.add(key);
      orderedOrgs.push(org);
    }
  }

  const combinedText = excluding.length > 0 ? `${excluding.join(", ")}, ${text}` : text;
  const matchedOrgs = matchSuggestions(orderedOrgs, combinedText, 12);
  const matchedRepos = matchSuggestions([...recentUniqueRepos, ...remoteRepos], combinedText, 18);
  return [...matchedOrgs, ...matchedRepos].map((value) => ({ value }));
}

/**
 * Case-insensitive map of label name -> 6-digit hex color for `listedRepos`, combining
 * cached repo label suggestions with labels seen on locally known pull requests.
 */
export function useLabelColors(listedRepos: readonly string[], enabled: boolean): Map<string, string> {
  const client = useQueryClient();
  const saved = useSavedPulls();

  const knownPulls: PullSummary[] = [];
  if (enabled) {
    knownPulls.push(...savedPullsOnly(saved.recent), ...savedPullsOnly(saved.pinned));
    for (const key of [keys.inbox, keys.triage]) {
      for (const [, data] of client.getQueriesData<InboxSection | PullSummary[]>({ queryKey: key })) {
        if (!data) continue;
        knownPulls.push(...(Array.isArray(data) ? data : data.pulls));
      }
    }
  }

  const fallbackRepos = [...new Set(knownPulls.map((p) => `${p.owner}/${p.repo}`))];
  const scope = concreteRepoScope(listedRepos, fallbackRepos);

  const labels = useQuery({
    queryKey: keys.suggestions("labels", "", scope),
    queryFn: () => api.labelSuggestions(scope),
    enabled: enabled && scope.length > 0,
    staleTime: STALE,
  });

  const colors = new Map<string, string>();
  if (!enabled) return colors;
  for (const label of labels.data ?? []) {
    if (label.color) colors.set(label.name.toLowerCase(), label.color);
  }
  for (const pull of knownPulls) {
    for (const label of pull.labels ?? []) {
      const key = label.name.toLowerCase();
      if (!colors.has(key) && label.color) colors.set(key, label.color);
    }
  }
  return colors;
}

export function useSuggestions(
  kind: SuggestionKind | undefined,
  text: string,
  listedRepos: readonly string[],
  active: boolean,
  excluding: readonly string[] = [],
): string[] {
  return useSuggestionItems(kind, text, listedRepos, active, excluding).map((item) => item.value);
}
