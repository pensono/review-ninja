import { parseAction, performAction } from "@/lib/github/actions";
import { authorized, errorResponse, parsePullRef } from "@/lib/server/http";

export async function POST(
  request: Request,
  ctx: RouteContext<"/api/pulls/[owner]/[repo]/[number]/actions">,
) {
  const ref = parsePullRef(await ctx.params);
  if (!ref) return errorResponse("Invalid pull request reference", 400);

  const action = parseAction(await request.json().catch(() => null));
  if (!action) return errorResponse("Malformed action", 400);

  return authorized(request, async (token) => {
    await performAction(token, ref, action);
    return Response.json({ ok: true });
  });
}
