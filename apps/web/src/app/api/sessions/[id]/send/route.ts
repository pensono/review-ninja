import { CursorBridgeError, hasDesktopBridge, sendViaDesktopBridge } from "@/lib/server/cursor-bridge";
import { CursorApiError, sendToCloudAgent } from "@/lib/server/cursor-cloud";
import { errorResponse, isSessionId, local } from "@/lib/server/http";
import { getCursorKey } from "@/lib/server/session";

export async function POST(request: Request, context: { params: Promise<{ id: string }> }) {
  const { id } = await context.params;
  if (!isSessionId(id)) {
    return errorResponse("Invalid Grok Build session", 400);
  }
  return local(request, async () => {
    const body = (await request.json().catch(() => null)) as { text?: unknown } | null;
    const text = typeof body?.text === "string" ? body.text.trim() : "";
    if (!text) return errorResponse("Message cannot be empty", 400);

    try {
      if (id.startsWith("bc-")) {
        const resolved = await getCursorKey();
        if (resolved) {
          const delivery = await sendToCloudAgent({ id, text, apiKey: resolved.key });
          return Response.json({ delivery });
        }
        if (hasDesktopBridge()) {
          const delivery = await sendViaDesktopBridge({ threadId: id, text });
          return Response.json({ delivery });
        }
        return errorResponse("Add a Grok Build API key in Settings → Logins to send to Cloud Agents.", 400);
      }

      const delivery = await sendViaDesktopBridge({ threadId: id, text });
      return Response.json({ delivery });
    } catch (error) {
      if (error instanceof CursorApiError || error instanceof CursorBridgeError) {
        return errorResponse(error.message, error.status);
      }
      throw error;
    }
  });
}
