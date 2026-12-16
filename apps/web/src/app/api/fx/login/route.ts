import { isFxProvider } from "@/lib/fx-runtime";
import { FxError } from "@/lib/server/fx-acp";
import {
  cancelFxProviderLogin,
  pollFxProviderLogin,
  startFxProviderLogin,
  submitFxProviderLoginInput,
} from "@/lib/server/fx-runtime";
import { authorized, errorResponse } from "@/lib/server/http";

export async function POST(request: Request) {
  return authorized(request, async () => {
    const body = (await request.json().catch(() => null)) as { provider?: unknown } | null;
    if (!isFxProvider(body?.provider)) {
      return errorResponse("Invalid fx token provider", 400);
    }
    try {
      const started = await startFxProviderLogin(body.provider);
      return Response.json(started);
    } catch (error) {
      return errorResponse(
        error instanceof FxError ? error.message : "Could not start fx sign-in",
        400,
      );
    }
  });
}

export async function GET(request: Request) {
  return authorized(request, async () => {
    const id = new URL(request.url).searchParams.get("id")?.trim();
    if (!id) return errorResponse("Missing login id", 400);
    return Response.json(pollFxProviderLogin(id));
  });
}

export async function PATCH(request: Request) {
  return authorized(request, async () => {
    const body = (await request.json().catch(() => null)) as { id?: unknown; input?: unknown } | null;
    const id = typeof body?.id === "string" ? body.id.trim() : "";
    const input = typeof body?.input === "string" ? body.input.trim() : "";
    if (!id || !input) return errorResponse("Missing login id or input", 400);
    const ok = submitFxProviderLoginInput(id, input);
    if (!ok) return errorResponse("Sign-in session is no longer active", 404);
    return Response.json({ ok: true });
  });
}

export async function DELETE(request: Request) {
  return authorized(request, async () => {
    const id = new URL(request.url).searchParams.get("id")?.trim();
    if (id) cancelFxProviderLogin(id);
    return Response.json({ ok: true });
  });
}
