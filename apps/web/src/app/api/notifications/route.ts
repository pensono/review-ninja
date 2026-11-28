import { fetchNotificationsTag } from "@/lib/github/watch";
import { authorized } from "@/lib/server/http";

/** A tag that changes with each new notification, and how long GitHub asks to wait before asking again. */
export async function GET(request: Request) {
  const etag = new URL(request.url).searchParams.get("etag");
  return authorized(request, async (token) => {
    const { etag: next, pollInterval } = await fetchNotificationsTag(token, etag);
    return Response.json({ etag: next, pollInterval }, { headers: { "Cache-Control": "no-store" } });
  });
}
