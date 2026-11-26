import "server-only";

import { GitHubError } from "@/lib/github/client";
import type { ApiError, PullRef } from "@/lib/github/types";
import { getToken, type TokenSource } from "./session";

export function errorResponse(message: string, status: number): Response {
  return Response.json({ error: message, status } satisfies ApiError, { status });
}

/**
 * Rejects requests that another site caused the browser to send. The session
 * cookie is `SameSite=Lax`, but the `GITHUB_TOKEN` fallback needs no cookie at
 * all, so the fetch metadata and origin are checked explicitly.
 */
function crossSiteRejection(request: Request): Response | null {
  const site = request.headers.get("sec-fetch-site");
  if (site && site !== "same-origin" && site !== "none") {
    return errorResponse("Cross-site requests are not allowed", 403);
  }
  if (request.method !== "GET" && request.method !== "HEAD") {
    const origin = request.headers.get("origin");
    if (origin && new URL(origin).host !== request.headers.get("host")) {
      return errorResponse("Cross-site requests are not allowed", 403);
    }
  }
  return null;
}

/** Runs a handler with the caller's GitHub token, translating failures to JSON errors. */
export async function authorized(
  request: Request,
  handler: (token: string, source: TokenSource) => Promise<Response>,
): Promise<Response> {
  const rejection = crossSiteRejection(request);
  if (rejection) return rejection;

  const session = await getToken();
  if (!session) return errorResponse("Not signed in", 401);

  try {
    return await handler(session.token, session.source);
  } catch (error) {
    if (error instanceof GitHubError) return errorResponse(error.message, error.status);
    console.error(error);
    return errorResponse("Something went wrong talking to GitHub", 502);
  }
}

export function guardCrossSite(request: Request): Response | null {
  return crossSiteRejection(request);
}

/**
 * Runs a handler that works with this computer's files rather than GitHub. The server listens only locally, but a
 * page elsewhere could still have the browser ask, so it takes the same checks as GitHub's routes.
 */
export async function local(request: Request, handler: () => Promise<Response>): Promise<Response> {
  const rejection = crossSiteRejection(request);
  if (rejection) return rejection;
  if (!(await getToken())) return errorResponse("Not signed in", 401);
  try {
    return await handler();
  } catch (error) {
    if (error instanceof Error && error.name === "GitError") return errorResponse(error.message, 409);
    console.error(error);
    return errorResponse("Something went wrong reading this session", 500);
  }
}

const SESSION_ID = /^(bc-)?[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;

export function isSessionId(id: string): boolean {
  return SESSION_ID.test(id);
}

const NAME = /^[A-Za-z0-9._-]+$/;

/** Validates route params for a pull request. Returns null if they are malformed. */
export function parsePullRef(params: {
  owner: string;
  repo: string;
  number: string;
}): PullRef | null {
  const number = Number(params.number);
  if (!NAME.test(params.owner) || !NAME.test(params.repo)) return null;
  if (!Number.isInteger(number) || number <= 0) return null;
  return { owner: params.owner, repo: params.repo, number };
}
