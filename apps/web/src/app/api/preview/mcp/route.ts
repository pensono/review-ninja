import {
  isValidBuiltInTool,
  isValidEffort,
  isValidModelId,
  MAX_SYSTEM_PROMPT_LENGTH,
  type FxAnswer,
  type FxStreamEvent,
  type McpRequest,
} from "@/lib/mcp-preview";
import { pinnedSession } from "@/lib/server/cursor";
import { errorResponse, isSessionId, local } from "@/lib/server/http";
import { FxError, previewMcp } from "@/lib/server/mcp-preview";

function parseRequest(body: unknown): McpRequest | null {
  if (!body || typeof body !== "object") return null;
  const raw = body as Record<string, unknown>;
  const action = raw.action;
  if (action === "list") return { action: "list" };
  if (action === "models") return { action: "models" };
  if (action === "logout") {
    const authId = typeof raw.authId === "string" && raw.authId.length > 0 && raw.authId.length <= 128 ? raw.authId : undefined;
    const server = typeof raw.server === "string" && raw.server.length > 0 && raw.server.length <= 2048 ? raw.server : undefined;
    return authId || server ? { action: "logout", authId, server } : null;
  }
  if (typeof raw.server !== "string" || !raw.server) return null;
  const authId = typeof raw.authId === "string" && raw.authId.length > 0 && raw.authId.length <= 128
    ? raw.authId
    : undefined;
  if (raw.authId !== undefined && authId === undefined) return null;

  if (action === "inspect") return { action: "inspect", server: raw.server, authId };
  if (action === "login") return { action: "login", server: raw.server };
  if (action === "ask") {
    if (typeof raw.prompt !== "string" || !raw.prompt.trim() || raw.prompt.length > 8000) return null;
    let history: Extract<McpRequest, { action: "ask" }>["history"];
    if (Array.isArray(raw.history)) {
      history = raw.history.slice(-12).flatMap((item) => {
        if (!item || typeof item !== "object") return [];
        const h = item as Record<string, unknown>;
        if ((h.role !== "user" && h.role !== "assistant") || typeof h.text !== "string") return [];
        return [{ role: h.role, text: h.text.slice(0, 2000) }];
      });
    }
    const model = raw.model === undefined || raw.model === "" ? undefined : isValidModelId(raw.model) ? raw.model : null;
    if (model === null) return null;
    const effort = raw.effort === undefined || raw.effort === "" ? undefined : isValidEffort(raw.effort) ? raw.effort : null;
    if (effort === null) return null;
    let systemPrompt: string | undefined;
    if (raw.systemPrompt !== undefined && raw.systemPrompt !== null) {
      if (typeof raw.systemPrompt !== "string" || raw.systemPrompt.length > MAX_SYSTEM_PROMPT_LENGTH) return null;
      const trimmed = raw.systemPrompt.trim();
      if (trimmed) systemPrompt = trimmed;
    }
    let disabledBuiltInTools: string[] | undefined;
    if (raw.disabledBuiltInTools !== undefined && raw.disabledBuiltInTools !== null) {
      if (!Array.isArray(raw.disabledBuiltInTools) || raw.disabledBuiltInTools.length > 32) return null;
      const unique = new Set<string>();
      for (const item of raw.disabledBuiltInTools) {
        if (!isValidBuiltInTool(item)) return null;
        unique.add(item);
      }
      disabledBuiltInTools = [...unique];
    }
    return {
      action: "ask",
      server: raw.server,
      prompt: raw.prompt,
      authId,
      history,
      stream: raw.stream === true,
      model,
      effort,
      systemPrompt,
      disabledBuiltInTools,
    };
  }
  if (action === "auth") {
    if (raw.method === "bearer" && typeof raw.token === "string" && raw.token.trim().length > 0 && raw.token.length <= 8192) {
      return { action: "auth", server: raw.server, method: "bearer", token: raw.token };
    }
    if (
      raw.method === "header" &&
      typeof raw.headerName === "string" &&
      raw.headerName.trim().length > 0 &&
      raw.headerName.length <= 256 &&
      typeof raw.headerValue === "string" &&
      raw.headerValue.trim().length > 0 &&
      raw.headerValue.length <= 8192
    ) {
      return { action: "auth", server: raw.server, method: "header", headerName: raw.headerName, headerValue: raw.headerValue };
    }
    return null;
  }
  if (action === "oauth_start") {
    let oauth: Extract<McpRequest, { action: "oauth_start" }>["oauth"];
    if (raw.oauth !== undefined) {
      if (!raw.oauth || typeof raw.oauth !== "object") return null;
      const o = raw.oauth as Record<string, unknown>;
      const optStr = (v: unknown) => (typeof v === "string" && v.length <= 2048 ? v : undefined);
      oauth = {
        authorizationEndpoint: optStr(o.authorizationEndpoint),
        tokenEndpoint: optStr(o.tokenEndpoint),
        registrationEndpoint: optStr(o.registrationEndpoint),
        issuer: optStr(o.issuer),
        resource: optStr(o.resource),
      };
    }
    const clientId = typeof raw.clientId === "string" && raw.clientId.length <= 512 ? raw.clientId : undefined;
    const scopes = Array.isArray(raw.scopes) && raw.scopes.every((s) => typeof s === "string" && s.length <= 256)
      ? (raw.scopes as string[])
      : undefined;
    return { action: "oauth_start", server: raw.server, oauth, clientId, scopes };
  }
  if (action === "oauth_complete") {
    if (typeof raw.flowId !== "string" || !raw.flowId || raw.flowId.length > 128) return null;
    return { action: "oauth_complete", server: raw.server, flowId: raw.flowId };
  }
  return null;
}

export async function POST(request: Request) {
  return local(request, async () => {
    // Running a local agent must not be available through a hosted instance.
    const host = request.headers.get("host") ?? "";
    if (!/^(localhost|127\.0\.0\.1|\[::1\])(:\d+)?$/i.test(host)) {
      return errorResponse("Open Review Ninja on localhost to use fx.", 403);
    }
    const body = await request.json().catch(() => null);
    const sessionId = body && typeof body === "object" ? (body as Record<string, unknown>).sessionId : undefined;
    if (sessionId !== null && (typeof sessionId !== "string" || !isSessionId(sessionId))) {
      return errorResponse("Invalid MCP preview request.", 400);
    }
    const parsed = parseRequest(body);
    if (!parsed) return errorResponse("Invalid MCP preview request.", 400);

    const folder = sessionId ? pinnedSession(sessionId)?.folder : null;
    if (sessionId && !folder) return errorResponse("No local checkout for this session.", 404);

    if (parsed.action === "ask" && parsed.stream) {
      const abortController = new AbortController();
      const combinedSignal = AbortSignal.any([request.signal, abortController.signal]);
      const encoder = new TextEncoder();
      const stream = new ReadableStream<Uint8Array>({
        start(controller) {
          let closed = false;
          const emit = (ev: FxStreamEvent) => {
            if (closed) return;
            try {
              controller.enqueue(encoder.encode(`${JSON.stringify(ev)}\n`));
            } catch {
              closed = true;
              abortController.abort();
            }
          };
          const finish = () => {
            if (closed) return;
            closed = true;
            try { controller.close(); } catch { /* stream already closed */ }
          };
          void previewMcp(folder ?? null, parsed, combinedSignal, emit)
            .then((result) => {
              emit({ type: "done", answer: result as FxAnswer });
              finish();
            })
            .catch((error: unknown) => {
              if (!combinedSignal.aborted) {
                const message = error instanceof FxError
                  ? error.message
                  : error instanceof Error ? error.message : "Failed to run fx.";
                emit({ type: "error", error: message });
              }
              finish();
            });
        },
        cancel() {
          abortController.abort();
        },
      });
      return new Response(stream, {
        headers: {
          "Content-Type": "application/x-ndjson; charset=utf-8",
          "Cache-Control": "no-store",
          "X-Content-Type-Options": "nosniff",
        },
      });
    }

    try {
      return Response.json(await previewMcp(folder ?? null, parsed, request.signal));
    } catch (error) {
      if (error instanceof FxError) {
        if (error.attempts?.length || error.title) {
          return Response.json(
            {
              error: error.message,
              ...(error.title ? { errorTitle: error.title } : {}),
              ...(error.attempts?.length ? { attempts: error.attempts } : {}),
            },
            { status: 409 },
          );
        }
        return errorResponse(error.message, 409);
      }
      throw error;
    }
  });
}
