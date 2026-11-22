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

function remembered(id: InboxSectionId, params: string): InboxSection | undefined {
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
   * One entry per section, in display order. `data` is undefined until first loaded,
   * and High Priority `needsSetup` until it has rules.
   */
  sections: {
    id: InboxSectionId;
    title: string;
    data: InboxSection | undefined;
    error: Error | null;
    needsSetup: boolean;
  }[];
  isFetching: boolean;
  refresh: () => void;
  refreshSection: (id: InboxSectionId) => void;
}

/**
 * Shapes the section queries into one value. Defined at module level so its
 * identity is stable, which lets `useQueries` return the same object until a
 * section actually changes.
 */
function combine(results: UseQueryResult<InboxSection>[]): Omit<InboxState, "refresh" | "refreshSection"> {
  return {
    sections: INBOX_SECTIONS.map(({ id, title }, index) => ({
      id,
      title,
      data: results[index].data,
      error: results[index].error,
      needsSetup: false,
    })),
    isFetching: results.some((result) => result.isFetching),
  };
}

export function useInbox(): InboxState {
  const client = useQueryClient();
  const { priority } = usePrefs();
  const hasPriority = hasPriorityRules(priority);
  const priorityKey = priorityParams(priority).toString();
  const inbox = useQueries({
    combine,
    queries: INBOX_SECTIONS.map(({ id }) => {
      const params = id === "high-priority" ? priorityKey : "";
      return {
        queryKey: keys.inboxSection(id, params),
        queryFn: async () => {
          const section = await api.inboxSection(id, params);
          remember(section, params);
          return section;
        },
        enabled: id !== "high-priority" || hasPriority,
        staleTime: 60_000,
        refetchInterval: REFRESH_MS,
        initialData: () => remembered(id, params),
        // Remembered data is of unknown age: show it, but fetch straight away.
        initialDataUpdatedAt: 0,
      };
    }),
  });

  const refresh = useCallback(() => {
    void client.invalidateQueries({ queryKey: keys.inbox });
  }, [client]);
  const refreshSection = useCallback(
    (id: InboxSectionId) => void client.invalidateQueries({ queryKey: ["inbox", id] }),
    [client],
  );

  return useMemo(
    () => ({
      ...inbox,
      sections: inbox.sections.map((section) =>
        section.id === "high-priority" ? { ...section, needsSetup: !hasPriority } : section,
      ),
      refresh,
      refreshSection,
    }),
    [inbox, hasPriority, refresh, refreshSection],
  );
}
