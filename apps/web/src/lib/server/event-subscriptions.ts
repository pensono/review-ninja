import "server-only";

import { createHash, randomUUID } from "node:crypto";

import { GitHubError, supportsEventStreams } from "@/lib/github/client";
import {
  PULL_EVENT_TYPES,
  createEventSubscription,
  deleteEventSubscription,
  streamGitHubEvents,
  type EventSubscription,
  type GitHubStreamEvent,
  type PullEventType,
  type PullStreamEvent,
} from "@/lib/github/event-stream";
import type { PullRef } from "@/lib/github/types";

export interface EventSubscriptionPolicy {
  /** Maximum pull request subscriptions kept alive at once (active + warm idle). */
  maxRetained: number;
  /** How long an unleased (idle) owned subscription stays warm before deletion (ms). */
  idleTtlMs: number;
  /** Recreate rather than reuse a subscription within this window of its 24 h expiry (ms). */
  refreshMarginMs: number;
  /** How long to fall back to ETag polling after an unrecoverable `422` quota error (ms). */
  quotaBackoffMs: number;
  /** Base reconnect backoff delay (ms). */
  reconnectBaseMs: number;
  /** Maximum reconnect backoff delay (ms). */
  reconnectMaxMs: number;
  /** Pull request event types subscribed to on each pull request. */
  eventTypes: readonly PullEventType[];
}

export const DEFAULT_EVENT_SUBSCRIPTION_POLICY: EventSubscriptionPolicy = {
  maxRetained: 4,
  idleTtlMs: 5 * 60_000,
  refreshMarginMs: 5 * 60_000,
  quotaBackoffMs: 5 * 60_000,
  reconnectBaseMs: 1_000,
  reconnectMaxMs: 30_000,
  eventTypes: PULL_EVENT_TYPES,
};

export interface EventSubscriptionTransport {
  supportsEventStreams: boolean;
  createEventSubscription(ref: PullRef, eventTypes: readonly PullEventType[]): Promise<EventSubscription>;
  deleteEventSubscription(id: string): Promise<void>;
  streamEvents(eventsUrl: string, signal: AbortSignal): AsyncIterable<GitHubStreamEvent>;
}

export interface EventSubscriptionLedger {
  loadOwned(): Record<string, number>;
  saveOwned(owned: Record<string, number>): void;
}

export class InMemoryEventSubscriptionLedger implements EventSubscriptionLedger {
  private owned: Record<string, number>;

  constructor(initial: Record<string, number> = {}) {
    this.owned = { ...initial };
  }

  loadOwned(): Record<string, number> {
    return { ...this.owned };
  }

  saveOwned(owned: Record<string, number>): void {
    this.owned = { ...owned };
  }
}

export interface EventSubscriptionLease {
  readonly id: string;
  readonly key: string;
  readonly ref: PullRef;
  readonly subscription: EventSubscription;
  /** True iff Review Ninja owns this subscription (`HTTP 201` or present in our ownership ledger). */
  readonly owned: boolean;
}

export type PullStreamUpdate =
  | { kind: "connected" }
  | { kind: "event"; event: PullStreamEvent }
  | { kind: "disconnected" }
  | { kind: "unavailable" }
  | { kind: "authFailed"; error: GitHubError };

export type EventStreamAvailability =
  | { state: "unknown" }
  | { state: "available" }
  | { state: "unavailable" }
  | { state: "quota_exhausted"; until: number };

export interface EventSubscriptionPoolSnapshot {
  availability: EventStreamAvailability;
  activeLeaseCount: number;
  retainedKeys: string[];
  ownedSubscriptionIds: string[];
  isShutDown: boolean;
}

interface Entry {
  ref: PullRef;
  subscription: EventSubscription;
  owned: boolean;
  activeLeases: Set<string>;
  lastUsedAt: number;
}

interface ActiveWatcher {
  abort: () => void;
  done: Promise<void>;
}

function pullKey(ref: PullRef): string {
  return `${ref.owner}/${ref.repo}#${ref.number}`;
}

function defaultSleep(ms: number, signal?: AbortSignal): Promise<void> {
  if (signal?.aborted) return Promise.resolve();
  return new Promise((resolve) => {
    const timer = setTimeout(() => {
      signal?.removeEventListener("abort", onAbort);
      resolve();
    }, ms);
    timer.unref?.();
    const onAbort = () => {
      clearTimeout(timer);
      resolve();
    };
    signal?.addEventListener("abort", onAbort, { once: true });
  });
}

function defaultJitter(baseMs: number): number {
  return Math.max(50, Math.round(baseMs * (0.75 + Math.random() * 0.5)));
}

/**
 * Manages the lifecycle and hygiene of GitHub Event Streams subscriptions for one authenticated token.
 *
 * Enforces five hygiene invariants by construction:
 * 1. **Strict ownership**: only subscriptions created by Review Ninja (`HTTP 201`) or present in its ledger are
 *    marked owned and ever deleted; `HTTP 200` reused subscriptions from other tools are never deleted.
 * 2. **Close-stream-before-delete**: every active SSE stream is aborted and awaited before its subscription can be
 *    deleted, including on disconnect, eviction, and `shutdown()`.
 * 3. **Bounded pool + LRU + idle TTL**: at most `policy.maxRetained` subscriptions are retained, excess idle owned
 *    subscriptions are evicted LRU, and idle owned subscriptions expire after `policy.idleTtlMs`.
 * 4. **Orphan reaping**: leftover owned IDs from a ledger are reaped on startup (pruning expired IDs locally).
 * 5. **Graceful degradation**: non-`github.com` hosts and `403` disable Event Streams cleanly; `422` quota errors
 *    evict idle owned subscriptions and retry once before falling back to ETag polling.
 */
export class EventSubscriptionPool {
  readonly policy: EventSubscriptionPolicy;
  private readonly transport: EventSubscriptionTransport;
  private readonly ledger: EventSubscriptionLedger;
  private readonly now: () => number;
  private readonly sleep: (ms: number, signal?: AbortSignal) => Promise<void>;
  private readonly jitter: (baseMs: number) => number;

  private readonly entries = new Map<string, Entry>();
  private readonly ownedLedger: Record<string, number>;
  private readonly activeWatchers = new Map<string, ActiveWatcher>();
  private availability: EventStreamAvailability;
  private reapedOrphans = false;
  private isShutDown = false;
  private sweepTimer: ReturnType<typeof setTimeout> | null = null;

  constructor(options: {
    transport: EventSubscriptionTransport;
    ledger?: EventSubscriptionLedger;
    policy?: Partial<EventSubscriptionPolicy>;
    now?: () => number;
    sleep?: (ms: number, signal?: AbortSignal) => Promise<void>;
    jitter?: (baseMs: number) => number;
  }) {
    this.transport = options.transport;
    this.ledger = options.ledger ?? new InMemoryEventSubscriptionLedger();
    this.policy = { ...DEFAULT_EVENT_SUBSCRIPTION_POLICY, ...options.policy };
    this.policy.maxRetained = Math.max(1, this.policy.maxRetained);
    this.now = options.now ?? Date.now;
    this.sleep = options.sleep ?? defaultSleep;
    this.jitter = options.jitter ?? defaultJitter;
    this.ownedLedger = this.ledger.loadOwned();
    this.availability = this.transport.supportsEventStreams
      ? { state: "unknown" }
      : { state: "unavailable" };
  }

  snapshot(): EventSubscriptionPoolSnapshot {
    let activeLeaseCount = 0;
    for (const entry of this.entries.values()) {
      activeLeaseCount += entry.activeLeases.size;
    }
    return {
      availability: this.availability,
      activeLeaseCount,
      retainedKeys: [...this.entries.keys()],
      ownedSubscriptionIds: Object.keys(this.ownedLedger),
      isShutDown: this.isShutDown,
    };
  }

  async reapOrphansIfNeeded(): Promise<void> {
    if (this.reapedOrphans || this.isShutDown || !this.transport.supportsEventStreams) return;
    this.reapedOrphans = true;

    const trackedIds = new Set([...this.entries.values()].map((e) => e.subscription.id));
    const current = this.now();
    let changed = false;

    for (const [id, expiresAt] of Object.entries(this.ownedLedger)) {
      if (trackedIds.has(id)) continue;
      if (expiresAt <= current) {
        delete this.ownedLedger[id];
        changed = true;
        continue;
      }
      if (this.availability.state === "unavailable" || this.isShutDown) break;
      try {
        await this.transport.deleteEventSubscription(id);
        delete this.ownedLedger[id];
        changed = true;
      } catch (error) {
        if (error instanceof GitHubError && error.status === 403) {
          this.availability = { state: "unavailable" };
          break;
        }
        if (error instanceof GitHubError && error.status === 401) {
          break;
        }
      }
    }

    if (changed) {
      this.ledger.saveOwned(this.ownedLedger);
    }
  }

  async acquire(ref: PullRef): Promise<EventSubscriptionLease | null> {
    if (this.isShutDown || !this.canAttemptCreate()) return null;

    await this.reapOrphansIfNeeded();
    if (this.isShutDown || !this.canAttemptCreate()) return null;

    const key = pullKey(ref);
    const current = this.now();
    const existing = this.entries.get(key);

    if (existing) {
      if (existing.subscription.expiresAt > current + this.policy.refreshMarginMs) {
        const leaseId = randomUUID();
        existing.activeLeases.add(leaseId);
        existing.lastUsedAt = current;
        return {
          id: leaseId,
          key,
          ref,
          subscription: existing.subscription,
          owned: existing.owned,
        };
      }
      if (existing.activeLeases.size === 0) {
        this.entries.delete(key);
        await this.deleteIfOwned(existing.subscription.id, existing.owned);
      }
    }

    await this.evictIdleEntries(Math.max(0, this.policy.maxRetained - 1));

    let subscription: EventSubscription;
    try {
      subscription = await this.createWithQuotaRecovery(ref);
    } catch (error) {
      if (error instanceof GitHubError && error.status === 403) {
        this.availability = { state: "unavailable" };
        return null;
      }
      if (error instanceof GitHubError && error.status === 422) {
        this.availability = { state: "quota_exhausted", until: this.now() + this.policy.quotaBackoffMs };
        return null;
      }
      throw error;
    }

    if (this.isShutDown) {
      if (subscription.createdByClient) {
        await this.transport.deleteEventSubscription(subscription.id).catch(() => {});
      }
      return null;
    }

    this.availability = { state: "available" };
    const owned = subscription.createdByClient || Object.hasOwn(this.ownedLedger, subscription.id);
    if (owned) {
      this.ownedLedger[subscription.id] = subscription.expiresAt;
      this.ledger.saveOwned(this.ownedLedger);
    }

    const leaseId = randomUUID();
    const concurrent = this.entries.get(key);
    if (concurrent && concurrent.subscription.id === subscription.id) {
      concurrent.activeLeases.add(leaseId);
      concurrent.owned = concurrent.owned || owned;
      concurrent.lastUsedAt = this.now();
      return { id: leaseId, key, ref, subscription: concurrent.subscription, owned: concurrent.owned };
    }

    this.entries.set(key, {
      ref,
      subscription,
      owned,
      activeLeases: new Set([leaseId]),
      lastUsedAt: this.now(),
    });
    return { id: leaseId, key, ref, subscription, owned };
  }

  /**
   * Releases a previously acquired lease. Callers MUST close their SSE stream before calling `release`.
   */
  async release(lease: EventSubscriptionLease, options: { invalidated?: boolean } = {}): Promise<void> {
    const entry = this.entries.get(lease.key);
    if (!entry || entry.subscription.id !== lease.subscription.id) return;

    entry.activeLeases.delete(lease.id);
    entry.lastUsedAt = this.now();

    if (options.invalidated) {
      if (entry.activeLeases.size === 0) {
        this.entries.delete(lease.key);
        if (entry.owned) {
          delete this.ownedLedger[entry.subscription.id];
          this.ledger.saveOwned(this.ownedLedger);
        }
      }
      return;
    }

    if (this.isShutDown) {
      if (entry.activeLeases.size === 0) {
        this.entries.delete(lease.key);
        await this.deleteIfOwned(entry.subscription.id, entry.owned);
      }
      return;
    }

    await this.evictIdleEntries(this.policy.maxRetained);
    this.scheduleSweeperIfNeeded();
  }

  async sweepIdle(): Promise<void> {
    const current = this.now();
    const candidates: [string, Entry][] = [];
    for (const [key, entry] of this.entries.entries()) {
      if (entry.activeLeases.size > 0) continue;
      const idleTooLong = current - entry.lastUsedAt >= this.policy.idleTtlMs;
      const nearExpiry = entry.subscription.expiresAt <= current + this.policy.refreshMarginMs;
      if (idleTooLong || nearExpiry) {
        candidates.push([key, entry]);
      }
    }

    for (const [key, entry] of candidates) {
      const live = this.entries.get(key);
      if (!live || live.subscription.id !== entry.subscription.id || live.activeLeases.size > 0) continue;
      this.entries.delete(key);
      await this.deleteIfOwned(live.subscription.id, live.owned);
    }
  }

  /**
   * Aborts and awaits every active SSE stream FIRST, then deletes every Review Ninja-owned subscription.
   */
  async shutdown(): Promise<void> {
    this.isShutDown = true;
    if (this.sweepTimer) {
      clearTimeout(this.sweepTimer);
      this.sweepTimer = null;
    }

    // 1. Close every active SSE stream BEFORE issuing any DELETE (per GitHub Event Streams contract).
    const watchers = [...this.activeWatchers.values()];
    this.activeWatchers.clear();
    for (const watcher of watchers) watcher.abort();
    await Promise.allSettled(watchers.map((w) => w.done));

    // 2. Delete every tracked owned subscription.
    const tracked = [...this.entries.values()];
    this.entries.clear();
    const deletedIds = new Set<string>();
    for (const entry of tracked) {
      if (!entry.owned) continue;
      deletedIds.add(entry.subscription.id);
      await this.deleteIfOwned(entry.subscription.id, true);
    }

    // 3. Delete any remaining live IDs recorded in our ownership ledger.
    const current = this.now();
    let ledgerChanged = false;
    for (const [id, expiresAt] of Object.entries(this.ownedLedger)) {
      if (deletedIds.has(id)) continue;
      if (expiresAt <= current) {
        delete this.ownedLedger[id];
        ledgerChanged = true;
        continue;
      }
      if (this.transport.supportsEventStreams && this.availability.state !== "unavailable") {
        try {
          await this.transport.deleteEventSubscription(id);
          delete this.ownedLedger[id];
          ledgerChanged = true;
        } catch {
          // Keep in ledger on transient failure.
        }
      }
    }
    if (ledgerChanged) {
      this.ledger.saveOwned(this.ownedLedger);
    }
  }

  /**
   * Watches a pull request via GitHub Event Streams with guaranteed close-before-release cleanup,
   * jittered exponential backoff, and `github.stream.end` handling.
   */
  watch(
    ref: PullRef,
    signal: AbortSignal,
    onUpdate: (update: PullStreamUpdate) => void,
  ): Promise<void> {
    const watcherId = randomUUID();
    const controller = new AbortController();
    const onExternalAbort = () => controller.abort();
    if (signal.aborted || this.isShutDown) {
      controller.abort();
    } else {
      signal.addEventListener("abort", onExternalAbort, { once: true });
    }

    const done = (async () => {
      let attempt = 0;
      let activeLease: EventSubscriptionLease | null = null;

      try {
        while (!controller.signal.aborted && !this.isShutDown) {
          if (activeLease && activeLease.subscription.expiresAt <= this.now() + this.policy.refreshMarginMs) {
            const expiring = activeLease;
            activeLease = null;
            await this.release(expiring);
          }

          if (!activeLease) {
            try {
              const lease = await this.acquire(ref);
              if (!lease) {
                onUpdate({ kind: "unavailable" });
                return;
              }
              activeLease = lease;
            } catch (error) {
              if (controller.signal.aborted || this.isShutDown) break;
              if (error instanceof GitHubError && error.status === 401) {
                onUpdate({ kind: "authFailed", error });
                return;
              }
              onUpdate({ kind: "disconnected" });
              const delay = this.reconnectDelay(attempt++, error instanceof GitHubError ? error.retryAfter : null);
              await this.sleep(delay, controller.signal);
              continue;
            }
          }

          const streamController = new AbortController();
          const abortStream = () => streamController.abort();
          controller.signal.addEventListener("abort", abortStream, { once: true });

          let wasConnected = false;
          let endOutcome: string | null = null;
          let streamError: unknown = null;

          try {
            for await (const item of this.transport.streamEvents(
              activeLease.subscription.eventsUrl,
              streamController.signal,
            )) {
              if (controller.signal.aborted || this.isShutDown) break;
              if (item.kind === "opened") {
                wasConnected = true;
                attempt = 0;
                onUpdate({ kind: "connected" });
              } else if (item.kind === "change") {
                onUpdate({ kind: "event", event: item.event });
              } else if (item.kind === "ended") {
                endOutcome = item.outcome;
                break;
              }
            }
          } catch (error) {
            if (!streamController.signal.aborted && !controller.signal.aborted) {
              streamError = error;
            }
          } finally {
            streamController.abort();
            controller.signal.removeEventListener("abort", abortStream);
          }

          if (controller.signal.aborted || this.isShutDown) break;

          if (endOutcome === "subscription_ended") {
            const ended = activeLease;
            activeLease = null;
            await this.release(ended, { invalidated: true });
          } else if (streamError instanceof GitHubError) {
            if (streamError.status === 401) {
              const failed = activeLease;
              activeLease = null;
              await this.release(failed);
              onUpdate({ kind: "authFailed", error: streamError });
              return;
            }
            if (streamError.status === 403) {
              this.availability = { state: "unavailable" };
              const disabled = activeLease;
              activeLease = null;
              await this.release(disabled);
              onUpdate({ kind: "unavailable" });
              return;
            }
            if (streamError.status === 404) {
              const missing = activeLease;
              activeLease = null;
              await this.release(missing, { invalidated: true });
            }
          }

          if (wasConnected) {
            onUpdate({ kind: "disconnected" });
          }

          const delay = this.reconnectDelay(
            attempt++,
            streamError instanceof GitHubError ? streamError.retryAfter : null,
          );
          await this.sleep(delay, controller.signal);
        }
      } finally {
        signal.removeEventListener("abort", onExternalAbort);
        if (activeLease) {
          const remaining = activeLease;
          activeLease = null;
          await this.release(remaining);
        }
        this.activeWatchers.delete(watcherId);
      }
    })();

    if (!this.isShutDown) {
      this.activeWatchers.set(watcherId, { abort: () => controller.abort(), done });
    }
    return done;
  }

  private canAttemptCreate(): boolean {
    if (this.availability.state === "unknown" || this.availability.state === "available") return true;
    if (this.availability.state === "unavailable") return false;
    if (this.now() >= this.availability.until) {
      this.availability = { state: "unknown" };
      return true;
    }
    return false;
  }

  private async createWithQuotaRecovery(ref: PullRef): Promise<EventSubscription> {
    try {
      return await this.transport.createEventSubscription(ref, this.policy.eventTypes);
    } catch (error) {
      if (!(error instanceof GitHubError) || error.status !== 422) throw error;
      const reclaimed = await this.evictAllIdleOwnedEntries();
      if (reclaimed === 0 || this.isShutDown) throw error;
      return await this.transport.createEventSubscription(ref, this.policy.eventTypes);
    }
  }

  private async evictIdleEntries(limit: number): Promise<void> {
    while (this.entries.size > limit) {
      let oldestKey: string | null = null;
      let oldestEntry: Entry | null = null;
      for (const [key, entry] of this.entries.entries()) {
        if (entry.activeLeases.size > 0) continue;
        if (!oldestEntry || entry.lastUsedAt < oldestEntry.lastUsedAt) {
          oldestKey = key;
          oldestEntry = entry;
        }
      }
      if (!oldestKey || !oldestEntry) break;
      this.entries.delete(oldestKey);
      await this.deleteIfOwned(oldestEntry.subscription.id, oldestEntry.owned);
    }
  }

  private async evictAllIdleOwnedEntries(): Promise<number> {
    const candidates = [...this.entries.entries()]
      .filter(([, entry]) => entry.activeLeases.size === 0 && entry.owned)
      .sort((a, b) => a[1].lastUsedAt - b[1].lastUsedAt);
    let deleted = 0;
    for (const [key, entry] of candidates) {
      const live = this.entries.get(key);
      if (!live || live.subscription.id !== entry.subscription.id || live.activeLeases.size > 0 || !live.owned) {
        continue;
      }
      this.entries.delete(key);
      await this.deleteIfOwned(live.subscription.id, true);
      deleted += 1;
    }
    return deleted;
  }

  private async deleteIfOwned(id: string, owned: boolean): Promise<void> {
    if (!owned) return;
    try {
      await this.transport.deleteEventSubscription(id);
      delete this.ownedLedger[id];
      this.ledger.saveOwned(this.ownedLedger);
    } catch {
      // Leave in ledger on transient failure so later cleanup can retry.
    }
  }

  private scheduleSweeperIfNeeded(): void {
    if (this.isShutDown || this.policy.idleTtlMs <= 0 || this.sweepTimer) return;
    let hasIdle = false;
    for (const entry of this.entries.values()) {
      if (entry.activeLeases.size === 0) {
        hasIdle = true;
        break;
      }
    }
    if (!hasIdle) return;

    const intervalMs = Math.max(1_000, Math.min(60_000, Math.floor(this.policy.idleTtlMs / 2)));
    this.sweepTimer = setTimeout(() => {
      this.sweepTimer = null;
      void this.sweepIdle().then(() => {
        this.scheduleSweeperIfNeeded();
      });
    }, intervalMs);
    this.sweepTimer.unref?.();
  }

  private reconnectDelay(attempt: number, retryAfterSec: number | null): number {
    if (retryAfterSec !== null && retryAfterSec > 0) {
      return Math.round(retryAfterSec * 1_000);
    }
    const raw = Math.min(this.policy.reconnectBaseMs * 2 ** Math.min(attempt, 6), this.policy.reconnectMaxMs);
    return this.jitter(raw);
  }
}

// MARK: - Process-scoped pool registry (keyed by token fingerprint)

interface GlobalPoolRegistry {
  pools: Map<string, EventSubscriptionPool>;
  hooksRegistered: boolean;
}

const REGISTRY_SYMBOL = Symbol.for("review-ninja.event-subscription-pools");

function getRegistry(): GlobalPoolRegistry {
  const g = globalThis as unknown as Record<symbol, GlobalPoolRegistry | undefined>;
  if (!g[REGISTRY_SYMBOL]) {
    g[REGISTRY_SYMBOL] = { pools: new Map(), hooksRegistered: false };
  }
  const registry = g[REGISTRY_SYMBOL]!;
  if (!registry.hooksRegistered) {
    registry.hooksRegistered = true;
    const cleanup = () => {
      void shutdownAllEventSubscriptions();
    };
    process.once("SIGTERM", cleanup);
    process.once("SIGINT", cleanup);
  }
  return registry;
}

function tokenFingerprint(token: string): string {
  return createHash("sha256").update(token).digest("hex").slice(0, 16);
}

function createGitHubTransport(token: string): EventSubscriptionTransport {
  return {
    get supportsEventStreams() {
      return supportsEventStreams();
    },
    createEventSubscription: (ref, eventTypes) => createEventSubscription(token, ref, eventTypes),
    deleteEventSubscription: (id) => deleteEventSubscription(token, id),
    streamEvents: (eventsUrl, signal) => streamGitHubEvents(token, eventsUrl, signal),
  };
}

/** Returns the process-scoped `EventSubscriptionPool` for `token`, creating it lazily. */
export function getEventSubscriptionPool(token: string): EventSubscriptionPool {
  const registry = getRegistry();
  const key = tokenFingerprint(token);
  let pool = registry.pools.get(key);
  if (!pool) {
    pool = new EventSubscriptionPool({ transport: createGitHubTransport(token) });
    registry.pools.set(key, pool);
  }
  return pool;
}

/** Closes all active streams and deletes Review Ninja-owned subscriptions for `token` (e.g. on sign-out). */
export async function shutdownEventSubscriptions(token: string): Promise<void> {
  const registry = getRegistry();
  const key = tokenFingerprint(token);
  const pool = registry.pools.get(key);
  if (!pool) return;
  registry.pools.delete(key);
  await pool.shutdown();
}

/** Shuts down every active pool in the current Node process. */
export async function shutdownAllEventSubscriptions(): Promise<void> {
  const registry = getRegistry();
  const pools = [...registry.pools.values()];
  registry.pools.clear();
  await Promise.allSettled(pools.map((pool) => pool.shutdown()));
}
