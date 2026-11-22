import { useQueries, useQueryClient, type UseQueryResult } from "@tanstack/react-query";
import { useCallback, useMemo } from "react";

import { api, keys } from "@/lib/api";
import { INBOX_SECTIONS, type InboxSection, type InboxSectionId } from "@/lib/github/types";

const REFRESH_MS = 2 * 60_000;
const STORAGE_PREFIX = "review-ninja:inbox:";

/**
 * The last inbox seen is kept in local storage so the list appears at once on
 * the next visit, then updates when GitHub answers.
 */
function remembered(id: InboxSectionId): InboxSection | undefined {
  try {
    const stored = localStorage.getItem(STORAGE_PREFIX + id);
    return stored ? (JSON.parse(stored) as InboxSection) : undefined;
  } catch {
    return undefined;
  }
}

function remember(section: InboxSection) {
  try {
    localStorage.setItem(STORAGE_PREFIX + section.id, JSON.stringify(section));
  } catch {
    // Storage full or disabled: the list simply loads fresh next time.
  }
}

/** Removes remembered pull request titles, for when the user signs out. */
export function forgetInbox() {
  for (const { id } of INBOX_SECTIONS) {
    try {
      localStorage.removeItem(STORAGE_PREFIX + id);
    } catch {
      // Nothing to clean up if storage is unavailable.
    }
  }
}

export interface InboxState {
  /** One entry per section, in display order. `data` is undefined until first loaded. */
  sections: { id: InboxSectionId; title: string; data: InboxSection | undefined; error: Error | null }[];
  isFetching: boolean;
  refresh: () => void;
}

/**
 * Shapes the section queries into one value. Defined at module level so its
 * identity is stable, which lets `useQueries` return the same object until a
 * section actually changes.
 */
function combine(results: UseQueryResult<InboxSection>[]): Omit<InboxState, "refresh"> {
  return {
    sections: INBOX_SECTIONS.map(({ id, title }, index) => ({
      id,
      title,
      data: results[index].data,
      error: results[index].error,
    })),
    isFetching: results.some((result) => result.isFetching),
  };
}

export function useInbox(): InboxState {
  const client = useQueryClient();
  const inbox = useQueries({
    combine,
    queries: INBOX_SECTIONS.map(({ id }) => ({
      queryKey: keys.inboxSection(id),
      queryFn: async () => {
        const section = await api.inboxSection(id);
        remember(section);
        return section;
      },
      staleTime: 60_000,
      refetchInterval: REFRESH_MS,
      initialData: () => remembered(id),
      // Remembered data is of unknown age: show it, but fetch straight away.
      initialDataUpdatedAt: 0,
    })),
  });

  const refresh = useCallback(() => {
    void client.invalidateQueries({ queryKey: keys.inbox });
  }, [client]);

  return useMemo(() => ({ ...inbox, refresh }), [inbox, refresh]);
}
