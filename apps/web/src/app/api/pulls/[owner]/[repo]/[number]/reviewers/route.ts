import { fetchReviewerCandidates, searchGitHubUsers } from "@/lib/github/actions";
import { authorized, errorResponse, parsePullRef } from "@/lib/server/http";

export async function GET(
  request: Request,
  ctx: RouteContext<"/api/pulls/[owner]/[repo]/[number]/reviewers">,
) {
  const ref = parsePullRef(await ctx.params);
  if (!ref) return errorResponse("Invalid pull request reference", 400);

  const params = new URL(request.url).searchParams;
  const globalQuery = params.get("global") === "1" ? (params.get("q") ?? "") : null;
  return authorized(request, async (token) => {
    const candidates =
      globalQuery !== null
        ? await searchGitHubUsers(token, globalQuery)
        : await fetchReviewerCandidates(token, ref);
    return Response.json(candidates);
  });
}
