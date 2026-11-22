import { GitHubError } from "@/lib/github/client";
import { fetchViewer } from "@/lib/github/pull";
import { authorized, errorResponse, guardCrossSite } from "@/lib/server/http";
import { clearToken, getToken, setToken } from "@/lib/server/session";

export async function GET(request: Request) {
  return authorized(request, async (token, source) => {
    const viewer = await fetchViewer(token);
    return Response.json({ viewer, source });
  });
}

/** Signs in with a personal access token after checking that GitHub accepts it. */
export async function POST(request: Request) {
  const rejection = guardCrossSite(request);
  if (rejection) return rejection;

  const body = (await request.json().catch(() => null)) as { token?: unknown } | null;
  const token = typeof body?.token === "string" ? body.token.trim() : "";
  if (!token) return errorResponse("Enter a GitHub token", 400);

  try {
    const viewer = await fetchViewer(token);
    await setToken(token);
    return Response.json({ viewer, source: "cookie" });
  } catch (error) {
    if (error instanceof GitHubError && error.status === 401) {
      return errorResponse("GitHub rejected that token", 401);
    }
    if (error instanceof GitHubError) return errorResponse(error.message, error.status);
    return errorResponse("Could not reach GitHub", 502);
  }
}

export async function DELETE(request: Request) {
  const rejection = guardCrossSite(request);
  if (rejection) return rejection;
  await clearToken();
  // A token from the environment still applies after the cookie is gone.
  const remaining = await getToken();
  return Response.json({ signedOut: remaining === null });
}
