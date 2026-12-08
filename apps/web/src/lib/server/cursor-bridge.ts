import fs from "node:fs";
import http from "node:http";
import os from "node:os";
import path from "node:path";

import type { CursorChatDelivery } from "@/lib/cursor-chat";

/** Maximum UTF-8 byte length accepted by Cursor's Desktop Bridge (`256 KiB`). */
export const CURSOR_BRIDGE_MAX_TEXT_BYTES = 256 * 1024;

export interface DesktopBridgeEndpoint {
  protocolVersion: number;
  pid: number;
  socketPath: string;
  token: string;
  appName?: string;
  appVersion?: string;
  userDataDir?: string;
  createdAt?: number;
}

export class CursorBridgeError extends Error {
  constructor(
    readonly status: number,
    readonly code: string,
    message: string,
  ) {
    super(message);
    this.name = "CursorBridgeError";
  }
}

export function defaultBridgeDir(
  env: NodeJS.ProcessEnv = process.env,
  home: string = os.homedir(),
): string {
  const override = env.CURSOR_DESKTOP_BRIDGE_DIR;
  if (override && override.trim()) return override;
  return path.join(home, ".cursor", "desktop-bridge");
}

function defaultProcessAlive(pid: number): boolean {
  try {
    process.kill(pid, 0);
    return true;
  } catch (error) {
    return (error as NodeJS.ErrnoException)?.code === "EPERM";
  }
}

/** Lists live Cursor Desktop Bridge endpoints, newest first, skipping stale PIDs or missing sockets. */
export function discoverDesktopBridges(
  dir: string = defaultBridgeDir(),
  isProcessAlive: (pid: number) => boolean = defaultProcessAlive,
): DesktopBridgeEndpoint[] {
  let entries: string[];
  try {
    entries = fs.readdirSync(dir);
  } catch {
    return [];
  }

  const found: DesktopBridgeEndpoint[] = [];
  for (const name of entries) {
    if (!name.endsWith(".json") || name.endsWith(".tmp")) continue;
    try {
      const raw = fs.readFileSync(path.join(dir, name), "utf8");
      const parsed = JSON.parse(raw) as Partial<DesktopBridgeEndpoint>;
      if (
        parsed.protocolVersion !== 1 ||
        typeof parsed.pid !== "number" ||
        !Number.isInteger(parsed.pid) ||
        parsed.pid <= 0 ||
        typeof parsed.socketPath !== "string" ||
        !parsed.socketPath ||
        typeof parsed.token !== "string" ||
        !parsed.token
      ) {
        continue;
      }
      if (!isProcessAlive(parsed.pid) || !fs.existsSync(parsed.socketPath)) continue;
      found.push(parsed as DesktopBridgeEndpoint);
    } catch {
      continue;
    }
  }

  found.sort((a, b) => (b.createdAt ?? 0) - (a.createdAt ?? 0));
  return found;
}

export function hasDesktopBridge(
  dir: string = defaultBridgeDir(),
  isProcessAlive: (pid: number) => boolean = defaultProcessAlive,
): boolean {
  return discoverDesktopBridges(dir, isProcessAlive).length > 0;
}

interface BridgeResponseBody {
  status?: string;
  reason?: string;
  message?: string;
  error?: string;
}

function postOverSocket(
  endpoint: DesktopBridgeEndpoint,
  payload: string,
  timeoutMs: number,
): Promise<{ status: number; body: BridgeResponseBody }> {
  return new Promise((resolve, reject) => {
    const req = http.request(
      {
        socketPath: endpoint.socketPath,
        path: "/",
        method: "POST",
        headers: {
          Authorization: `Bearer ${endpoint.token}`,
          "Content-Type": "application/json",
          "Content-Length": Buffer.byteLength(payload, "utf8"),
          Connection: "close",
        },
        timeout: timeoutMs,
      },
      (res) => {
        const chunks: Buffer[] = [];
        res.on("data", (chunk: Buffer) => chunks.push(chunk));
        res.on("end", () => {
          const text = Buffer.concat(chunks).toString("utf8");
          let body: BridgeResponseBody = {};
          try {
            body = (JSON.parse(text) as BridgeResponseBody) ?? {};
          } catch {
            body = { message: text.trim() || undefined };
          }
          resolve({ status: res.statusCode ?? 0, body });
        });
      },
    );
    req.on("timeout", () => {
      req.destroy(new CursorBridgeError(504, "timeout", "Timed out waiting for Grok Build Desktop."));
    });
    req.on("error", (err) => {
      if (err instanceof CursorBridgeError) {
        reject(err);
      } else {
        reject(new CursorBridgeError(502, "connection_error", `Could not reach Grok Build Desktop: ${err.message}`));
      }
    });
    req.write(payload);
    req.end();
  });
}

export interface SendViaDesktopBridgeOptions {
  threadId: string;
  text: string;
  dir?: string;
  isProcessAlive?: (pid: number) => boolean;
  timeoutMs?: number;
}

/**
 * Sends `text` directly into an existing Cursor Desktop chat (`threadId`) via the Desktop Bridge.
 * Tries each live Cursor Desktop instance (newest first) when one reports `unknown-thread`.
 */
export async function sendViaDesktopBridge({
  threadId,
  text,
  dir = defaultBridgeDir(),
  isProcessAlive = defaultProcessAlive,
  timeoutMs = 15_000,
}: SendViaDesktopBridgeOptions): Promise<CursorChatDelivery> {
  const trimmed = text.trim();
  if (!trimmed) {
    throw new CursorBridgeError(400, "validation_error", "Message cannot be empty.");
  }
  if (Buffer.byteLength(trimmed, "utf8") > CURSOR_BRIDGE_MAX_TEXT_BYTES) {
    throw new CursorBridgeError(413, "request_too_large", "Message exceeds Grok Build's 256 KB limit.");
  }

  const endpoints = discoverDesktopBridges(dir, isProcessAlive);
  if (endpoints.length === 0) {
    throw new CursorBridgeError(
      503,
      "bridge_unavailable",
      "Grok Build Desktop Bridge isn't running. Enable it in Grok Build Beta settings to send to local chats.",
    );
  }

  const payload = JSON.stringify({ type: "sendMessage", threadId, text: trimmed });
  let lastError: CursorBridgeError | null = null;

  for (const endpoint of endpoints) {
    let response: { status: number; body: BridgeResponseBody };
    try {
      response = await postOverSocket(endpoint, payload, timeoutMs);
    } catch (err) {
      lastError =
        err instanceof CursorBridgeError
          ? err
          : new CursorBridgeError(502, "connection_error", "Could not reach Grok Build Desktop.");
      continue;
    }

    if (response.status >= 200 && response.status < 300) {
      switch (response.body.status) {
        case "submitted":
          return "started";
        case "queued":
          return "queued";
        case "unknown-thread":
          lastError = new CursorBridgeError(
            404,
            "unknown_thread",
            "That chat isn't open in Grok Build Desktop. Open it in Grok Build and try again.",
          );
          continue;
        case "not-sendable":
          throw new CursorBridgeError(
            409,
            "not_sendable",
            response.body.reason?.trim() || "Grok Build can't accept a message in this chat right now.",
          );
        case "timeout":
          throw new CursorBridgeError(504, "timeout", "Timed out waiting for Grok Build Desktop to accept the message.");
        default:
          throw new CursorBridgeError(
            502,
            response.body.status || "error",
            response.body.message?.trim() || "Grok Build Desktop rejected the message.",
          );
      }
    }

    throw new CursorBridgeError(
      response.status || 502,
      "http_error",
      response.body.error?.trim() ||
        response.body.message?.trim() ||
        `Grok Build Desktop returned HTTP ${response.status}.`,
    );
  }

  throw (
    lastError ??
    new CursorBridgeError(
      503,
      "bridge_unavailable",
      "Grok Build Desktop Bridge isn't running. Enable it in Grok Build Beta settings to send to local chats.",
    )
  );
}
