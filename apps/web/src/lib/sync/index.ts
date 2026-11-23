import type { QueryClient, QueryKey, QueryPersister } from "@tanstack/react-query";

import { clear, read, removeMatching, write } from "./store";

declare module "@tanstack/react-query" {
  interface Register {
    queryMeta: {
      /** Set to false for queries whose results are not worth keeping between visits. */
      persist?: boolean;
      /** Set for data that never changes, like a file at a commit, so a kept copy is used without asking GitHub. */
      immutable?: boolean;
    };
  }
}

/**
 * Keeps a local copy of every query's last result. The first fetch of a query in
 * a visit shows that copy at once, with its real age, and then asks GitHub.
 */
export const syncPersister: QueryPersister = async (queryFn, context, query) => {
  if (query.meta?.persist === false) return queryFn(context);
  if (query.state.data === undefined) {
    const stored = await read(query.queryHash);
    if (stored && query.state.data === undefined) {
      if (query.meta?.immutable) return stored.data;
      query.setState({ data: stored.data, dataUpdatedAt: stored.updatedAt, status: "success", error: null });
    }
  }
  const data = await queryFn(context);
  void write(query.queryHash, data);
  return data;
};

/** Forgets the local copies of every query whose key starts with `prefix`. */
export function forgetQueries(prefix: QueryKey) {
  return removeMatching(JSON.stringify(prefix).slice(0, -1));
}

/** Forgets everything kept locally, for when the user signs out. */
export function forgetEverything() {
  for (const key of Object.keys(localStorage)) {
    if (key === ACCOUNT_KEY || key.startsWith(LEGACY_INBOX_PREFIX)) localStorage.removeItem(key);
  }
  return clear();
}

/** Where inbox lists were kept before this store existed. */
const LEGACY_INBOX_PREFIX = "review-ninja:inbox:";

const ACCOUNT_KEY = "review-ninja:account";

/**
 * Records who the local copy belongs to. When a different account signs in, what
 * was kept for the previous one is dropped, along with anything already shown.
 */
export async function claimAccount(client: QueryClient, login: string, sessionKey: QueryKey) {
  const previous = localStorage.getItem(ACCOUNT_KEY);
  if (previous === login) return;
  localStorage.setItem(ACCOUNT_KEY, login);
  if (previous === null) return;
  await clear();
  const session = JSON.stringify(sessionKey);
  client.removeQueries({ predicate: (query) => query.queryHash !== session });
}
