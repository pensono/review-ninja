import type { StageRequest } from "@/lib/sessions";
import { pinnedSession } from "@/lib/server/cursor";
import { stageFiles } from "@/lib/server/git";
import { isSafePath } from "@/lib/server/git-parse";
import { errorResponse, isSessionId, local } from "@/lib/server/http";

/** Stages files of a pinned session, or takes them out of the index. */
export async function POST(request: Request, ctx: RouteContext<"/api/sessions/[id]/stage">) {
  const { id } = await ctx.params;
  if (!isSessionId(id)) return errorResponse("Invalid session id", 400);
  const body = (await request.json().catch(() => null)) as Partial<StageRequest> | null;
  const paths = body?.paths;
  if (
    !Array.isArray(paths) ||
    paths.length === 0 ||
    !paths.every((path) => typeof path === "string" && isSafePath(path)) ||
    typeof body?.staged !== "boolean"
  ) {
    return errorResponse("Expected `paths` inside the checkout and whether to stage them", 400);
  }
  const staged = body.staged;

  return local(request, async () => {
    const session = pinnedSession(id);
    if (!session?.folder) return errorResponse("This session is not pinned in Grok Build", 404);
    await stageFiles(session.folder, paths, staged);
    return Response.json({ ok: true });
  });
}
