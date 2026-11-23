import { useQueries, useQueryClient, type UseQueryResult } from "@tanstack/react-query";
import { useCallback, useMemo } from "react";

import { api, keys } from "@/lib/api";
import { INBOX_SECTIONS, type InboxSection, type InboxSectionId } from "@/lib/github/types";
import { usePrefs } from "@/lib/prefs";
import { hasPriorityRules, priorityParams } from "@/lib/priority";

const REFRESH_MS = 2 * 60_000;
const STORAGE_PREFIX = "review-ninja:inbox:";

/**
 * The last inbox seen is kept in local storage so the list appears at once on
 * the next visit, then updates when GitHub answers.
 */
/** The last list of a section, kept only while its rules are the same. */
interface Remembered {
  params: string;
  section: InboxSection;
}

function remembered(id: string, params: string): InboxSection | undefined {
  try {
    const stored = localStorage.getItem(STORAGE_PREFIX + id);
    const parsed = stored ? (JSON.parse(stored) as Partial<Remembered>) : undefined;
    return parsed?.params === params ? parsed.section : undefined;
  } catch {
    return undefined;
  }
}

function remember(section: InboxSection, params: string) {
  try {
    localStorage.setItem(STORAGE_PREFIX + section.id, JSON.stringify({ params, section } satisfies Remembered));
  } catch {
    // Storage full or disabled: the list simply loads fresh next time.
  }
}

/** Removes a deleted custom section's remembered list. */
export function forgetSection(id: string) {
  try {
    localStorage.removeItem(STORAGE_PREFIX + id);
  } catch {
    // Nothing to clean up if storage is unavailable.
  }
}

/** Removes remembered pull request titles, for when the user signs out. */
export function forgetInbox() {
  try {
    for (const key of Object.keys(localStorage)) {
      if (key.startsWith(STORAGE_PREFIX)) localStorage.removeItem(key);
    }
  } catch {
    // Nothing to clean up if storage is unavailable.
  }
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
      queryFn: async () => {
        const section = { ...(await api.inboxSection(search, params)), id };
        remember(section, params);
        return section;
      },
      enabled: ready && !hidden,
      staleTime: 60_000,
      refetchInterval: REFRESH_MS,
      initialData: () => remembered(id, params),
      // Remembered data is of unknown age: show it, but fetch straight away.
      initialDataUpdatedAt: 0,
    })),
  });

  const refresh = useCallback(() => {
    void client.invalidateQueries({ queryKey: keys.inbox });
  }, [client]);
  const refreshSection = useCallback(
    (id: string) => void client.invalidateQueries({ queryKey: ["inbox", id] }),
    [client],
  );

  return useMemo(() => ({ ...inbox, refresh, refreshSection }), [inbox, refresh, refreshSection]);
}
