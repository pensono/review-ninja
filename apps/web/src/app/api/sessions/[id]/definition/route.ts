import type { SymbolToken } from "@/lib/definition";
import { pinnedSession } from "@/lib/server/cursor";
import { findDefinitionsInCheckout } from "@/lib/server/git";
import { errorResponse, isSessionId, local } from "@/lib/server/http";

/**
 * Resolves Go-to-Definition candidates for a symbol or import path in a local session's checkout.
 */
export async function GET(request: Request, ctx: RouteContext<"/api/sessions/[id]/definition">) {
  const { id } = await ctx.params;
  if (!isSessionId(id)) return errorResponse("Invalid session id", 400);

  const params = new URL(request.url).searchParams;
  const symbol = params.get("symbol") ?? "";
  const currentPath = params.get("path") ?? "";
  const lineParam = params.get("line");
  const currentLine = lineParam ? Number(lineParam) : null;
  const qualifier = params.get("qualifier") ?? undefined;
  const isMemberAccess = params.get("member") === "1";
  const isImportPath = params.get("import") === "1";

  if (!symbol || symbol.length > 300) return errorResponse("Invalid symbol", 400);
  if (!currentPath || currentPath.length > 1000) return errorResponse("Invalid path", 400);
  if (currentLine !== null && (!Number.isInteger(currentLine) || currentLine < 1)) {
    return errorResponse("Invalid line", 400);
  }

  const token: SymbolToken = {
    name: symbol,
    range: [0, symbol.length],
    qualifier: qualifier || undefined,
    isMemberAccess,
    isImportPath,
  };

  return local(request, async () => {
    const session = pinnedSession(id);
    if (!session?.folder) return errorResponse("This session is not pinned in Grok Build", 404);
    const result = await findDefinitionsInCheckout(session.folder, {
      token,
      currentPath,
      currentLine,
      signal: request.signal,
    });
    return Response.json(result, { headers: { "Cache-Control": "no-store" } });
  });
}
