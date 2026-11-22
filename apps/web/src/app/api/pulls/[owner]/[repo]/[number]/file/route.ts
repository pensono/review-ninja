import { fetchFileContent, fetchMergeBase } from "@/lib/github/pull";
import { authorized, errorResponse, parsePullRef } from "@/lib/server/http";

const SHA = /^[0-9a-f]{40}$/;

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
