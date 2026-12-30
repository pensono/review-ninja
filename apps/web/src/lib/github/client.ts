const DEFAULT_API = "https://api.github.com";
const API_VERSION = "2022-11-28";
export const ASYNC_MERGE_API_VERSION = "2026-03-10";

export function apiBase(): string {
  const configured = process.env.GITHUB_API_URL?.trim();
  return configured ? configured.replace(/\/+$/, "") : DEFAULT_API;
}

/** Event Streams is currently available on `github.com` (`https://api.github.com`) only. */
export function supportsEventStreams(): boolean {
  return apiBase() === DEFAULT_API;
}

export class GitHubError extends Error {
  constructor(
    message: string,
    readonly status: number,
    readonly retryAfter: number | null = null,
  ) {
    super(message);
    this.name = "GitHubError";
  }
}

export function parseRetryAfter(header: string | null): number | null {
  if (!header) return null;
  const seconds = Number(header.trim());
  return Number.isFinite(seconds) && seconds >= 0 ? seconds : null;
}

export function githubHeaders(
  token: string,
  accept: string,
  apiVersion: string = API_VERSION,
): Record<string, string> {
  return {
    Authorization: `Bearer ${token}`,
    Accept: accept,
    "X-GitHub-Api-Version": apiVersion,
    "User-Agent": "review-ninja",
  };
}

function headers(token: string, accept: string, apiVersion?: string): HeadersInit {
  return githubHeaders(token, accept, apiVersion);
}

export async function responseFailure(res: Response): Promise<GitHubError> {
  let message = res.statusText || `GitHub responded with ${res.status}`;
  try {
    const body = (await res.json()) as { message?: string; errors?: { message?: string }[] };
    const detail = body.errors?.map((e) => e.message).filter(Boolean).join("; ");
    if (body.message) message = detail ? `${body.message}: ${detail}` : body.message;
  } catch {
    // The body was not JSON; the status text is the best description available.
  }
  return new GitHubError(message, res.status, parseRetryAfter(res.headers.get("retry-after")));
}

async function failure(res: Response): Promise<GitHubError> {
  return responseFailure(res);
}

/** Calls a REST endpoint and returns the raw response. Throws on non-2xx unless listed in `allowStatuses`. */
export async function restRaw(
  token: string,
  path: string,
  init: {
    method?: string;
    body?: unknown;
    accept?: string;
    apiVersion?: string;
    allowStatuses?: readonly number[];
  } = {},
): Promise<Response> {
  const res = await fetch(`${apiBase()}${path}`, {
    method: init.method ?? "GET",
    headers: {
      ...headers(token, init.accept ?? "application/vnd.github+json", init.apiVersion),
      ...(init.body === undefined ? {} : { "Content-Type": "application/json" }),
    },
    body: init.body === undefined ? undefined : JSON.stringify(init.body),
    cache: "no-store",
  });
  if (!res.ok && !init.allowStatuses?.includes(res.status)) throw await failure(res);
  return res;
}

export interface Changed {
  /** For what `path` answers now, to ask with next time. */
  etag: string | null;
  changed: boolean;
  /** The fewest seconds GitHub asks to wait before asking again, when it says. */
  pollInterval: number | null;
}

/**
 * Asks whether what a REST endpoint answers has changed since `etag`, without reading it. GitHub doesn't count an
 * answer that nothing changed against the rate limit.
 */
export async function restChanged(token: string, path: string, etag: string | null): Promise<Changed> {
  const res = await fetch(`${apiBase()}${path}`, {
    headers: {
      ...headers(token, "application/vnd.github+json"),
      ...(etag ? { "If-None-Match": etag } : {}),
    },
    cache: "no-store",
  });
  const pollInterval = Number(res.headers.get("x-poll-interval")) || null;
  if (res.status === 304) return { etag, changed: false, pollInterval };
  if (!res.ok) throw await failure(res);
  // Read rather than cancelled: Next.js keeps a copy of the response, and cancelling waits on that copy too.
  await res.arrayBuffer();
  return { etag: res.headers.get("etag"), changed: true, pollInterval };
}

export async function rest<T>(
  token: string,
  path: string,
  init: { method?: string; body?: unknown } = {},
): Promise<T> {
  const res = await restRaw(token, path, init);
  return (res.status === 204 ? undefined : await res.json()) as T;
}

interface GraphQLResponse<T> {
  data?: T;
  errors?: { message: string; type?: string }[];
}

/**
 * Runs a GraphQL operation. GitHub reports GraphQL failures with HTTP 200, so
 * any `errors` entry is treated as a failure rather than returning partial data,
 * unless `allowMissing` is set and every error is a node GitHub could not find.
 */
export async function graphql<T>(
  token: string,
  query: string,
  variables: Record<string, unknown> = {},
  { allowMissing = false }: { allowMissing?: boolean } = {},
): Promise<T> {
  const res = await fetch(`${apiBase()}/graphql`, {
    method: "POST",
    headers: { ...headers(token, "application/json"), "Content-Type": "application/json" },
    body: JSON.stringify({ query, variables }),
    cache: "no-store",
  });
  if (!res.ok) throw await failure(res);
  const body = (await res.json()) as GraphQLResponse<T>;
  const missingOnly = allowMissing && body.data && body.errors?.every((e) => e.type === "NOT_FOUND");
  if (body.errors?.length && !missingOnly) {
    const first = body.errors[0];
    const status =
      first.type === "NOT_FOUND" ? 404 : first.type === "FORBIDDEN" ? 403 : 422;
    throw new GitHubError(body.errors.map((e) => e.message).join("; "), status);
  }
  if (!body.data) throw new GitHubError("GitHub returned an empty response", 502);
  return body.data;
}

/** Encodes a repository path for use in a URL, keeping `/` separators. */
export function encodePath(path: string): string {
  return path.split("/").map(encodeURIComponent).join("/");
}
