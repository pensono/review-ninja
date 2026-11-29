import { fetchFileContent, fetchFileContents, fetchMergeBase } from "@/lib/github/pull";
import { authorized, errorResponse, parsePullRef } from "@/lib/server/http";

const SHA = /^[0-9a-f]{40}$/;
const MAX_BATCH = 20;

/**
 * Returns a file's text at a commit, given as `sha`.
 *
 * With `base` (the tip of the base branch), returns instead the file as it was
 * before the pull request: at the merge base of `base` and `sha`.
 *
 * Commits must be full SHAs so the response is immutable and can be cached by
 * the browser.
 */
export async function GET(
  request: Request,
  ctx: RouteContext<"/api/pulls/[owner]/[repo]/[number]/file">,
) {
  const ref = parsePullRef(await ctx.params);
  if (!ref) return errorResponse("Invalid pull request reference", 400);

  const url = new URL(request.url);
  const path = url.searchParams.get("path");
  const sha = url.searchParams.get("sha");
  const base = url.searchParams.get("base");
  if (!path || !sha || !SHA.test(sha) || (base !== null && !SHA.test(base))) {
    return errorResponse("Expected `path` and a full commit `sha`", 400);
  }

  return authorized(request, async (token) => {
    const commit = base === null ? sha : await fetchMergeBase(token, ref, base, sha);
    const content = await fetchFileContent(token, ref, path, commit);
    return Response.json(content, {
      headers: { "Cache-Control": "private, max-age=31536000, immutable" },
    });
  });
}

/** Fetches up to 20 files at one commit SHA in a single GraphQL round-trip. */
export async function POST(
  request: Request,
  ctx: RouteContext<"/api/pulls/[owner]/[repo]/[number]/file">,
) {
  const ref = parsePullRef(await ctx.params);
  if (!ref) return errorResponse("Invalid pull request reference", 400);

  let body: { sha?: unknown; paths?: unknown };
  try {
    body = (await request.json()) as { sha?: unknown; paths?: unknown };
  } catch {
    return errorResponse("Invalid JSON body", 400);
  }
  if (
    typeof body.sha !== "string" ||
    !SHA.test(body.sha) ||
    !Array.isArray(body.paths) ||
    body.paths.length === 0 ||
    body.paths.length > MAX_BATCH ||
    !body.paths.every((item): item is string => typeof item === "string" && item.length > 0)
  ) {
    return errorResponse("Expected `sha` and 1–20 file `paths`", 400);
  }
  const sha = body.sha;
  const paths = body.paths;

  return authorized(request, async (token) => {
    const files = await fetchFileContents(token, ref, paths, sha);
    return Response.json(files);
  });
}
