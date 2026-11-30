import { fetchDirectoryEntries } from "@/lib/github/pull";
import { authorized, errorResponse, parsePullRef } from "@/lib/server/http";

const SHA = /^[0-9a-f]{40}$/;

/** Lists direct files and subdirectories inside `path` at commit `sha`. */
export async function GET(
  request: Request,
  ctx: RouteContext<"/api/pulls/[owner]/[repo]/[number]/tree">,
) {
  const ref = parsePullRef(await ctx.params);
  if (!ref) return errorResponse("Invalid pull request reference", 400);

  const url = new URL(request.url);
  const path = url.searchParams.get("path") ?? "";
  const sha = url.searchParams.get("sha");
  if (!sha || !SHA.test(sha)) {
    return errorResponse("Expected a full commit `sha`", 400);
  }

  return authorized(request, async (token) => {
    const entries = await fetchDirectoryEntries(token, ref, path, sha);
    return Response.json(entries, {
      headers: { "Cache-Control": "private, max-age=31536000, immutable" },
    });
  });
}
