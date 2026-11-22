import { runInNewContext } from "node:vm";

import { InvalidPattern, MAX_CONTEXT_LINES, searchFiles, type SearchQuery } from "@/lib/search";
import { loadArchive } from "@/lib/server/archive";
import { authorized, errorResponse, parsePullRef } from "@/lib/server/http";

const SHA = /^[0-9a-f]{40}$/;
const MAX_QUERY_LENGTH = 1000;
/** A regular expression can backtrack for ever; the search is stopped after this long. */
const TIME_LIMIT_MS = 10_000;

/**
 * Searches every file of the repository at the commit `sha` for `q`.
 *
 * Flags: `case`, `word` and `regex` are on when set to `1`. `context` is the
 * number of lines to include around each match.
 */
export async function GET(
  request: Request,
  ctx: RouteContext<"/api/pulls/[owner]/[repo]/[number]/search">,
) {
  const ref = parsePullRef(await ctx.params);
  if (!ref) return errorResponse("Invalid pull request reference", 400);

  const params = new URL(request.url).searchParams;
  const sha = params.get("sha");
  const text = params.get("q") ?? "";
  const context = Number(params.get("context") ?? 0);
  if (!sha || !SHA.test(sha)) return errorResponse("Expected a full commit `sha`", 400);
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

  return authorized(request, async (token) => {
    const files = await loadArchive(token, ref, sha);
    try {
      // Running inside a context lets the time limit interrupt a runaway regular expression.
      const results = runInNewContext(
        "search()",
        { search: () => searchFiles(files, query, { context }) },
        { timeout: TIME_LIMIT_MS },
      ) as ReturnType<typeof searchFiles>;
      return Response.json(results, {
        headers: { "Cache-Control": "private, max-age=31536000, immutable" },
      });
    } catch (error) {
      if (error instanceof InvalidPattern) return errorResponse(error.message, 400);
      if ((error as { code?: string }).code === "ERR_SCRIPT_EXECUTION_TIMEOUT") {
        return errorResponse("The search took too long. Try a simpler pattern.", 422);
      }
      throw error;
    }
  });
}
