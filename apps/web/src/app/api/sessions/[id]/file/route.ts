import type { FileSide } from "@/lib/sessions";
import { pinnedSession } from "@/lib/server/cursor";
import { fileText } from "@/lib/server/git";
import { isSafePath } from "@/lib/server/git-parse";
import { errorResponse, isSessionId, local } from "@/lib/server/http";

const OID = /^[0-9a-f]{40}$/;
const CHECKPOINT_ID = /^[0-9a-fA-F-]{8,64}$/;

/** A file of a pinned session: `side` is `worktree`, `index`, a full commit id, or `checkpoint:<id>`. */
export async function GET(request: Request, ctx: RouteContext<"/api/sessions/[id]/file">) {
  const { id } = await ctx.params;
  const params = new URL(request.url).searchParams;
  const path = params.get("path") ?? "";
  const sideParam = params.get("side") ?? "";
  if (!isSessionId(id) || !isSafePath(path)) return errorResponse("Invalid session or path", 400);
  let side: FileSide;
  if (sideParam === "worktree" || sideParam === "index") side = sideParam;
  else if (OID.test(sideParam)) side = { oid: sideParam };
  else if (sideParam.startsWith("checkpoint:") && CHECKPOINT_ID.test(sideParam.slice("checkpoint:".length))) {
    side = { checkpoint: sideParam.slice("checkpoint:".length) };
  } else return errorResponse("Expected `side` to be worktree, index, a full commit id, or a checkpoint", 400);

  return local(request, async () => {
    const session = pinnedSession(id);
    if (!session?.folder) return errorResponse("This session is not pinned in Grok Build", 404);
    const cache = typeof side === "object" ? "private, max-age=31536000, immutable" : "no-store";
    return Response.json(await fileText(session.folder, path, side, session.id), {
      headers: { "Cache-Control": cache },
    });
  });
}
