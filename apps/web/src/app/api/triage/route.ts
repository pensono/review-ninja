import { fetchTriageList } from "@/lib/github/pull";
import { authorized } from "@/lib/server/http";
import { triageFromParams } from "@/lib/triage";

export async function GET(request: Request) {
  const list = triageFromParams(new URL(request.url).searchParams);
  return authorized(request, async (token) => Response.json(await fetchTriageList(token, list)));
}
