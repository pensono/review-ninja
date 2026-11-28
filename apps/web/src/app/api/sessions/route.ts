import { pinnedSessions } from "@/lib/server/cursor";
import { hasDesktopBridge } from "@/lib/server/cursor-bridge";
import { local } from "@/lib/server/http";

/** The sessions pinned in Cursor, most recently updated first. */
export async function GET(request: Request) {
  return local(request, async () => {
    const bridge = hasDesktopBridge();
    const sessions = pinnedSessions().map((session) => ({
      ...session,
      canSend: session.id.startsWith("bc-") || bridge,
    }));
    return Response.json(sessions);
  });
}
