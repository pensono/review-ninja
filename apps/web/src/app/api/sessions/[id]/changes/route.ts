import { pinnedSession } from "@/lib/server/cursor";
import { sessionChanges } from "@/lib/server/git";
import { errorResponse, isSessionId, local } from "@/lib/server/http";
import type { SessionShown } from "@/lib/sessions";

/**
 * A pinned session's changes: `preset=all` for its whole branch, `preset=uncommitted` for what is not committed,
 * `from` and `to` for a run of its commits, or `turnFrom` and `turnTo` for a run of Cursor turns.
 */
export async function GET(request: Request, ctx: RouteContext<"/api/sessions/[id]/changes">) {
  const { id } = await ctx.params;
  if (!isSessionId(id)) return errorResponse("Invalid session id", 400);
  const params = new URL(request.url).searchParams;
  const from = params.get("from");
  const to = params.get("to");
  const turnFrom = params.get("turnFrom");
  const turnTo = params.get("turnTo");
  const pushed = params.get("pushed");
  const shown: SessionShown =
    turnFrom && turnTo
      ? { turnFrom, turnTo }
      : from && to
        ? { from, to }
        : { preset: params.get("preset") === "all" ? "all" : "uncommitted" };
  return local(request, async () => {
    const session = pinnedSession(id);
    if (!session) return errorResponse("This session is not pinned in Grok Build", 404);
    if (!session.folder) return errorResponse("This session has no folder on this computer", 404);
    return Response.json(await sessionChanges(session.folder, shown, pushed, session.id), {
      headers: { "Cache-Control": "no-store" },
    });
  });
}
