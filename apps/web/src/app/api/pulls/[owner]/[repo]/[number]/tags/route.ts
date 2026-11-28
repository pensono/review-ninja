import { fetchPullTags } from "@/lib/github/watch";
import { authorized, errorResponse, parsePullRef } from "@/lib/server/http";

const SHA = /^[0-9a-f]{40}$/;

/** Tags that change when the pull request, its checks or its statuses do; see `fetchPullTags`. */
export async function GET(request: Request, ctx: RouteContext<"/api/pulls/[owner]/[repo]/[number]/tags">) {
  const ref = parsePullRef(await ctx.params);
  if (!ref) return errorResponse("Invalid pull request reference", 400);
  const params = new URL(request.url).searchParams;
  const head = params.get("head") ?? "";
  if (!SHA.test(head)) return errorResponse("Invalid head commit", 400);
  const tags = { pull: params.get("pull"), checks: params.get("checks"), status: params.get("status") };

  return authorized(request, async (token) =>
    Response.json(await fetchPullTags(token, ref, head, tags), { headers: { "Cache-Control": "no-store" } }),
  );
}
