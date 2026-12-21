import { fetchLabelSuggestions, fetchPeopleSuggestions, fetchRepoSuggestions } from "@/lib/github/suggestions";
import { isOrgScope, parsePeople, parseRepos } from "@/lib/priority";
import { authorized, errorResponse } from "@/lib/server/http";
import { isSuggestionKind } from "@/lib/suggestions";

export async function GET(request: Request, ctx: RouteContext<"/api/suggestions/[kind]">) {
  const { kind } = await ctx.params;
  if (!isSuggestionKind(kind)) return errorResponse("Unknown kind of suggestion", 404);
  const params = new URL(request.url).searchParams;
  const repos = parseRepos(params.get("repos") ?? "")
    .filter((entry) => !isOrgScope(entry))
    .slice(0, 5);
  const query = parsePeople(params.get("q") ?? "")[0] ?? "";
  return authorized(request, async (token) => {
    switch (kind) {
      case "repos":
        return Response.json(await fetchRepoSuggestions(token));
      case "people":
        return Response.json(await fetchPeopleSuggestions(token, query, repos));
      case "labels":
        return Response.json(await fetchLabelSuggestions(token, repos));
    }
  });
}
