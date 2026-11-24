import { fetchMergeOptions } from "@/lib/github/merge-options";
import { authorized, errorResponse, parsePullRef } from "@/lib/server/http";

/** How the viewer may merge the pull request: the methods allowed, its merge status, and whether they may bypass. */
export async function GET(
  request: Request,
  ctx: RouteContext<"/api/pulls/[owner]/[repo]/[number]/merge-options">,
) {
  const ref = parsePullRef(await ctx.params);
  if (!ref) return errorResponse("Invalid pull request reference", 400);

  return authorized(request, async (token) =>
    Response.json(await fetchMergeOptions(token, ref), { headers: { "Cache-Control": "no-store" } }),
  );
}
