import { GitHubError } from "@/lib/github/client";
import { fetchViewer } from "@/lib/github/pull";
import { shutdownEventSubscriptions } from "@/lib/server/event-subscriptions";
import { authorized, errorResponse, guardCrossSite } from "@/lib/server/http";
import {
  clearToken,
  detectGitHubLogins,
  getGitHubLoginMethod,
  getToken,
  isGitHubLoginMethod,
  setGitHubLoginMethod,
  setToken,
} from "@/lib/server/session";

export async function GET(request: Request) {
  return authorized(request, async (token, source) => {
    const fresh = new URL(request.url).searchParams.get("refresh") === "1";
    const [viewer, method, detected] = await Promise.all([
      fetchViewer(token),
      getGitHubLoginMethod(),
      detectGitHubLogins(fresh),
    ]);
    return Response.json({ viewer, source, method, detected });
  });
}

/** Signs in with a personal access token after checking that GitHub accepts it. */
export async function POST(request: Request) {
  const rejection = guardCrossSite(request);
  if (rejection) return rejection;

  const body = (await request.json().catch(() => null)) as { token?: unknown; method?: unknown } | null;
  const token = typeof body?.token === "string" ? body.token.trim() : "";
  if (!token) return errorResponse("Enter a GitHub token", 400);

  try {
    const viewer = await fetchViewer(token);
    await setToken(token);
    const detected = await detectGitHubLogins();
    const desired = isGitHubLoginMethod(body?.method) ? body.method : await getGitHubLoginMethod();
    if (desired === "auto" && (detected.hasEnvToken || detected.cliAuthenticated)) {
      // A higher-priority source is detected under Auto, so pin Personal Access Token to honor this sign-in.
      await setGitHubLoginMethod("token");
    } else if (isGitHubLoginMethod(body?.method)) {
      await setGitHubLoginMethod(body.method);
    } else if (desired !== "auto") {
      await setGitHubLoginMethod("token");
    }
    const method = await getGitHubLoginMethod();
    return Response.json({ viewer, source: "cookie", method, detected });
  } catch (error) {
    if (error instanceof GitHubError && error.status === 401) {
      return errorResponse("GitHub rejected that token", 401);
    }
    if (error instanceof GitHubError) return errorResponse(error.message, error.status);
    return errorResponse("Could not reach GitHub", 502);
  }
}

/** Switches the active GitHub login method (Auto or an explicit override). */
export async function PATCH(request: Request) {
  const rejection = guardCrossSite(request);
  if (rejection) return rejection;

  const body = (await request.json().catch(() => null)) as { method?: unknown } | null;
  if (!isGitHubLoginMethod(body?.method)) {
    return errorResponse("Invalid login method", 400);
  }
  const nextMethod = body.method;
  const resolved = await getToken(nextMethod, nextMethod === "cli" || nextMethod === "auto");
  if (!resolved) {
    const message =
      nextMethod === "cli"
        ? "GitHub CLI is not signed in. Run `gh auth login` in a terminal, then try again."
        : nextMethod === "env"
          ? "GITHUB_TOKEN is not set in the server environment."
          : nextMethod === "token"
            ? "No personal access token is saved yet."
            : "No GitHub credentials were detected.";
    return errorResponse(message, 400);
  }

  try {
    const viewer = await fetchViewer(resolved.token);
    await setGitHubLoginMethod(nextMethod);
    const detected = await detectGitHubLogins();
    return Response.json({ viewer, source: resolved.source, method: nextMethod, detected });
  } catch (error) {
    if (error instanceof GitHubError && error.status === 401) {
      return errorResponse("GitHub rejected that credential", 401);
    }
    if (error instanceof GitHubError) return errorResponse(error.message, error.status);
    return errorResponse("Could not reach GitHub", 502);
  }
}

export async function DELETE(request: Request) {
  const rejection = guardCrossSite(request);
  if (rejection) return rejection;
  const previous = await getToken();
  if (previous) {
    await shutdownEventSubscriptions(previous.token);
  }
  await clearToken();
  if ((await getGitHubLoginMethod()) === "token") {
    await setGitHubLoginMethod("auto");
  }
  // Another source (GITHUB_TOKEN or gh CLI) may still apply under Auto after the cookie is gone.
  const remaining = await getToken();
  return Response.json({ signedOut: remaining === null });
}
