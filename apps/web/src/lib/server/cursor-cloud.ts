import type { CursorChatDelivery } from "@/lib/cursor-chat";

const DEFAULT_BASE_URL = "https://api.cursor.com";

export class CursorApiError extends Error {
  readonly status: number;
  readonly code: string | null;

  constructor(status: number, code: string | null, message: string) {
    super(message);
    this.name = "CursorApiError";
    this.status = status;
    this.code = code;
  }
}

async function parseError(response: Response): Promise<{ code: string | null; message: string }> {
  const body = (await response.json().catch(() => null)) as
    | { error?: { code?: string; message?: string }; code?: string; message?: string }
    | null;
  const code = body?.error?.code ?? body?.code ?? null;
  const message = body?.error?.message ?? body?.message ?? `Grok Build returned HTTP ${response.status}`;
  return { code, message };
}

/**
 * Sends a follow-up message directly to a Cursor Cloud Agent (`bc-*`) via `POST /v1/agents/{id}/runs`.
 * If another run is currently active (`409 agent_busy`), automatically retries with `delivery: "steer"`.
 */
export async function sendToCloudAgent({
  id,
  text,
  apiKey,
  baseUrl = DEFAULT_BASE_URL,
  fetchImpl = fetch,
}: {
  id: string;
  text: string;
  apiKey: string;
  baseUrl?: string;
  fetchImpl?: typeof fetch;
}): Promise<CursorChatDelivery> {
  if (!id.startsWith("bc-")) {
    throw new CursorApiError(400, "invalid_session", "This session is not a Grok Build Cloud Agent.");
  }
  const trimmed = text.trim();
  if (!trimmed) {
    throw new CursorApiError(400, "validation_error", "Message cannot be empty.");
  }

  const endpoint = `${baseUrl.replace(/\/+$/, "")}/v1/agents/${encodeURIComponent(id)}/runs`;
  const post = (body: object) =>
    fetchImpl(endpoint, {
      method: "POST",
      headers: {
        Authorization: `Bearer ${apiKey}`,
        "Content-Type": "application/json",
        Accept: "application/json",
      },
      body: JSON.stringify(body),
    });

  const first = await post({ prompt: { text: trimmed } });
  if (first.ok) return "started";

  const firstError = await parseError(first);
  if (first.status === 409 && firstError.code === "agent_busy") {
    const steered = await post({ prompt: { text: trimmed }, delivery: "steer" });
    if (steered.ok) {
      const payload = (await steered.json().catch(() => null)) as { delivery?: string } | null;
      return payload?.delivery === "queued" ? "queued" : "steered";
    }
    const steerError = await parseError(steered);
    throw new CursorApiError(steered.status, steerError.code, steerError.message);
  }

  throw new CursorApiError(first.status, firstError.code, firstError.message);
}
