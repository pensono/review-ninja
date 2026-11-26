import { pinnedSessions } from "@/lib/server/cursor";
import { local } from "@/lib/server/http";

/** The sessions pinned in Cursor, most recently updated first. */
export async function GET(request: Request) {
  return local(request, async () => Response.json(pinnedSessions()));
}
