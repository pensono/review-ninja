import "server-only";

import { spawn } from "node:child_process";
import { chmod, copyFile, lstat, mkdir, mkdtemp, readdir, readFile, rm, writeFile } from "node:fs/promises";
import { homedir, tmpdir } from "node:os";
import path from "node:path";
import { createInterface } from "node:readline";

import {
  FX_BUILTIN_TOOLS,
  FX_DEFAULT_DISABLED_BUILTIN_TOOLS,
  isValidBuiltInTool,
  type FxAnswer,
  type FxDebugEvent,
  type FxStreamEvent,
  type FxToolCall,
  type FxUsage,
} from "@/lib/mcp-preview";

export class FxError extends Error {}

function sanitizeDiagnostic(raw: string): string {
  return raw
    .replace(/Bearer\s+[A-Za-z0-9._~+/=-]+/gi, "Bearer [REDACTED]")
    .replace(/(_vercel_jwt|x-vercel-protection-bypass)=[^;\s]+/gi, "$1=[REDACTED]")
    .trim()
    .slice(0, 600);
}

function formatPayload(value: unknown): string | undefined {
  if (value === undefined || value === null) return undefined;
  if (typeof value === "string") return value;
  try {
    return JSON.stringify(value, null, 2);
  } catch {
    return String(value);
  }
}

function parseMcpToolName(name: string): { server?: string; tool?: string } {
  // fx names MCP tools `mcp_<server>_<tool>` (e.g. `mcp_preview_ping`).
  if (!name.startsWith("mcp_")) return {};
  const rest = name.slice(4);
  const sep = rest.indexOf("_");
  if (sep < 0) return { tool: rest || undefined };
  return {
    server: rest.slice(0, sep) || undefined,
    tool: rest.slice(sep + 1) || undefined,
  };
}

function extractUsage(raw: unknown): FxUsage | undefined {
  if (!raw || typeof raw !== "object") return undefined;
  const u = raw as Record<string, unknown>;
  const num = (v: unknown) => (typeof v === "number" && Number.isFinite(v) ? v : undefined);
  const inputTokens = num(u.inputTokens ?? u.input_tokens);
  const outputTokens = num(u.outputTokens ?? u.output_tokens);
  const cacheReadTokens = num(u.cacheReadTokens ?? u.cache_read_tokens);
  const cacheWriteTokens = num(u.cacheWriteTokens ?? u.cache_write_tokens);
  if (
    inputTokens === undefined
    && outputTokens === undefined
    && cacheReadTokens === undefined
    && cacheWriteTokens === undefined
  ) return undefined;
  return { inputTokens, outputTokens, cacheReadTokens, cacheWriteTokens };
}

export interface FxAskOptions {
  model?: string;
  effort?: string;
  systemPrompt?: string;
  disabledBuiltInTools?: readonly string[];
  env?: Record<string, string | undefined>;
  serverLabel?: string;
}

/**
 * Runs `fx ask --stream-events --no-save --auto` directly, streaming live JSONL tool/text events
 * and returning the final `FxAnswer`. Also accepts legacy single-JSON `--json` output.
 */
export async function askFx(
  bin: string,
  cwd: string,
  prompt: string,
  signal: AbortSignal,
  onEvent?: (event: FxStreamEvent) => void,
  options?: FxAskOptions,
): Promise<FxAnswer> {
  const startedAt = Date.now();
  const offsetMs = () => Math.max(0, Date.now() - startedAt);
  const activeSystem = options?.systemPrompt?.trim() || undefined;
  const args = ["ask", "--stream-events", "--no-save", "--auto"];
  if (options?.model) args.push("--model", options.model);
  if (options?.effort) args.push("--effort", options.effort);
  if (activeSystem) args.push("--system", activeSystem);

  const child = spawn(bin, args, {
    cwd,
    env: (options?.env ?? process.env) as NodeJS.ProcessEnv,
    stdio: ["pipe", "pipe", "pipe"],
  });
  const abort = () => { child.kill("SIGKILL"); };
  signal.addEventListener("abort", abort, { once: true });

  let stderrBuf = "";
  child.stderr.on("data", (chunk: Buffer) => {
    if (stderrBuf.length < 16_384) {
      stderrBuf += chunk.toString("utf8");
    }
  });
  let bytes = 0;
  child.stdout.on("data", (chunk: Buffer) => {
    bytes += chunk.length;
    if (bytes > 32 * 1024 * 1024) child.kill("SIGKILL");
  });

  const events: FxDebugEvent[] = [];
  const record = (direction: FxDebugEvent["direction"], type: string, summary: string, payload?: unknown) => {
    const formatted = formatPayload(payload);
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

  record("client→fx", "ask", `fx ask (${options?.serverLabel ?? "fx"})`);

  const calls = new Map<string, FxToolCall>();
  const callStartMs = new Map<string, number>();
  let streamedText = "";
  let streamedThinking = "";
  let resultObj: Record<string, unknown> | null = null;

  child.stdin.on("error", () => { /* Process may exit before consuming stdin. */ });
  child.stdin.end(prompt);

  const lines = createInterface({ input: child.stdout });
  const closePromise = new Promise<number | null>((resolve) => {
    child.on("close", (code) => resolve(code));
    child.on("error", () => resolve(null));
  });

  try {
    for await (const rawLine of lines) {
      const trimmed = rawLine.trim();
      if (!trimmed) continue;
      let message: Record<string, unknown>;
      try {
        const parsed: unknown = JSON.parse(trimmed);
        if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) continue;
        message = parsed as Record<string, unknown>;
      } catch {
        continue;
      }

      const type = typeof message.type === "string" ? message.type : "";
      if (type === "turn_start") {
        const model = typeof message.model === "string" ? message.model : "";
        const provider = typeof message.provider === "string" ? message.provider : "";
        const parts = [model, provider].filter(Boolean);
        record("fx→client", "turn_start", parts.length ? `fx turn started (${parts.join(" · ")})` : "fx turn started", message);
      } else if (type === "text_delta" || type === "assistant_delta") {
        const fragment = typeof message.text === "string" ? message.text : (typeof message.delta === "string" ? message.delta : "");
        if (fragment) {
          streamedText += fragment;
          onEvent?.({ type: "text_delta", text: fragment });
        }
      } else if (type === "thinking_delta") {
        const fragment = typeof message.text === "string" ? message.text : (typeof message.delta === "string" ? message.delta : "");
        if (fragment) {
          streamedThinking += fragment;
          onEvent?.({ type: "thinking_delta", text: fragment });
        }
      } else if (type === "tool_start") {
        const callId = (typeof message.call_id === "string" && message.call_id)
          || (typeof message.id === "string" && message.id)
          || `call-${calls.size + 1}`;
        const rawName = typeof message.name === "string" && message.name ? message.name : "Tool";
        const target = typeof message.target === "string" ? message.target.trim() : "";
        const parsed = parseMcpToolName(rawName);
        const input = formatPayload(message.input ?? message.arguments) || (target || undefined);
        const entry: FxToolCall = {
          id: callId,
          name: rawName,
          status: "running",
          server: parsed.server,
          tool: parsed.tool,
          input,
        };
        calls.set(callId, entry);
        callStartMs.set(callId, offsetMs());
        onEvent?.({ type: "tool_call", call: entry });
        const label = parsed.tool ?? rawName;
        record("fx→client", "tool_start", target ? `${label} (${target})` : `${label} · started`, message);
      } else if (type === "tool_end") {
        const callId = (typeof message.call_id === "string" && message.call_id)
          || (typeof message.id === "string" && message.id)
          || `call-${calls.size + 1}`;
        const rawName = typeof message.name === "string" && message.name ? message.name : "Tool";
        const rawStatus = typeof message.status === "string" && message.status ? message.status : "completed";
        const status = rawStatus === "success" ? "completed" : rawStatus;
        const prev = calls.get(callId);
        const parsed = parseMcpToolName(rawName);
        const start = callStartMs.get(callId);
        const error = typeof message.error === "string" && message.error ? sanitizeDiagnostic(message.error) : prev?.error;
        const output = formatPayload(message.output ?? message.result) ?? prev?.output;
        const entry: FxToolCall = {
          id: callId,
          name: prev?.name ?? rawName,
          status,
          server: prev?.server ?? parsed.server,
          tool: prev?.tool ?? parsed.tool,
          input: prev?.input,
          output,
          error,
          durationMs: start !== undefined ? Math.max(0, offsetMs() - start) : prev?.durationMs,
        };
        calls.set(callId, entry);
        onEvent?.({ type: "tool_call", call: entry });
        const label = entry.tool ?? entry.name;
        record("fx→client", "tool_end", `${label} · ${status}${error ? ` (${error})` : ""}`, message);
      } else if (type === "result") {
        resultObj = message;
        const errStr = typeof message.error === "string" && message.error ? sanitizeDiagnostic(message.error) : "";
        record("fx→client", "result", errStr ? `fx failed: ${errStr}` : `Completed in ${offsetMs()} ms`, message);
      } else if ("final_output" in message || "output" in message || "error" in message) {
        resultObj = message;
      }
    }

    const exitCode = await closePromise;
    if (signal.aborted) throw new FxError("Preview cancelled.");

    const errStr = typeof resultObj?.error === "string" && resultObj.error ? sanitizeDiagnostic(resultObj.error) : "";
    if (errStr) {
      if (errStr === "MissingCredentials") {
        throw new FxError("Sign in to fx in Settings → Logins, then try again.");
      }
      throw new FxError(`fx ask failed: ${errStr}`);
    }

    const finalOut = typeof resultObj?.final_output === "string" ? resultObj.final_output : "";
    const altOut = typeof resultObj?.output === "string" ? resultObj.output : "";
    const text = finalOut || altOut || streamedText;
    if (!text) {
      const stderrText = sanitizeDiagnostic(stderrBuf);
      if (stderrText) {
        throw new FxError(`fx failed${exitCode !== null ? ` (exit ${exitCode})` : ""}: ${stderrText}`);
      }
      throw new FxError("fx returned no answer.");
    }

    let finalCalls = [...calls.values()];
    if (finalCalls.length === 0 && Array.isArray(resultObj?.tool_calls)) {
      finalCalls = resultObj.tool_calls
        .filter((item): item is Record<string, unknown> => Boolean(item) && typeof item === "object")
        .map((item, idx) => {
          const name = typeof item.name === "string" && item.name ? item.name : "Tool";
          const parsed = parseMcpToolName(name);
          const rawStatus = typeof item.status === "string" ? item.status : undefined;
          return {
            id: `call-${idx + 1}`,
            name,
            server: parsed.server,
            tool: parsed.tool,
            status: rawStatus === "success" ? "completed" : (rawStatus ?? "completed"),
          };
        });
    }

    const model = (typeof resultObj?.model === "string" && resultObj.model) || options?.model;
    return {
      text,
      thinking: streamedThinking || undefined,
      calls: finalCalls,
      events,
      usage: extractUsage(resultObj?.usage),
      durationMs: offsetMs(),
      model,
      systemPrompt: activeSystem,
    };
  } catch (err) {
    if (signal.aborted) throw new FxError("Preview cancelled.");
    if (err instanceof FxError) throw err;
    throw new FxError(err instanceof Error ? err.message : "Could not run fx ask.");
  } finally {
    signal.removeEventListener("abort", abort);
    lines.close();
    child.kill("SIGKILL");
  }
}

function buildDeniedBuiltInToolRules(disabledTools?: readonly string[]): Record<string, string> {
  const list = disabledTools ?? FX_DEFAULT_DISABLED_BUILTIN_TOOLS;
  const rules: Record<string, string> = {};
  for (const tool of list) {
    if (!isValidBuiltInTool(tool)) {
      throw new FxError(`Unsupported built-in tool: ${tool}`);
    }
    rules[tool] = "deny";
    if (tool === "exa_search") rules.web_search = "deny";
    if (tool === "shell") rules.bash = "deny";
  }
  return rules;
}

async function populateIsolatedFxHome(
  profileDir: string,
  sourceFxHome: string,
  includeMcpCredentials: boolean,
  disabledBuiltInTools?: readonly string[],
): Promise<void> {
  await mkdir(profileDir, { recursive: true, mode: 0o700 });
  try {
    const entries = await readdir(sourceFxHome);
    for (const entry of entries) {
      if (
        entry === "mcp.json"
        || entry === "sessions"
        || entry === "logs"
        || entry === "cache"
        || entry === "mcp-credentials"
      ) continue;
      const src = path.join(sourceFxHome, entry);
      const st = await lstat(src).catch(() => null);
      if (!st || !st.isFile() || st.isSymbolicLink()) continue;
      const dst = path.join(profileDir, entry);
      await copyFile(src, dst).catch(() => {});
      await chmod(dst, 0o600).catch(() => {});
    }
  } catch {
    // Source FX_HOME may not exist yet (e.g. when using API key env vars only).
  }

  if (includeMcpCredentials) {
    const srcCreds = path.join(sourceFxHome, "mcp-credentials");
    const dstCreds = path.join(profileDir, "mcp-credentials");
    try {
      const entries = await readdir(srcCreds);
      await mkdir(dstCreds, { recursive: true, mode: 0o700 });
      for (const entry of entries) {
        const src = path.join(srcCreds, entry);
        const st = await lstat(src).catch(() => null);
        if (!st || !st.isFile() || st.isSymbolicLink()) continue;
        const dst = path.join(dstCreds, entry);
        await copyFile(src, dst).catch(() => {});
        await chmod(dst, 0o600).catch(() => {});
      }
    } catch {
      // No saved MCP OAuth credentials directory.
    }
  }

  // Merge configured built-in tool deny rules into settings.json (defaults to denying exa_search only).
  const denyRules = buildDeniedBuiltInToolRules(disabledBuiltInTools);
  const settingsPath = path.join(profileDir, "settings.json");
  let settings: Record<string, unknown> = {};
  try {
    const parsed: unknown = JSON.parse(await readFile(settingsPath, "utf8"));
    if (parsed && typeof parsed === "object" && !Array.isArray(parsed)) {
      settings = parsed as Record<string, unknown>;
    }
  } catch {
    // Fresh settings.json.
  }
  const existingPerms = settings.permission && typeof settings.permission === "object" && !Array.isArray(settings.permission)
    ? { ...(settings.permission as Record<string, unknown>) }
    : {};
  for (const tool of FX_BUILTIN_TOOLS) {
    delete existingPerms[tool];
  }
  delete existingPerms.web_search;
  delete existingPerms.bash;
  const mergedPerms = { ...existingPerms, ...denyRules };
  if (Object.keys(mergedPerms).length > 0) {
    settings.permission = mergedPerms;
  } else {
    delete settings.permission;
  }
  settings.context = false;
  await writeFile(settingsPath, JSON.stringify(settings), { mode: 0o600 });
}

/**
 * Runs `fx ask --stream-events --no-save --auto` against a single configured MCP server
 * using an isolated `FX_HOME` that exposes only that server (from profile `mcp.json`) and applies built-in tool rules.
 */
export async function askConfiguredServer(
  bin: string,
  cwd: string,
  serverName: string,
  prompt: string,
  signal: AbortSignal,
  onEvent?: (event: FxStreamEvent) => void,
  options?: FxAskOptions,
): Promise<FxAnswer> {
  const baseEnv = options?.env ?? process.env;
  const sourceFxHome = baseEnv.FX_HOME?.trim() || path.join(baseEnv.HOME?.trim() || homedir(), ".fx");
  const tempRoot = await mkdtemp(path.join(tmpdir(), "review-ninja-fx-home-"));
  const profileDir = path.join(tempRoot, ".fx");
  try {
    await populateIsolatedFxHome(profileDir, sourceFxHome, true, options?.disabledBuiltInTools);
    let scoped: Record<string, unknown> = { mcp: {} };
    try {
      const parsed: unknown = JSON.parse(await readFile(path.join(sourceFxHome, "mcp.json"), "utf8"));
      if (parsed && typeof parsed === "object" && !Array.isArray(parsed)) {
        const obj = parsed as Record<string, unknown>;
        const mcpServers = obj.mcpServers && typeof obj.mcpServers === "object" ? (obj.mcpServers as Record<string, unknown>) : null;
        const mcp = obj.mcp && typeof obj.mcp === "object" ? (obj.mcp as Record<string, unknown>) : null;
        if (mcpServers && serverName in mcpServers) {
          scoped = { mcpServers: { [serverName]: mcpServers[serverName] } };
        } else if (mcp && serverName in mcp) {
          scoped = { mcp: { [serverName]: mcp[serverName] } };
        }
      }
    } catch {
      // No profile mcp.json (e.g. project-only server in .mcp.json).
    }
    await writeFile(path.join(profileDir, "mcp.json"), JSON.stringify(scoped), { mode: 0o600 });
    return await askFx(bin, cwd, prompt, signal, onEvent, {
      ...options,
      env: { ...baseEnv, FX_HOME: profileDir },
      serverLabel: serverName,
    });
  } finally {
    await rm(tempRoot, { recursive: true, force: true });
  }
}

/**
 * Runs `fx ask --stream-events --no-save --auto` against an isolated preview HTTP MCP server
 * using a temporary `FX_HOME` that copies provider credentials/settings without mutating `~/.fx/mcp.json`,
 * and denies fx's built-in non-MCP tools (`exa_search`, `web_fetch`, `shell`, file tools).
 */
export async function askEndpoint(
  bin: string,
  cwd: string,
  endpoint: string,
  prompt: string,
  signal: AbortSignal,
  headers: { name: string; value: string }[] = [],
  onEvent?: (event: FxStreamEvent) => void,
  options?: FxAskOptions,
): Promise<FxAnswer> {
  const baseEnv = options?.env ?? process.env;
  const profileDir = path.join(cwd, ".fx");
  const sourceFxHome = baseEnv.FX_HOME?.trim() || path.join(baseEnv.HOME?.trim() || homedir(), ".fx");
  await populateIsolatedFxHome(profileDir, sourceFxHome, false, options?.disabledBuiltInTools);

  const env: Record<string, string | undefined> = { ...baseEnv, FX_HOME: profileDir };
  const serverConfig: Record<string, unknown> = {
    type: "http",
    url: endpoint,
    startup_timeout_ms: 4500,
  };
  const extraHeaders: Record<string, string> = {};
  for (const h of headers) {
    if (h.name.toLowerCase() === "authorization" && /^bearer\s+/i.test(h.value)) {
      serverConfig.bearer_token_env = "REVIEW_NINJA_MCP_TOKEN";
      env.REVIEW_NINJA_MCP_TOKEN = h.value.replace(/^bearer\s+/i, "").trim();
    } else {
      extraHeaders[h.name] = h.value;
    }
  }
  if (Object.keys(extraHeaders).length > 0) {
    serverConfig.headers = extraHeaders;
  }
  await writeFile(
    path.join(profileDir, "mcp.json"),
    JSON.stringify({ mcp: { preview: serverConfig } }),
    { mode: 0o600 },
  );

  return await askFx(bin, cwd, prompt, signal, onEvent, {
    ...options,
    env,
    serverLabel: endpoint,
  });
}
