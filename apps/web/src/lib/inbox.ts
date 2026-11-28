import { useQueries, useQuery, useQueryClient, type UseQueryResult } from "@tanstack/react-query";
import { useCallback, useMemo } from "react";

import { api, keys } from "@/lib/api";
import { INBOX_SECTIONS, type InboxSection, type InboxSectionId } from "@/lib/github/types";
import { usePrefs } from "@/lib/prefs";
import { hasPriorityRules, priorityParams } from "@/lib/priority";
import { forgetQueries } from "@/lib/sync";

const REFRESH_MS = 2 * 60_000;

/** Removes the kept lists of a deleted custom section. */
export function forgetSection(id: string) {
  void forgetQueries(["inbox", id]);
}

export interface InboxState {
  /**
   * One entry per section: the custom sections, then the inbox's own. `data` is undefined
   * until first loaded, and a custom section `needsSetup` until it has rules.
   */
  sections: {
    id: string;
    title: string;
    custom: boolean;
    data: InboxSection | undefined;
    error: Error | null;
    needsSetup: boolean;
  }[];
  isFetching: boolean;
  refresh: () => void;
  refreshSection: (id: string) => void;
}

interface Definition {
  id: string;
  title: string;
  search: InboxSectionId | "custom";
  params: string;
  ready: boolean;
  hidden: boolean;
}

export function useInbox(): InboxState {
  const client = useQueryClient();
  const { customSections, hiddenSections } = usePrefs();
  const definitions = useMemo<Definition[]>(
    () => [
      ...customSections.map((section) => ({
        id: section.id,
        title: section.name,
        search: "custom" as const,
        params: priorityParams(section.rules).toString(),
        ready: hasPriorityRules(section.rules),
        hidden: hiddenSections.includes(section.id),
      })),
      ...INBOX_SECTIONS.map(({ id, title }) => ({
        id,
        title,
        search: id,
        params: "",
        ready: true,
        hidden: hiddenSections.includes(id),
      })),
    ],
    [customSections, hiddenSections],
  );
  // A stable identity lets `useQueries` return the same object until a section actually changes.
  const combine = useCallback(
    (results: UseQueryResult<InboxSection>[]) => ({
      sections: definitions.map((definition, index) => ({
        id: definition.id,
        title: definition.title,
        custom: definition.search === "custom",
        data: results[index].data,
        error: results[index].error,
        needsSetup: !definition.ready,
      })),
      isFetching: results.some((result) => result.isFetching),
    }),
    [definitions],
  );
  const inbox = useQueries({
    combine,
    queries: definitions.map(({ id, search, params, ready, hidden }) => ({
      queryKey: keys.inboxSection(id, params),
      queryFn: async () => ({ ...(await api.inboxSection(search, params)), id }),
      enabled: ready && !hidden,
      staleTime: 60_000,
      refetchInterval: REFRESH_MS,
    })),
  });

  useWatchNotifications();

  const refresh = useCallback(() => {
    void client.invalidateQueries({ queryKey: keys.inbox });
  }, [client]);
  const refreshSection = useCallback(
    (id: string) => void client.invalidateQueries({ queryKey: ["inbox", id] }),
    [client],
  );

  return useMemo(() => ({ ...inbox, refresh, refreshSection }), [inbox, refresh, refreshSection]);
}

/** GitHub asks for its notifications no more often than this, or than its answers say. */
const NOTIFICATIONS_MS = 60_000;

/**
 * Refreshes every section as soon as the viewer has a new notification, which GitHub sends for review requests,
 * comments, reviews and pushes on what they follow. Stops asking if the token may not read notifications.
 */
function useWatchNotifications() {
  const client = useQueryClient();
  useQuery({
    queryKey: keys.notifications,
    queryFn: async () => {
      const previous = client.getQueryData<{ etag: string | null }>(keys.notifications);
      const next = await api.notificationsTag(previous?.etag ?? null);
      if (previous && next.etag !== previous.etag) void client.invalidateQueries({ queryKey: keys.inbox });
      return next;
    },
    staleTime: NOTIFICATIONS_MS,
    refetchInterval: (query) =>
      query.state.error ? false : Math.max(NOTIFICATIONS_MS, (query.state.data?.pollInterval ?? 0) * 1000),
    retry: false,
    meta: { persist: false },
  });
}
