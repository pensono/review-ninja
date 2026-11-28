import { authorized, errorResponse } from "@/lib/server/http";
import { clearCursorKey, getCursorKey, setCursorKey } from "@/lib/server/session";

export async function GET(request: Request) {
  return authorized(request, async () => {
    const resolved = await getCursorKey();
    return Response.json({ configured: resolved !== null, source: resolved?.source ?? null });
  });
}

export async function PUT(request: Request) {
  return authorized(request, async () => {
    const body = (await request.json().catch(() => null)) as { key?: unknown } | null;
    const key = typeof body?.key === "string" ? body.key.trim() : "";
    if (!key) return errorResponse("Cursor API key is required", 400);
    await setCursorKey(key);
    return Response.json({ configured: true, source: "cookie" });
  });
}

export async function DELETE(request: Request) {
  return authorized(request, async () => {
    await clearCursorKey();
    const resolved = await getCursorKey();
    return Response.json({ configured: resolved !== null, source: resolved?.source ?? null });
  });
}
