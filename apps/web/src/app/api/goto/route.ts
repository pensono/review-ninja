import { REPO_NAME } from "@/lib/github/goto";
import { searchGoto } from "@/lib/github/pull";
import { authorized, errorResponse } from "@/lib/server/http";

const MAX_REPOS = 40;

/**
 * Pull requests matching `q`, a number or a few words, in the `repo` repositories. Those in `current`, the
 * repository of the open pull request, come first.
 */
export async function GET(request: Request) {
  const params = new URL(request.url).searchParams;
  const text = params.get("q") ?? "";
  const repos = params.getAll("repo");
  const current = params.get("current");
  if (repos.length > MAX_REPOS || ![...repos, ...(current ? [current] : [])].every((repo) => REPO_NAME.test(repo))) {
    return errorResponse("Invalid repositories", 400);
  }
  return authorized(request, async (token) => Response.json(await searchGoto(token, text, repos, current)));
}
