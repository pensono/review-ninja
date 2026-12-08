import { authorized, errorResponse } from "@/lib/server/http";
import {
  clearCursorKey,
  detectCursorLogins,
  getCursorKey,
  getCursorLoginMethod,
  isCursorLoginMethod,
  setCursorKey,
  setCursorLoginMethod,
} from "@/lib/server/session";

async function statusPayload() {
  const [resolved, method, detected] = await Promise.all([
    getCursorKey(),
    getCursorLoginMethod(),
    detectCursorLogins(),
  ]);
  return {
    configured: resolved !== null,
    source: resolved?.source ?? null,
    method,
    detected,
  };
}

export async function GET(request: Request) {
  return authorized(request, async () => Response.json(await statusPayload()));
}

export async function PUT(request: Request) {
  return authorized(request, async () => {
    const body = (await request.json().catch(() => null)) as { key?: unknown } | null;
    const key = typeof body?.key === "string" ? body.key.trim() : "";
    if (!key) return errorResponse("Grok Build API key is required", 400);
    await setCursorKey(key);
    if ((await getCursorLoginMethod()) === "env") {
      await setCursorLoginMethod("key");
    }
    return Response.json(await statusPayload());
  });
}

export async function PATCH(request: Request) {
  return authorized(request, async () => {
    const body = (await request.json().catch(() => null)) as { method?: unknown } | null;
    if (!isCursorLoginMethod(body?.method)) {
      return errorResponse("Invalid Grok Build login method", 400);
    }
    await setCursorLoginMethod(body.method);
    return Response.json(await statusPayload());
  });
}

export async function DELETE(request: Request) {
  return authorized(request, async () => {
    await clearCursorKey();
    return Response.json(await statusPayload());
  });
}
