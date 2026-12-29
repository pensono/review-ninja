import { describe, expect, it, vi } from "vitest";

vi.mock("server-only", () => ({}));

import { GitHubError } from "@/lib/github/client";
import {
  PULL_EVENT_TYPES,
  SSEParser,
  parseGitHubStreamEvent,
  type EventSubscription,
  type GitHubStreamEvent,
} from "@/lib/github/event-stream";
import type { PullRef } from "@/lib/github/types";
import {
  EventSubscriptionPool,
  InMemoryEventSubscriptionLedger,
  type EventSubscriptionTransport,
  type PullStreamUpdate,
} from "./event-subscriptions";

function ref(number: number): PullRef {
  return { owner: "acme", repo: "app", number };
}

function makeSub(
  number: number,
  options: { id?: string; expiresAt?: number; createdByClient?: boolean } = {},
): EventSubscription {
  const id = options.id ?? `sub_${number}`;
  return {
    id,
    resourceUrl: `https://github.com/acme/app/pull/${number}`,
    eventTypes: [...PULL_EVENT_TYPES],
    createdAt: 1_700_000_000_000,
    expiresAt: options.expiresAt ?? 1_700_086_400_000,
    eventsUrl: `https://api.github.com/event-subscriptions/${id}/events`,
    createdByClient: options.createdByClient ?? true,
  };
}

describe("SSEParser & parseGitHubStreamEvent", () => {
  it("parses CloudEvents with multi-line data and ignores heartbeat comments", () => {
    const parser = new SSEParser();
    expect(parser.feed(": keepalive")).toBeNull();
    expect(parser.feed("id: evt_1")).toBeNull();
    expect(parser.feed("event: com.github.pull_request.review.submitted.v1")).toBeNull();
    expect(parser.feed('data: {"data":{"api_url":"https://api.github.com/repos/o/r/pulls/1"')).toBeNull();
    expect(parser.feed('data: ,"conclusion":"success"}}')).toBeNull();
    const frame = parser.feed("");
    expect(frame).not.toBeNull();

    expect(parseGitHubStreamEvent(frame!)).toEqual({
      kind: "change",
      event: {
        id: "evt_1",
        type: "com.github.pull_request.review.submitted.v1",
        apiUrl: "https://api.github.com/repos/o/r/pulls/1",
        conclusion: "success",
      },
    });
  });

  it("parses github.stream.end outcomes", () => {
    const parser = new SSEParser();
    parser.feed("event: github.stream.end");
    parser.feed('data: {"outcome":"reconnect"}');
    expect(parseGitHubStreamEvent(parser.feed("")!)).toEqual({ kind: "ended", outcome: "reconnect" });

    parser.feed("event: github.stream.end");
    parser.feed('data: {"outcome":"subscription_ended"}');
    expect(parseGitHubStreamEvent(parser.feed("")!)).toEqual({ kind: "ended", outcome: "subscription_ended" });
  });
});

describe("EventSubscriptionPool hygiene", () => {
  it("only deletes owned (201) subscriptions and never deletes reused (200) external subscriptions", async () => {
    const now = 1_700_000_000_000;
    const ledger = new InMemoryEventSubscriptionLedger();
    const deleted: string[] = [];

    const transport: EventSubscriptionTransport = {
      supportsEventStreams: true,
      createEventSubscription: async (r) =>
        makeSub(r.number, {
          id: `sub_${r.number}`,
          expiresAt: now + 86_400_000,
          createdByClient: r.number === 1,
        }),
      deleteEventSubscription: async (id) => {
        deleted.push(id);
      },
      async *streamEvents() {},
    };

    const pool = new EventSubscriptionPool({ transport, ledger, now: () => now, sleep: async () => {} });

    const lease1 = await pool.acquire(ref(1));
    const lease2 = await pool.acquire(ref(2));
    expect(lease1?.owned).toBe(true);
    expect(lease2?.owned).toBe(false);
    expect(Object.keys(ledger.loadOwned())).toEqual(["sub_1"]);

    await pool.release(lease1!);
    await pool.release(lease2!);
    await pool.shutdown();

    expect(deleted).toEqual(["sub_1"]);
    expect(ledger.loadOwned()).toEqual({});
  });

  it("evicts least recently used idle subscriptions to honor maxRetained", async () => {
    let now = 1_700_000_000_000;
    const deleted: string[] = [];
    let seq = 0;

    const transport: EventSubscriptionTransport = {
      supportsEventStreams: true,
      createEventSubscription: async (r) => makeSub(r.number, { id: `sub_${r.number}_${++seq}`, expiresAt: now + 86_400_000 }),
      deleteEventSubscription: async (id) => {
        deleted.push(id);
      },
      async *streamEvents() {},
    };

    const pool = new EventSubscriptionPool({
      transport,
      policy: { maxRetained: 2, idleTtlMs: 300_000 },
      now: () => now,
      sleep: async () => {},
    });

    const l1 = (await pool.acquire(ref(1)))!;
    await pool.release(l1);
    now += 10_000;

    const l2 = (await pool.acquire(ref(2)))!;
    await pool.release(l2);
    now += 10_000;

    const l3 = (await pool.acquire(ref(3)))!;
    expect(deleted).toEqual(["sub_1_1"]);
    expect(pool.snapshot().retainedKeys.sort()).toEqual(["acme/app#2", "acme/app#3"]);

    await pool.release(l3);
    await pool.shutdown();
  });

  it("shares one subscription across concurrent leases and never evicts a leased PR", async () => {
    let now = 1_700_000_000_000;
    let createCalls = 0;
    const deleted: string[] = [];

    const transport: EventSubscriptionTransport = {
      supportsEventStreams: true,
      createEventSubscription: async (r) => {
        createCalls += 1;
        return makeSub(r.number, { id: `sub_${r.number}_${createCalls}`, expiresAt: now + 86_400_000 });
      },
      deleteEventSubscription: async (id) => {
        deleted.push(id);
      },
      async *streamEvents() {},
    };

    const pool = new EventSubscriptionPool({
      transport,
      policy: { maxRetained: 1, idleTtlMs: 60_000 },
      now: () => now,
      sleep: async () => {},
    });

    const l1a = (await pool.acquire(ref(1)))!;
    const l1b = (await pool.acquire(ref(1)))!;
    expect(createCalls).toBe(1);
    expect(l1a.subscription.id).toBe(l1b.subscription.id);
    expect(pool.snapshot().activeLeaseCount).toBe(2);

    await pool.release(l1a);
    now += 120_000;
    await pool.sweepIdle();
    // Still leased by l1b -> must NOT be deleted.
    expect(deleted).toEqual([]);

    await pool.release(l1b);
    now += 120_000;
    await pool.sweepIdle();
    expect(deleted).toEqual(["sub_1_1"]);
  });

  it("reaps live orphans on startup and prunes expired ones without calling GitHub", async () => {
    const now = 1_700_000_000_000;
    const ledger = new InMemoryEventSubscriptionLedger({
      orphan_live: now + 3_600_000,
      orphan_expired: now - 60_000,
    });
    const deleted: string[] = [];

    const transport: EventSubscriptionTransport = {
      supportsEventStreams: true,
      createEventSubscription: async (r) => makeSub(r.number),
      deleteEventSubscription: async (id) => {
        deleted.push(id);
      },
      async *streamEvents() {},
    };

    const pool = new EventSubscriptionPool({ transport, ledger, now: () => now });
    await pool.reapOrphansIfNeeded();

    expect(deleted).toEqual(["orphan_live"]);
    expect(ledger.loadOwned()).toEqual({});
  });

  it("disables stickily on non-github.com hosts and 403 responses", async () => {
    const unsupported = new EventSubscriptionPool({
      transport: {
        supportsEventStreams: false,
        createEventSubscription: async () => {
          throw new Error("should not be called");
        },
        deleteEventSubscription: async () => {},
        async *streamEvents() {},
      },
    });
    expect(await unsupported.acquire(ref(1))).toBeNull();
    expect(unsupported.snapshot().availability).toEqual({ state: "unavailable" });

    let createCalls = 0;
    const pool403 = new EventSubscriptionPool({
      transport: {
        supportsEventStreams: true,
        createEventSubscription: async () => {
          createCalls += 1;
          throw new GitHubError("Event subscriptions are not enabled for this account", 403);
        },
        deleteEventSubscription: async () => {},
        async *streamEvents() {},
      },
    });
    expect(await pool403.acquire(ref(1))).toBeNull();
    expect(pool403.snapshot().availability).toEqual({ state: "unavailable" });
    expect(await pool403.acquire(ref(2))).toBeNull();
    expect(createCalls).toBe(1);
  });

  it("reclaims idle owned subscriptions to recover from 422 quota errors", async () => {
    const now = 1_700_000_000_000;
    const deleted: string[] = [];
    let attempt = 0;

    const transport: EventSubscriptionTransport = {
      supportsEventStreams: true,
      createEventSubscription: async (r) => {
        attempt += 1;
        if (r.number === 2 && attempt === 2) {
          throw new GitHubError("Subscription limit exceeded", 422);
        }
        return makeSub(r.number, { id: `sub_${r.number}_${attempt}`, expiresAt: now + 86_400_000 });
      },
      deleteEventSubscription: async (id) => {
        deleted.push(id);
      },
      async *streamEvents() {},
    };

    const pool = new EventSubscriptionPool({ transport, now: () => now });
    const l1 = (await pool.acquire(ref(1)))!;
    await pool.release(l1);

    const l2 = await pool.acquire(ref(2));
    expect(l2).not.toBeNull();
    expect(deleted).toEqual(["sub_1_1"]);

    await pool.release(l2!);
    await pool.shutdown();
  });

  it("closes active SSE streams BEFORE deleting subscriptions on shutdown", async () => {
    const now = 1_700_000_000_000;
    const log: string[] = [];
    let connectedResolve!: () => void;
    const connected = new Promise<void>((resolve) => {
      connectedResolve = resolve;
    });

    const transport: EventSubscriptionTransport = {
      supportsEventStreams: true,
      createEventSubscription: async (r) => {
        log.push(`create:${r.number}`);
        return makeSub(r.number, { id: `sub_${r.number}`, expiresAt: now + 86_400_000 });
      },
      deleteEventSubscription: async (id) => {
        log.push(`delete:${id}`);
      },
      async *streamEvents(_url, signal): AsyncGenerator<GitHubStreamEvent, void, void> {
        log.push("stream-open");
        yield { kind: "opened" };
        try {
          await new Promise<void>((resolve) => {
            if (signal.aborted) resolve();
            else signal.addEventListener("abort", () => resolve(), { once: true });
          });
        } finally {
          log.push("stream-close");
        }
      },
    };

    const pool = new EventSubscriptionPool({ transport, now: () => now, sleep: async () => {} });
    const externalAbort = new AbortController();
    const updates: PullStreamUpdate[] = [];
    const watchPromise = pool.watch(ref(42), externalAbort.signal, (u) => {
      updates.push(u);
      if (u.kind === "connected") connectedResolve();
    });

    await connected;
    await pool.shutdown();
    await watchPromise;

    const closeIdx = log.indexOf("stream-close");
    const deleteIdx = log.indexOf("delete:sub_42");
    expect(closeIdx).toBeGreaterThanOrEqual(0);
    expect(deleteIdx).toBeGreaterThan(closeIdx);
  });

  it("recreates subscription after github.stream.end subscription_ended without sending DELETE", async () => {
    const now = 1_700_000_000_000;
    const deleted: string[] = [];
    let createCalls = 0;
    const externalAbort = new AbortController();
    const updates: PullStreamUpdate[] = [];

    const transport: EventSubscriptionTransport = {
      supportsEventStreams: true,
      createEventSubscription: async (r) => {
        createCalls += 1;
        return makeSub(r.number, { id: `sub_${createCalls}`, expiresAt: now + 86_400_000 });
      },
      deleteEventSubscription: async (id) => {
        deleted.push(id);
      },
      async *streamEvents(url): AsyncGenerator<GitHubStreamEvent, void, void> {
        yield { kind: "opened" };
        if (url.includes("sub_1")) {
          yield { kind: "ended", outcome: "subscription_ended" };
          return;
        }
        yield {
          kind: "change",
          event: { id: "e2", type: "com.github.pull_request.head.changed.v1", apiUrl: null, conclusion: null },
        };
        externalAbort.abort();
      },
    };

    const pool = new EventSubscriptionPool({
      transport,
      now: () => now,
      sleep: async () => {},
      jitter: (ms) => ms,
    });

    await pool.watch(ref(9), externalAbort.signal, (u) => updates.push(u));

    expect(createCalls).toBe(2);
    // sub_1 ended server-side so no redundant DELETE for sub_1; sub_2 is warm in pool until shutdown.
    expect(deleted).toEqual([]);
    expect(updates.some((u) => u.kind === "event" && u.event.id === "e2")).toBe(true);

    await pool.shutdown();
    expect(deleted).toEqual(["sub_2"]);
  });
});
