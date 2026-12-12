import { pinnedSession } from "@/lib/server/cursor";
import { sessionChanges } from "@/lib/server/git";
import { errorResponse, isSessionId, local } from "@/lib/server/http";
import { sessionShownFromParams } from "@/lib/sessions";

/**
 * A pinned session's changes: `preset=all` for its whole branch, `preset=uncommitted` for what is not committed,
 * `preset=last-agent-turn` for the latest edits, `from` and `to` for a run of its commits,
 * or `turnFrom` and `turnTo` for a run of Cursor turns.
 */
export async function GET(request: Request, ctx: RouteContext<"/api/sessions/[id]/changes">) {
  const { id } = await ctx.params;
  if (!isSessionId(id)) return errorResponse("Invalid session id", 400);
  const params = new URL(request.url).searchParams;
  const pushed = params.get("pushed");
  const shown = sessionShownFromParams(params);
  return local(request, async () => {
    const session = pinnedSession(id);
    if (!session) return errorResponse("This session is not pinned in Grok Build", 404);
    if (!session.folder) return errorResponse("This session has no folder on this computer", 404);
    return Response.json(await sessionChanges(session.folder, shown, pushed, session.id), {
      headers: { "Cache-Control": "no-store" },
    });
  });
}
