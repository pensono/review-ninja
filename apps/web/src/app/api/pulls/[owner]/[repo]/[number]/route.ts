import { fetchPull } from "@/lib/github/pull";
import { authorized, errorResponse, parsePullRef } from "@/lib/server/http";

export async function GET(
  request: Request,
  ctx: RouteContext<"/api/pulls/[owner]/[repo]/[number]">,
) {
  const ref = parsePullRef(await ctx.params);
  if (!ref) return errorResponse("Invalid pull request reference", 400);
  return authorized(request, async (token) => Response.json(await fetchPull(token, ref)));
}
