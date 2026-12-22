import { isFxProvider, isFxRuntimeMethod } from "@/lib/fx-runtime";
import { FxError } from "@/lib/server/fx-ask";
import {
  clearSavedFxApiKey,
  getFxRuntimeStatus,
  installEmbeddedFx,
  logoutFx,
  setFxProvider,
  setFxRuntimeMethod,
  setSavedFxApiKey,
} from "@/lib/server/fx-runtime";
import { authorized, errorResponse } from "@/lib/server/http";

export async function GET(request: Request) {
  return authorized(request, async () => Response.json(await getFxRuntimeStatus()));
}

export async function PATCH(request: Request) {
  return authorized(request, async () => {
    const body = (await request.json().catch(() => null)) as {
      method?: unknown;
      provider?: unknown;
    } | null;
    if (body?.method !== undefined) {
      if (!isFxRuntimeMethod(body.method)) {
        return errorResponse("Invalid fx runtime method", 400);
      }
      await setFxRuntimeMethod(body.method);
    }
    if (body?.provider !== undefined) {
      if (!isFxProvider(body.provider)) {
        return errorResponse("Invalid fx token provider", 400);
      }
      await setFxProvider(body.provider);
    }
    return Response.json(await getFxRuntimeStatus());
  });
}

export async function PUT(request: Request) {
  return authorized(request, async () => {
    const body = (await request.json().catch(() => null)) as {
      provider?: unknown;
      apiKey?: unknown;
    } | null;
    if (!isFxProvider(body?.provider)) {
      return errorResponse("Invalid fx token provider", 400);
    }
    const apiKey = typeof body?.apiKey === "string" ? body.apiKey.trim() : "";
    if (!apiKey) {
      return errorResponse("API key is required", 400);
    }
    try {
      await setSavedFxApiKey(body.provider, apiKey);
      return Response.json(await getFxRuntimeStatus());
    } catch (error) {
      return errorResponse(error instanceof FxError ? error.message : "Could not save API key", 400);
    }
  });
}

export async function POST(request: Request) {
  return authorized(request, async () => {
    try {
      await installEmbeddedFx();
      return Response.json(await getFxRuntimeStatus());
    } catch (error) {
      return errorResponse(
        error instanceof FxError ? error.message : "Could not download embedded fx",
        502,
      );
    }
  });
}

export async function DELETE(request: Request) {
  return authorized(request, async () => {
    const url = new URL(request.url);
    if (url.searchParams.get("scope") === "api-key") {
      await clearSavedFxApiKey();
    } else {
      await logoutFx();
    }
    return Response.json(await getFxRuntimeStatus());
  });
}
