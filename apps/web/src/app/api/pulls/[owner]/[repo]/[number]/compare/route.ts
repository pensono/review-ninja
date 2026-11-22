import { fetchCompare } from "@/lib/github/pull";
import { authorized, errorResponse, parsePullRef } from "@/lib/server/http";

const SHA = /^[0-9a-f]{40}$/;

/**
 * Returns the files changed by the commits after `base` up to and including
 * `head`. Commits must be full SHAs so the response is immutable.
 */
export async function GET(
  request: Request,
  ctx: RouteContext<"/api/pulls/[owner]/[repo]/[number]/compare">,
) {
  const ref = parsePullRef(await ctx.params);
  if (!ref) return errorResponse("Invalid pull request reference", 400);

  const url = new URL(request.url);
  const base = url.searchParams.get("base");
  const head = url.searchParams.get("head");
  if (!base || !head || !SHA.test(base) || !SHA.test(head)) {
    return errorResponse("Expected full commit SHAs `base` and `head`", 400);
  }

  return authorized(request, async (token) => {
    const result = await fetchCompare(token, ref, base, head);
    return Response.json(result, {
      headers: { "Cache-Control": "private, max-age=31536000, immutable" },
    });
  });
}
