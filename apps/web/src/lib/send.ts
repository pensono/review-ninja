import type { QueryClient, QueryKey } from "@tanstack/react-query";
import { useCallback, useSyncExternalStore } from "react";

/**
 * Sends what `wanted` says until what was sent last matches it, one request at a time, so that only the latest of
 * quick changes goes out after the first. Stops at the first failure; `confirmed` is then what was sent last.
 */
export async function sendLatest(
  confirmed: boolean,
  wanted: () => boolean,
  send: (on: boolean) => Promise<unknown>,
): Promise<{ confirmed: boolean; error?: unknown; failed: boolean }> {
  while (wanted() !== confirmed) {
    const next = !confirmed;
    try {
      await send(next);
    } catch (error) {
      return { confirmed, error, failed: true };
    }
    confirmed = next;
  }
  return { confirmed, failed: false };
}

interface Unsent {
  on: boolean;
  show: (data: never, on: boolean) => unknown;
}

/** On/off changes on their way, by the query key they show in, then by their own key. */
const unsent = new Map<string, Map<string, Unsent>>();

/** One-off optimistic overlays still in flight, by the query key they show in, then by overlay id. */
const overlays = new Map<string, Map<string, (data: never) => unknown>>();

/** `data` as just loaded for `queryKey`, with the changes still on their way on top, which are newer. */
export function withUnsent<T>(queryKey: QueryKey, data: T): T {
  const scope = JSON.stringify(queryKey);
  let result = data;
  for (const change of unsent.get(scope)?.values() ?? []) result = change.show(result as never, change.on) as T;
  for (const apply of overlays.get(scope)?.values() ?? []) result = apply(result as never) as T;
  return result;
}

export interface Toggle<T> {
  /** Every query starting with this key shows the change, and must load through `withUnsent` with it. */
  queryKey: QueryKey;
  key: string;
  on: boolean;
  /** Whether it is on before the change. */
  current: boolean;
  show: (data: T, on: boolean) => T;
  send: (on: boolean) => Promise<unknown>;
}

/**
 * Shows an on/off change at once, then sends it, one request at a time per key. Changes made while one is out go in
 * the next, as the latest only, so quick toggles end where the last one left them. Resolves to whether this call
 * sent anything that stuck; changes made while another call was sending resolve at once, to false. If a request
 * fails, what it changed goes back to what was sent last, and the call rejects.
 */
export async function toggle<T>(client: QueryClient, change: Toggle<T>): Promise<boolean> {
  const { queryKey, key, current } = change;
  const scope = JSON.stringify(queryKey);
  const changes = unsent.get(scope) ?? new Map<string, Unsent>();
  unsent.set(scope, changes);
  const sending = changes.has(key);
  changes.set(key, { on: change.on, show: change.show });
  const wanted = () => changes.get(key)?.on ?? current;
  const show = (on: boolean) =>
    client.setQueriesData<T>({ queryKey }, (data) => (data === undefined ? data : change.show(data, on)));
  // A load on its way would put back what it found before the change.
  await client.cancelQueries({ queryKey });
  show(wanted());
  if (sending) return false;
  const id = slowID(scope, key);
  const slowly = setTimeout(() => setSlow(id, true), SLOW_MS);
  const result = await sendLatest(current, wanted, change.send);
  clearTimeout(slowly);
  setSlow(id, false);
  changes.delete(key);
  if (changes.size === 0) unsent.delete(scope);
  if (result.failed) {
    show(result.confirmed);
    throw result.error;
  }
  return result.confirmed !== current;
}

/** How long an on/off change is out before it shows as slow, which a quick one never does. */
const SLOW_MS = 2000;

/** On/off changes that have been on their way long enough to show it. Replaced, never changed, for React. */
let slow: ReadonlySet<string> = new Set();
const slowListeners = new Set<() => void>();

function slowID(scope: string, key: string) {
  return `${scope} ${key}`;
}

function setSlow(id: string, on: boolean) {
  if (slow.has(id) === on) return;
  const next = new Set(slow);
  if (on) next.add(id);
  else next.delete(id);
  slow = next;
  for (const listener of slowListeners) listener();
}

function subscribeSlow(listener: () => void) {
  slowListeners.add(listener);
  return () => void slowListeners.delete(listener);
}

/** Whether the on/off change with a key, shown in `queryKey`, is slow to arrive. */
export function useSlow(queryKey: QueryKey): (key: string) => boolean {
  const scope = JSON.stringify(queryKey);
  const now = useSyncExternalStore(subscribeSlow, () => slow, () => slow);
  return useCallback((key) => now.has(slowID(scope, key)), [now, scope]);
}

const queues = new Map<string, Promise<unknown>>();

/** Runs `send` once everything run before it in `queue` is done, so that changes arrive in the order made. */
export function inOrder<T>(queue: string, send: () => Promise<T>): Promise<T> {
  const result = (queues.get(queue) ?? Promise.resolve()).then(send);
  const tail = result.catch(() => {});
  queues.set(queue, tail);
  void tail.then(() => {
    if (queues.get(queue) === tail) queues.delete(queue);
  });
  return result;
}

export interface OptimisticSend<T> {
  /** Every query starting with this key shows the overlay, and must load through `withUnsent` with it. */
  queryKey: QueryKey;
  /** Queue key passed to `inOrder` so requests arrive in the order made. */
  queue: string;
  /** Unique id for this in-flight overlay. */
  id: string;
  /** Applies the optimistic item (must be idempotent when re-applied over refetches). */
  apply: (data: T) => T;
  /** Removes the optimistic item if the request fails. */
  remove: (data: T) => T;
  send: () => Promise<unknown>;
  /** Invalidates/refetches after `send` succeeds so confirmed data swaps in without flickering. */
  refresh: () => Promise<unknown>;
}

/**
 * Shows a new item in `queryKey` synchronously, sends it in order on `queue`, and keeps it overlaid on any
 * intermediate refetches. On success, drops the overlay right before `refresh` so the optimistic item stays
 * visible until the confirmed data replaces it in one render; on failure, removes it immediately and rethrows.
 */
export async function sendOptimistic<T>(client: QueryClient, options: OptimisticSend<T>): Promise<void> {
  const { queryKey, queue, id, apply, remove, send, refresh } = options;
  const scope = JSON.stringify(queryKey);
  const scoped = overlays.get(scope) ?? new Map<string, (data: never) => unknown>();
  overlays.set(scope, scoped);
  scoped.set(id, apply as (data: never) => unknown);

  void client.cancelQueries({ queryKey });
  client.setQueriesData<T>({ queryKey }, (data) => (data === undefined ? data : apply(data)));

  const dropOverlay = () => {
    scoped.delete(id);
    if (scoped.size === 0) overlays.delete(scope);
  };

  try {
    await inOrder(queue, send);
  } catch (error) {
    dropOverlay();
    client.setQueriesData<T>({ queryKey }, (data) => (data === undefined ? data : remove(data)));
    throw error;
  }

  dropOverlay();
  await refresh();
}
