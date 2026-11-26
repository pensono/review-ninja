import { pinnedSessions } from "@/lib/server/cursor";
import { isCheckoutOf } from "@/lib/server/git";
import { errorResponse, local } from "@/lib/server/http";

const NAME = /^[A-Za-z0-9._-]+$/;

/**
 * The pinned session working on a pull request, if one is: its checkout has the pull request's head branch out,
 * with a remote for the repository the branch is in or the one it would merge into. `repos` lists those, as
 * "owner/repo" split by commas.
 */
export async function GET(request: Request) {
  const params = new URL(request.url).searchParams;
  const branch = params.get("branch") ?? "";
  const repos = (params.get("repos") ?? "").split(",").map((repo) => repo.toLowerCase());
  const valid = (repo: string) => repo.split("/").length === 2 && repo.split("/").every((part) => NAME.test(part));
  if (!branch || branch.startsWith("-") || !repos.every(valid)) return errorResponse("Invalid pull request", 400);
  return local(request, async () => {
    for (const session of pinnedSessions()) {
      if (session.folder && session.branch === branch && (await isCheckoutOf(session.folder, branch, repos))) {
        return Response.json({ id: session.id });
      }
    }
    return Response.json({ id: null });
  });
}
