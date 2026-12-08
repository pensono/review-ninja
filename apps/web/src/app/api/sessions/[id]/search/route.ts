import { InvalidPattern, MAX_CONTEXT_LINES, type SearchQuery } from "@/lib/search";
import { pinnedSession } from "@/lib/server/cursor";
import { searchCheckout } from "@/lib/server/git";
import { errorResponse, isSessionId, local } from "@/lib/server/http";

const MAX_QUERY_LENGTH = 1000;

/**
 * Searches tracked and untracked non-ignored files in a pinned local session's checkout.
 *
 * Flags: `case`, `word` and `regex` are on when set to `1`. `context` is the
 * number of lines to include around each match.
 */
export async function GET(request: Request, ctx: RouteContext<"/api/sessions/[id]/search">) {
  const { id } = await ctx.params;
  if (!isSessionId(id)) return errorResponse("Invalid session id", 400);

  const params = new URL(request.url).searchParams;
  const text = params.get("q") ?? "";
  const context = Number(params.get("context") ?? 0);
  if (text.length > MAX_QUERY_LENGTH) return errorResponse("The search text is too long", 400);
  if (!Number.isInteger(context) || context < 0 || context > MAX_CONTEXT_LINES) {
    return errorResponse(`Expected \`context\` between 0 and ${MAX_CONTEXT_LINES}`, 400);
  }
  const query: SearchQuery = {
    text,
    matchCase: params.get("case") === "1",
    wholeWord: params.get("word") === "1",
    regex: params.get("regex") === "1",
  };

  return local(request, async () => {
    const session = pinnedSession(id);
    if (!session?.folder) return errorResponse("This session is not pinned in Grok Build", 404);
    try {
      const results = await searchCheckout(session.folder, query, { context, signal: request.signal });
      return Response.json(results, { headers: { "Cache-Control": "no-store" } });
    } catch (error) {
      if (error instanceof InvalidPattern) return errorResponse(error.message, 400);
      throw error;
    }
  });
}
