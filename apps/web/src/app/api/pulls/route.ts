import { fetchSummaries } from "@/lib/github/pull";
import { authorized } from "@/lib/server/http";

/** Pull request summaries by node id: `?id=PR_a&id=PR_b`. */
export async function GET(request: Request) {
  const ids = new URL(request.url).searchParams.getAll("id");
  return authorized(request, async (token) => Response.json(await fetchSummaries(token, ids)));
}
