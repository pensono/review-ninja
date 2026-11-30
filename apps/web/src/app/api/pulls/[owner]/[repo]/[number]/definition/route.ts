import { findDefinitions, type SymbolToken } from "@/lib/definition";
import { loadArchive } from "@/lib/server/archive";
import { authorized, errorResponse, parsePullRef } from "@/lib/server/http";

const SHA = /^[0-9a-f]{40}$/;

/**
 * Resolves Go-to-Definition candidates for a symbol or import path at commit `sha`.
 */
export async function GET(
  request: Request,
  ctx: RouteContext<"/api/pulls/[owner]/[repo]/[number]/definition">,
) {
  const ref = parsePullRef(await ctx.params);
  if (!ref) return errorResponse("Invalid pull request reference", 400);

  const params = new URL(request.url).searchParams;
  const sha = params.get("sha");
  const symbol = params.get("symbol") ?? "";
  const currentPath = params.get("path") ?? "";
  const lineParam = params.get("line");
  const currentLine = lineParam ? Number(lineParam) : null;
  const qualifier = params.get("qualifier") ?? undefined;
  const isMemberAccess = params.get("member") === "1";
  const isImportPath = params.get("import") === "1";

  if (!sha || !SHA.test(sha)) return errorResponse("Expected a full commit `sha`", 400);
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

  return authorized(request, async (tokenAuth) => {
    const files = await loadArchive(tokenAuth, ref, sha);
    const result = findDefinitions(files, { token, currentPath, currentLine });
    return Response.json(result, {
      headers: { "Cache-Control": "private, max-age=31536000, immutable" },
    });
  });
}
