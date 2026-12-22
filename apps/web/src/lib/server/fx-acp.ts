import "server-only";

import { spawn } from "node:child_process";
import { createInterface } from "node:readline";

import type { FxAnswer, FxDebugEvent, FxStreamEvent, FxToolCall, FxToolOutputItem, FxUsage } from "@/lib/mcp-preview";

export class FxError extends Error {}

function prettyValue(value: unknown): string | undefined {
  if (value === undefined || value === null) return undefined;
  if (typeof value === "string") {
    if (!value.length) return undefined;
    const trimmed = value.trim();
    if ((trimmed.startsWith("{") && trimmed.endsWith("}")) || (trimmed.startsWith("[") && trimmed.endsWith("]"))) {
      try {
        return JSON.stringify(JSON.parse(trimmed), null, 2);
      } catch {
        return value;
      }
    }
    return value;
  }
  try {
    return JSON.stringify(value, null, 2);
  } catch {
    return String(value);
  }
}

function parseContentArray(items: unknown): FxToolOutputItem[] | undefined {
  if (!Array.isArray(items) || items.length === 0) return undefined;
  const out: FxToolOutputItem[] = [];
  for (const item of items) {
    if (item && typeof item === "object") {
      const obj = item as Record<string, unknown>;
      const inner = obj.content && typeof obj.content === "object" && !Array.isArray(obj.content)
        ? (obj.content as Record<string, unknown>)
        : obj;
      const type = typeof inner.type === "string" ? inner.type : typeof obj.type === "string" ? obj.type : "item";
      const mimeType = typeof inner.mimeType === "string" ? inner.mimeType : typeof obj.mimeType === "string" ? obj.mimeType : undefined;
      const resource = inner.resource && typeof inner.resource === "object" ? (inner.resource as Record<string, unknown>) : null;
      const uri = typeof resource?.uri === "string" ? resource.uri : typeof inner.uri === "string" ? inner.uri : undefined;
      let text: string | undefined;
      if (typeof inner.text === "string") text = prettyValue(inner.text) ?? inner.text;
      else if (resource && typeof resource.text === "string") text = prettyValue(resource.text) ?? resource.text;
      else if (typeof obj.text === "string") text = prettyValue(obj.text) ?? obj.text;
      else text = prettyValue(inner) ?? prettyValue(obj);
      if (text !== undefined) {
        const entry: FxToolOutputItem = { type, text };
        if (mimeType) entry.mimeType = mimeType;
        if (uri) entry.uri = uri;
        out.push(entry);
      }
    } else if (typeof item === "string" && item.length > 0) {
      out.push({ type: "text", text: prettyValue(item) ?? item });
    }
  }
  return out.length > 0 ? out : undefined;
}

function extractMcpResultObject(obj: Record<string, unknown>): { output?: string; outputItems?: FxToolOutputItem[] } | null {
  const items: FxToolOutputItem[] = [];
  if (obj.structuredContent !== undefined && obj.structuredContent !== null) {
    const formatted = prettyValue(obj.structuredContent);
    if (formatted) items.push({ type: "structuredContent", text: formatted });
  }
  const contentItems = parseContentArray(obj.content);
  if (contentItems) items.push(...contentItems);
  if (items.length > 0) {
    return {
      output: items.map((i) => i.text).join("\n\n"),
      outputItems: items,
    };
  }
  return null;
}

const WRAPPER_META_KEYS = new Set([
  "server", "tool", "name", "status", "ok", "isError", "is_error",
  "durationMs", "duration_ms", "elapsedMs", "elapsed_ms",
]);

function extractWrapperMeta(value: unknown): { server?: string; tool?: string } {
  if (!value || typeof value !== "object" || Array.isArray(value)) return {};
  const obj = value as Record<string, unknown>;
  return {
    server: typeof obj.server === "string" && obj.server ? obj.server : undefined,
    tool: typeof obj.tool === "string" && obj.tool ? obj.tool : undefined,
  };
}

function scanJsonStringAt(src: string, startQuoteIdx: number): { value: string; closed: boolean; nextIdx: number } {
  let out = "";
  let i = startQuoteIdx + 1;
  while (i < src.length) {
    const ch = src[i];
    if (ch === "\"") return { value: out, closed: true, nextIdx: i + 1 };
    if (ch === "\\") {
      if (i + 1 >= src.length) break;
      const esc = src[i + 1];
      if (esc === "n") { out += "\n"; i += 2; }
      else if (esc === "r") { out += "\r"; i += 2; }
      else if (esc === "t") { out += "\t"; i += 2; }
      else if (esc === "\"" || esc === "\\" || esc === "/") { out += esc; i += 2; }
      else if (esc === "u" && i + 5 < src.length) {
        const hex = src.slice(i + 2, i + 6);
        const code = Number.parseInt(hex, 16);
        out += Number.isNaN(code) ? src.slice(i, i + 6) : String.fromCharCode(code);
        i += 6;
      } else {
        out += esc;
        i += 2;
      }
    } else {
      out += ch;
      i += 1;
    }
  }
  return { value: out, closed: false, nextIdx: src.length };
}

function parseTruncatedMcpEnvelope(raw: string): { server?: string; tool?: string; output?: string; outputItems?: FxToolOutputItem[]; truncated?: boolean } | null {
  const trimmed = raw.trim();
  if (!/^\{[\s]*"(server|tool)"\s*:/.test(trimmed)) return null;
  const serverMatch = /"server"\s*:\s*"([^"]*)"/.exec(trimmed);
  const toolMatch = /"tool"\s*:\s*"([^"]*)"/.exec(trimmed);
  const items: FxToolOutputItem[] = [];
  let anyTruncated = false;
  const textRegex = /"text"\s*:\s*"/g;
  let m: RegExpExecArray | null;
  while ((m = textRegex.exec(trimmed)) !== null) {
    const quotePos = m.index + m[0].length - 1;
    const scanned = scanJsonStringAt(trimmed, quotePos);
    if (!scanned.closed) anyTruncated = true;
    const val = scanned.closed ? (prettyValue(scanned.value) ?? scanned.value) : `${scanned.value}…`;
    items.push({ type: "text", text: val });
    textRegex.lastIndex = scanned.nextIdx;
  }
  if (items.length === 0) return null;
  return {
    server: serverMatch?.[1] || undefined,
    tool: toolMatch?.[1] || undefined,
    output: items.map((i) => i.text).join("\n\n"),
    outputItems: items,
    truncated: anyTruncated,
  };
}

function unwrapOutputValue(
  value: unknown,
  depth = 0,
): { server?: string; tool?: string; output?: string; outputItems?: FxToolOutputItem[]; truncated?: boolean } {
  if (value === undefined || value === null || depth > 5) return {};
  if (typeof value === "string") {
    const trimmed = value.trim();
    if (!trimmed) return {};
    if ((trimmed.startsWith("{") && trimmed.endsWith("}")) || (trimmed.startsWith("[") && trimmed.endsWith("]"))) {
      try {
        const parsed: unknown = JSON.parse(trimmed);
        if (parsed && typeof parsed === "object") {
          return unwrapOutputValue(parsed, depth + 1);
        }
      } catch {
        // Fall through to truncated check / raw string.
      }
    }
    const partial = parseTruncatedMcpEnvelope(trimmed);
    if (partial) return partial;
    return { output: prettyValue(value) };
  }
  if (Array.isArray(value)) {
    const items = parseContentArray(value);
    if (!items) return { output: prettyValue(value) };
    if (items.length === 1 && items[0].type === "text") {
      const inner = items[0].text.trim();
      if (inner.startsWith("{") && /"(server|tool|result|content)"\s*:/.test(inner)) {
        const unwrapped = unwrapOutputValue(inner, depth + 1);
        if (unwrapped.output || unwrapped.outputItems) return unwrapped;
      }
    }
    return { output: items.map((i) => i.text).join("\n\n"), outputItems: items };
  }
  if (typeof value === "object") {
    const obj = value as Record<string, unknown>;
    const meta = extractWrapperMeta(obj);
    const isEnvelope = "server" in obj || "tool" in obj;
    if (isEnvelope) {
      const directPayload =
        obj.result ?? obj.output ?? obj.text ?? obj.data ?? obj.response ?? obj.body;
      if (directPayload !== undefined && directPayload !== null) {
        const nested = unwrapOutputValue(directPayload, depth + 1);
        return {
          server: meta.server ?? nested.server,
          tool: meta.tool ?? nested.tool,
          output: nested.output,
          outputItems: nested.outputItems,
        };
      }
      const fromEnvelope = extractMcpResultObject(obj);
      if (fromEnvelope) return { ...meta, ...fromEnvelope };
      const remainder: Record<string, unknown> = {};
      for (const [k, v] of Object.entries(obj)) {
        if (!WRAPPER_META_KEYS.has(k)) remainder[k] = v;
      }
      if (Object.keys(remainder).length > 0) return { ...meta, output: prettyValue(remainder) };
      return meta;
    }
    const mcpResult = extractMcpResultObject(obj);
    if (mcpResult && Object.keys(obj).every((k) => k === "content" || k === "structuredContent" || WRAPPER_META_KEYS.has(k))) {
      return mcpResult;
    }
    return { output: prettyValue(obj) };
  }
  return { output: prettyValue(value) };
}

function extractInput(update: Record<string, unknown>): { input?: string; server?: string; tool?: string } {
  let raw: unknown = update.rawInput ?? update.input ?? update.arguments;
  if (typeof raw === "string") {
    const trimmed = raw.trim();
    if (trimmed.startsWith("{") && trimmed.endsWith("}")) {
      try { raw = JSON.parse(trimmed); } catch { /* keep string */ }
    }
  }
  if (raw && typeof raw === "object" && !Array.isArray(raw)) {
    const obj = raw as Record<string, unknown>;
    const meta = extractWrapperMeta(obj);
    if ("server" in obj || "tool" in obj) {
      const inner = obj.arguments ?? obj.args ?? obj.input ?? obj.params;
      if (inner !== undefined && inner !== null) return { ...meta, input: prettyValue(inner) };
    }
    return { ...meta, input: prettyValue(raw) };
  }
  return { input: prettyValue(raw) };
}

function extractOutputDetails(update: Record<string, unknown>): { server?: string; tool?: string; output?: string; outputItems?: FxToolOutputItem[]; truncated?: boolean } {
  const candidates = [
    update.rawOutput,
    update.raw_output,
    update.output,
    update.result,
    update.response,
    update.toolOutput,
    update.data,
    update.content,
  ]
    .filter((v) => v !== undefined && v !== null)
    .map((v) => unwrapOutputValue(v));
  let server: string | undefined;
  let tool: string | undefined;
  let best: { server?: string; tool?: string; output?: string; outputItems?: FxToolOutputItem[]; truncated?: boolean } = {};
  for (const c of candidates) {
    if (!server && c.server) server = c.server;
    if (!tool && c.tool) tool = c.tool;
    const cLen = c.output?.length ?? 0;
    const bestLen = best.output?.length ?? 0;
    const cHasData = cLen > 0 || (c.outputItems?.length ?? 0) > 0;
    const bestHasData = bestLen > 0 || (best.outputItems?.length ?? 0) > 0;
    if (!cHasData) continue;
    // Prefer complete (non-truncated) payloads over truncated ones; otherwise pick the longest output.
    if (
      !bestHasData
      || (best.truncated && !c.truncated)
      || (Boolean(best.truncated) === Boolean(c.truncated) && cLen > bestLen)
    ) {
      best = c;
    }
  }
  return {
    server: best.server ?? server,
    tool: best.tool ?? tool,
    output: best.output,
    outputItems: best.outputItems,
    truncated: best.truncated,
  };
}

function parseUsage(raw: unknown): FxUsage | undefined {
  if (!raw || typeof raw !== "object") return undefined;
  const u = raw as Record<string, unknown>;
  const num = (a: unknown, b: unknown) => (typeof a === "number" ? a : typeof b === "number" ? b : undefined);
  const usage: FxUsage = {
    inputTokens: num(u.inputTokens, u.input_tokens),
    outputTokens: num(u.outputTokens, u.output_tokens),
    cacheReadTokens: num(u.cacheReadTokens, u.cache_read_tokens),
    cacheWriteTokens: num(u.cacheWriteTokens, u.cache_write_tokens),
  };
  return Object.values(usage).some((v) => v !== undefined) ? usage : undefined;
}

/** ACP accepts a per-session HTTP server, so trying a preview never edits the user's fx profile. */
export async function askEndpoint(
  bin: string,
  cwd: string,
  url: string,
  prompt: string,
  signal: AbortSignal,
  headers: { name: string; value: string }[] = [],
  onEvent?: (event: FxStreamEvent) => void,
  options?: { model?: string; effort?: string; systemPrompt?: string; env?: Record<string, string> },
): Promise<FxAnswer> {
  const startedAt = Date.now();
  const offsetMs = () => Math.max(0, Date.now() - startedAt);
  const systemPrompt = options?.systemPrompt?.trim() || undefined;
  const args = ["acp"];
  if (options?.model) args.push("--model", options.model);
  if (options?.effort) args.push("--effort", options.effort);
  const child = spawn(bin, args, {
    cwd,
    env: options?.env ? { ...process.env, ...options.env } : process.env,
    stdio: ["pipe", "pipe", "ignore"],
    signal,
    killSignal: "SIGKILL",
  });
  const lines = createInterface({ input: child.stdout });
  child.on("error", () => lines.close());
  child.stdin.on("error", () => lines.close());

  const events: FxDebugEvent[] = [];
  const record = (direction: string, type: string, summary: string, payload?: unknown) => {
    if (events.length >= 400) return;
    const formatted = prettyValue(payload);
    const ev: FxDebugEvent = {
      offsetMs: offsetMs(),
      direction,
      type,
      summary,
      payload: formatted && formatted.length > 256_000 ? `${formatted.slice(0, 256_000)}\n…(truncated)` : formatted,
    };
    events.push(ev);
    onEvent?.({ type: "event", event: ev });
  };

  const send = (message: object, traceType: string, traceSummary: string, tracePayload?: unknown) => {
    const full = { jsonrpc: "2.0", ...message };
    record("client→fx", traceType, traceSummary, tracePayload ?? full);
    child.stdin.write(`${JSON.stringify(full)}\n`);
  };

  const calls = new Map<string, FxToolCall>();
  const callStartMs = new Map<string, number>();
  let text = "";
  let thinking = "";
  let textChunks = 0;
  let thoughtChunks = 0;
  let bytes = 0;
  child.stdout.on("data", (chunk: Buffer) => {
    bytes += chunk.length;
    if (bytes > 32 * 1024 * 1024) child.kill("SIGKILL");
  });
  try {
    const initParams = { protocolVersion: 1, clientCapabilities: {} };
    send({ id: 1, method: "initialize", params: initParams }, "initialize", "Initialize ACP protocol v1", initParams);
    for await (const line of lines) {
      const message = JSON.parse(line);
      const { id, method, params, result, error } = message;
      if (error) {
        const step = id === 1 ? "initialize" : id === 2 ? "session/new" : id === 3 ? "session/prompt" : `request #${id ?? 0}`;
        const sanitize = (s: string) =>
          s
            .replace(/Bearer\s+[A-Za-z0-9._~+/=-]+/gi, "Bearer [REDACTED]")
            .replace(/(_vercel_jwt|x-vercel-protection-bypass)=[^;\s]+/gi, "$1=[REDACTED]")
            .trim()
            .slice(0, 600);
        const errObj = error && typeof error === "object" ? (error as { code?: unknown; message?: unknown; data?: unknown }) : null;
        const code = typeof errObj?.code === "number" ? ` (${errObj.code})` : "";
        const msg = typeof errObj?.message === "string" ? sanitize(errObj.message) : (typeof error === "string" ? sanitize(error) : "");
        const dataStr =
          typeof errObj?.data === "string"
            ? sanitize(errObj.data)
            : errObj?.data !== undefined
              ? sanitize(JSON.stringify(errObj.data))
              : "";
        const detail = msg && dataStr && !msg.includes(dataStr)
          ? `ACP ${step} failed${code}: ${msg} — ${dataStr}`
          : msg
            ? `ACP ${step} failed${code}: ${msg}`
            : dataStr
              ? `ACP ${step} failed${code}: ${dataStr}`
              : `ACP ${step} failed${code}. Check fx doctor.`;
        record("fx→client", "error", detail, error);
        throw new FxError(detail);
      }
      if (method === "session/request_permission") {
        record("fx→client", "permission", "fx requested permission (auto-denied in MCP preview)", params);
        send({ id, result: { outcome: { outcome: "cancelled" } } }, "permission", "Denied non-MCP permission request");
      } else if (method === "session/update") {
        const update = params.update as Record<string, unknown>;
        const eventType = String(update.sessionUpdate ?? "");
        const content = update.content as Record<string, unknown> | undefined;
        if (eventType === "agent_message_chunk" && content?.type === "text" && typeof content.text === "string") {
          text += content.text;
          textChunks += 1;
          onEvent?.({ type: "text_delta", text: content.text });
        } else if (eventType === "agent_thought_chunk" && content?.type === "text" && typeof content.text === "string") {
          thinking += content.text;
          thoughtChunks += 1;
          onEvent?.({ type: "thinking_delta", text: content.text });
        } else if ((eventType === "tool_call" || eventType === "tool_call_update") && typeof update.toolCallId === "string") {
          const callId = update.toolCallId;
          const nowMs = offsetMs();
          if (!callStartMs.has(callId)) callStartMs.set(callId, nowMs);
          const previous = calls.get(callId);
          const name = (typeof update.name === "string" && update.name)
            || (typeof update.title === "string" && update.title)
            || previous?.name
            || "Tool";
          const status = typeof update.status === "string" ? update.status : (previous?.status ?? "pending");
          const done = status === "completed" || status === "failed" || status === "error";
          const extractedIn = extractInput(update);
          const extractedOut = extractOutputDetails(update);
          const keepPreviousOutput =
            previous?.output !== undefined
            && (extractedOut.output === undefined || extractedOut.output.length < previous.output.length);
          const entry: FxToolCall = {
            id: callId,
            name,
            status,
            kind: typeof update.kind === "string" ? update.kind : previous?.kind,
            server: extractedOut.server ?? extractedIn.server ?? previous?.server,
            tool: extractedOut.tool ?? extractedIn.tool ?? previous?.tool,
            input: extractedIn.input ?? previous?.input,
            output: keepPreviousOutput ? previous?.output : (extractedOut.output ?? previous?.output),
            outputItems: keepPreviousOutput ? previous?.outputItems : (extractedOut.outputItems ?? previous?.outputItems),
            outputTruncated: keepPreviousOutput ? previous?.outputTruncated : (extractedOut.truncated || undefined),
            error: prettyValue(update.error) ?? previous?.error,
            durationMs: done && callStartMs.has(callId) ? Math.max(0, nowMs - (callStartMs.get(callId) ?? nowMs)) : previous?.durationMs,
          };
          calls.set(callId, entry);
          onEvent?.({ type: "tool_call", call: entry });
          record("fx→client", eventType, `${name} · ${status}`, update);
        } else {
          record("fx→client", eventType || "update", eventType || "update", update);
        }
      } else if (!method && id === 1) {
        record("fx→client", "initialize", "ACP initialized", result);
        const redactedHeaders = headers.map((h) => ({ name: h.name, value: "[REDACTED]" }));
        send(
          { id: 2, method: "session/new", params: { cwd, mcpServers: [{ type: "http", name: "preview", url, headers }] } },
          "session/new",
          `Attach MCP server ${url}`,
          { mcpServers: [{ type: "http", name: "preview", url, headers: redactedHeaders }] },
        );
      } else if (!method && id === 2 && result?.sessionId) {
        record("fx→client", "session/new", `Session ${result.sessionId} ready`, result);
        const promptText = systemPrompt ? `${systemPrompt}\n\n${prompt}` : prompt;
        const tracePayload = systemPrompt
          ? { sessionId: result.sessionId, systemPrompt, prompt }
          : { sessionId: result.sessionId, prompt };
        send(
          { id: 3, method: "session/prompt", params: { sessionId: result.sessionId, prompt: [{ type: "text", text: promptText }] } },
          "session/prompt",
          `Send user prompt (${prompt.length} chars)`,
          tracePayload,
        );
      } else if (!method && id === 3) {
        if (thoughtChunks > 0) record("fx→client", "agent_thought_chunk", `Streamed ${thoughtChunks} thinking chunks (${thinking.length} chars)`);
        if (textChunks > 0) record("fx→client", "agent_message_chunk", `Streamed ${textChunks} text chunks (${text.length} chars)`);
        const stopReason = typeof result?.stopReason === "string" ? result.stopReason : undefined;
        record("fx→client", "result", `Turn completed${stopReason ? ` (${stopReason})` : ""} in ${offsetMs()} ms`, result);
        if (!text.trim()) throw new FxError("fx returned no answer.");
        return {
          text,
          thinking: thinking || undefined,
          calls: [...calls.values()],
          events,
          usage: parseUsage(result?.usage),
          stopReason,
          durationMs: offsetMs(),
          model: typeof result?.model === "string" ? result.model : options?.model,
          ...(systemPrompt ? { systemPrompt } : {}),
        };
      }
    }
    throw new FxError("fx stopped before completing this preview.");
  } finally {
    lines.close();
    child.stdin.end();
    child.kill();
  }
}
