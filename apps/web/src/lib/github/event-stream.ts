import { apiBase, GitHubError, githubHeaders, responseFailure, supportsEventStreams } from "./client";
import type { PullRef } from "./types";

/**
 * Pull request event types supported by GitHub Event Streams (`POST /event-subscriptions`).
 *
 * Unknown event types return `422 Unprocessable Content`, so only documented PR event types are subscribed to.
 * Legacy commit statuses, thread resolution, and conversation-tab comments stay covered by relaxed ETag and full
 * refresh backstops.
 */
export const PULL_EVENT_TYPES = [
  "com.github.pull_request.review.submitted.v1",
  "com.github.pull_request.head.changed.v1",
  "com.github.pull_request.state.changed.v1",
  "com.github.pull_request.merge_conflict.v1",
  "com.github.pull_request.check_suite.status.changed.v1",
] as const;

export type PullEventType = (typeof PULL_EVENT_TYPES)[number];

export interface EventSubscription {
  id: string;
  resourceUrl: string;
  eventTypes: string[];
  createdAt: number | null;
  expiresAt: number;
  eventsUrl: string;
  /**
   * True only when GitHub responded `201 Created`, meaning Review Ninja created this subscription.
   * A `200 OK` response means GitHub reused an existing subscription that another tool may own.
   */
  createdByClient: boolean;
}

export interface PullStreamEvent {
  id: string | null;
  type: string;
  apiUrl: string | null;
  conclusion: string | null;
}

export type StreamEndOutcome = "reconnect" | "subscription_ended" | string;

export type GitHubStreamEvent =
  | { kind: "opened" }
  | { kind: "change"; event: PullStreamEvent }
  | { kind: "ended"; outcome: StreamEndOutcome };

export interface SSEFrame {
  id: string | null;
  event: string | null;
  data: string;
}

/**
 * Pure line-oriented Server-Sent Events parser following WHATWG SSE framing rules.
 *
 * Feed lines without trailing `\r`/`\n`, including blank lines (which delimit frames). Comment lines starting with
 * `:` (used by GitHub for <=15 s heartbeats) are ignored.
 */
export class SSEParser {
  private id: string | null = null;
  private event: string | null = null;
  private dataLines: string[] = [];

  feed(line: string): SSEFrame | null {
    if (line === "") return this.dispatch();
    if (line.startsWith(":")) return null;

    const colon = line.indexOf(":");
    const field = colon === -1 ? line : line.slice(0, colon);
    let value = colon === -1 ? "" : line.slice(colon + 1);
    if (value.startsWith(" ")) value = value.slice(1);

    if (field === "event") {
      this.event = value;
    } else if (field === "data") {
      this.dataLines.push(value);
    } else if (field === "id" && !value.includes("\0")) {
      this.id = value;
    }
    return null;
  }

  finish(): SSEFrame | null {
    return this.dispatch();
  }

  private dispatch(): SSEFrame | null {
    const id = this.id;
    const event = this.event;
    const dataLines = this.dataLines;
    this.id = null;
    this.event = null;
    this.dataLines = [];
    if (dataLines.length === 0 && event === null) return null;
    return { id, event, data: dataLines.join("\n") };
  }
}

export function parseGitHubStreamEvent(frame: SSEFrame): GitHubStreamEvent | null {
  let payload: Record<string, unknown> | null = null;
  if (frame.data) {
    try {
      const parsed: unknown = JSON.parse(frame.data);
      if (parsed && typeof parsed === "object") {
        payload = parsed as Record<string, unknown>;
      }
    } catch {
      payload = null;
    }
  }

  if (frame.event === "github.stream.end") {
    const outcome = typeof payload?.outcome === "string" ? payload.outcome : "reconnect";
    return { kind: "ended", outcome };
  }

  const eventType =
    frame.event ??
    (typeof payload?.type === "string" ? payload.type : null) ??
    (typeof payload?.event === "string" ? payload.event : null);
  if (!eventType) return null;

  const inner =
    payload?.data && typeof payload.data === "object" ? (payload.data as Record<string, unknown>) : null;
  const apiUrl =
    (typeof inner?.api_url === "string" ? inner.api_url : null) ??
    (typeof payload?.api_url === "string" ? payload.api_url : null);
  const conclusion =
    (typeof inner?.conclusion === "string" ? inner.conclusion : null) ??
    (typeof payload?.conclusion === "string" ? payload.conclusion : null);
  const id = frame.id ?? (typeof payload?.id === "string" ? payload.id : null);

  return { kind: "change", event: { id, type: eventType, apiUrl, conclusion } };
}

interface RawEventSubscription {
  id: string;
  resource_url: string;
  event_types: string[];
  created_at?: string;
  expires_at: string;
  events_url: string;
}

function toSubscription(raw: RawEventSubscription, createdByClient: boolean): EventSubscription {
  const expiresAt = Date.parse(raw.expires_at);
  if (!raw.id || !raw.events_url || Number.isNaN(expiresAt)) {
    throw new GitHubError("GitHub returned an invalid event subscription", 502);
  }
  const createdAt = raw.created_at ? Date.parse(raw.created_at) : Number.NaN;
  return {
    id: raw.id,
    resourceUrl: raw.resource_url,
    eventTypes: Array.isArray(raw.event_types) ? raw.event_types : [],
    createdAt: Number.isNaN(createdAt) ? null : createdAt,
    expiresAt,
    eventsUrl: raw.events_url,
    createdByClient,
  };
}

export async function createEventSubscription(
  token: string,
  ref: PullRef,
  eventTypes: readonly PullEventType[] = PULL_EVENT_TYPES,
): Promise<EventSubscription> {
  if (!supportsEventStreams()) {
    throw new GitHubError("Event streams are only supported on github.com", 403);
  }
  const res = await fetch(`${apiBase()}/event-subscriptions`, {
    method: "POST",
    headers: {
      ...githubHeaders(token, "application/vnd.github+json"),
      "Content-Type": "application/json",
    },
    body: JSON.stringify({
      resource_url: `https://github.com/${ref.owner}/${ref.repo}/pull/${ref.number}`,
      event_types: eventTypes,
    }),
    cache: "no-store",
  });
  if (!res.ok) throw await responseFailure(res);
  const raw = (await res.json()) as RawEventSubscription;
  return toSubscription(raw, res.status === 201);
}

export async function deleteEventSubscription(token: string, id: string): Promise<void> {
  if (!supportsEventStreams()) return;
  const res = await fetch(`${apiBase()}/event-subscriptions/${encodeURIComponent(id)}`, {
    method: "DELETE",
    headers: githubHeaders(token, "application/vnd.github+json"),
    cache: "no-store",
  });
  if (res.status === 404) return;
  if (!res.ok) throw await responseFailure(res);
}

export async function* streamGitHubEvents(
  token: string,
  eventsUrl: string,
  signal: AbortSignal,
): AsyncGenerator<GitHubStreamEvent, void, void> {
  const baseOrigin = new URL(apiBase()).origin;
  const targetOrigin = new URL(eventsUrl).origin;
  if (targetOrigin !== baseOrigin) {
    throw new GitHubError("Refusing to stream events from untrusted host", 400);
  }

  const res = await fetch(eventsUrl, {
    headers: {
      ...githubHeaders(token, "text/event-stream"),
      "Cache-Control": "no-cache",
    },
    cache: "no-store",
    signal,
  });
  if (!res.ok) throw await responseFailure(res);
  if (!res.body) throw new GitHubError("GitHub event stream returned an empty body", 502);

  yield { kind: "opened" };

  const reader = res.body.getReader();
  const decoder = new TextDecoder();
  const parser = new SSEParser();
  let buffer = "";

  const onAbort = () => {
    void reader.cancel().catch(() => {});
  };
  signal.addEventListener("abort", onAbort, { once: true });

  try {
    while (!signal.aborted) {
      const { value, done } = await reader.read();
      if (done) break;
      buffer += decoder.decode(value, { stream: true });
      let newline = buffer.indexOf("\n");
      while (newline !== -1) {
        let line = buffer.slice(0, newline);
        buffer = buffer.slice(newline + 1);
        if (line.endsWith("\r")) line = line.slice(0, -1);
        const frame = parser.feed(line);
        if (frame) {
          const event = parseGitHubStreamEvent(frame);
          if (event) yield event;
        }
        newline = buffer.indexOf("\n");
      }
    }

    buffer += decoder.decode();
    if (buffer.length > 0) {
      const line = buffer.endsWith("\r") ? buffer.slice(0, -1) : buffer;
      const frame = parser.feed(line);
      if (frame) {
        const event = parseGitHubStreamEvent(frame);
        if (event) yield event;
      }
    }
    const tail = parser.finish();
    if (tail) {
      const event = parseGitHubStreamEvent(tail);
      if (event) yield event;
    }
  } finally {
    signal.removeEventListener("abort", onAbort);
    try {
      await reader.cancel();
    } catch {
      // Already closed.
    }
  }
}
