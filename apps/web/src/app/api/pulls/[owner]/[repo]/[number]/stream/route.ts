import { getEventSubscriptionPool } from "@/lib/server/event-subscriptions";
import { authorized, errorResponse, parsePullRef } from "@/lib/server/http";

export const dynamic = "force-dynamic";
export const runtime = "nodejs";

const KEEPALIVE_MS = 20_000;

/**
 * Streams GitHub Event Streams change notifications for a pull request over SSE, backed by the server's
 * `EventSubscriptionPool` hygiene abstraction.
 *
 * When the browser closes or switches pull requests, `request.signal` aborts, which closes the upstream GitHub SSE
 * stream BEFORE releasing the subscription lease back to the bounded pool.
 */
export async function GET(request: Request, ctx: RouteContext<"/api/pulls/[owner]/[repo]/[number]/stream">) {
  const ref = parsePullRef(await ctx.params);
  if (!ref) return errorResponse("Invalid pull request reference", 400);

  return authorized(request, async (token) => {
    const pool = getEventSubscriptionPool(token);
    const encoder = new TextEncoder();
    const controller = new AbortController();

    const onRequestAbort = () => controller.abort();
    if (request.signal.aborted) {
      controller.abort();
    } else {
      request.signal.addEventListener("abort", onRequestAbort, { once: true });
    }

    const stream = new ReadableStream<Uint8Array>({
      start(streamController) {
        let closed = false;
        const safeEnqueue = (chunk: string) => {
          if (closed) return;
          try {
            streamController.enqueue(encoder.encode(chunk));
          } catch {
            closed = true;
            controller.abort();
          }
        };
        const safeClose = () => {
          if (closed) return;
          closed = true;
          clearInterval(keepalive);
          request.signal.removeEventListener("abort", onRequestAbort);
          try {
            streamController.close();
          } catch {
            // Already closed.
          }
        };

        const keepalive = setInterval(() => {
          safeEnqueue(": keepalive\n\n");
        }, KEEPALIVE_MS);
        keepalive.unref?.();

        void pool
          .watch(ref, controller.signal, (update) => {
            if (update.kind === "connected") {
              safeEnqueue("event: connected\ndata: {}\n\n");
            } else if (update.kind === "event") {
              safeEnqueue(`event: change\ndata: ${JSON.stringify(update.event)}\n\n`);
            } else if (update.kind === "disconnected") {
              safeEnqueue("event: disconnected\ndata: {}\n\n");
            } else if (update.kind === "unavailable") {
              safeEnqueue("event: unavailable\ndata: {}\n\n");
              safeClose();
            } else if (update.kind === "authFailed") {
              safeEnqueue(`event: auth_failed\ndata: ${JSON.stringify({ status: update.error.status })}\n\n`);
              safeClose();
            }
          })
          .finally(() => {
            safeClose();
          });
      },
      cancel() {
        controller.abort();
      },
    });

    return new Response(stream, {
      headers: {
        "Content-Type": "text/event-stream; charset=utf-8",
        "Cache-Control": "no-cache, no-transform",
        Connection: "keep-alive",
        "X-Accel-Buffering": "no",
      },
    });
  });
}
