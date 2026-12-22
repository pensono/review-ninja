import "server-only";

import { execFile, spawn } from "node:child_process";
import { randomBytes } from "node:crypto";
import { mkdir, mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";

import {
  endpointPaths,
  isValidEffort,
  isValidModelId,
  previewServer,
  serverNotice,
  type FxAnswer,
  type FxModel,
  type FxModelCatalog,
  type FxStreamEvent,
  type McpInspection,
  type McpOAuthProbeAttempt,
  type McpOAuthStartResult,
  type McpRequest,
  type McpServer,
} from "@/lib/mcp-preview";

import { askConfiguredServer, askEndpoint, FxError } from "./fx-ask";
import { resolveFxRuntime, type FxResolvedRuntime } from "./fx-runtime";
import {
  authToRequestHeaders,
  completeOAuthFlowWithTokens,
  deleteMcpAuth,
  deletePersistedOAuthSession,
  detectOAuthReport,
  diagnoseAuthRejection,
  diagnoseHandshakeFailure,
  extractAuthorizeUrl,
  fetchToolDetails,
  findPersistedOAuthSession,
  getMcpAuth,
  getPersistedOAuthSession,
  isOAuthSessionExpiring,
  refreshOAuthSession,
  savePersistedOAuthSession,
  startOAuthFlow,
  storeMcpAuth,
  validateAuth,
  type McpAuth,
  type PersistedOAuthSession,
} from "./mcp-oauth";
import { activePortlessSessions } from "./portless";

export { FxError };

function run(
  runtime: FxResolvedRuntime,
  cwd: string,
  args: string[],
  signal: AbortSignal,
  prompt?: string,
  isolated = false,
  extraEnv?: Record<string, string>,
): Promise<unknown> {
  return new Promise((resolve, reject) => {
    const baseEnv = isolated
      ? { ...process.env, ...runtime.env, HOME: cwd, FX_HOME: path.join(cwd, ".fx") }
      : { ...process.env, ...runtime.env };
    const child = execFile(
      runtime.bin,
      args,
      {
        cwd,
        signal,
        timeout: isolated ? 6000 : args[1] === "login" ? 300_000 : prompt ? 0 : 30_000,
        env: extraEnv ? { ...baseEnv, ...extraEnv } : baseEnv,
        maxBuffer: 32 * 1024 * 1024,
        killSignal: "SIGKILL",
      },
      (error, stdout, stderr) => {
        if (error?.killed || signal.aborted) {
          reject(new FxError(signal.aborted ? "Preview cancelled." : "fx timed out or returned too much output."));
          return;
        }
        const sanitize = (s: string) =>
          s
            .replace(/Bearer\s+[A-Za-z0-9._~+/=-]+/gi, "Bearer [REDACTED]")
            .replace(/(_vercel_jwt|x-vercel-protection-bypass)=[^;\s]+/gi, "$1=[REDACTED]")
            .trim()
            .slice(0, 600);
        const stderrText = typeof stderr === "string" ? sanitize(stderr) : "";
        if (args[1] === "login") {
          if (error) reject(new FxError(stderrText ? `fx sign-in did not complete: ${stderrText}` : "fx sign-in did not complete. Try again or check fx mcp login in Terminal."));
          else resolve(null);
          return;
        }
        try {
          const value = JSON.parse(stdout);
          if (args[1] === "show" && value?.status === "needs_login") {
            resolve({ status: "needs_login" });
          } else if (value?.error === "MissingCredentials") {
            reject(new FxError("Sign in to fx in Settings → Logins, then try again."));
          } else if (typeof value?.error === "string" && value.error.includes("initialize request")) {
            const detail = sanitize(value.error) || stderrText;
            reject(new FxError(`The server refused or did not answer fx’s MCP initialize request${detail ? ` (${detail})` : ""}.`));
          } else if (error || value?.error) {
            const rawErr = typeof value?.error === "string" ? sanitize(value.error) : "";
            const detail = rawErr || stderrText;
            const code = typeof error?.code === "number" ? ` (exit ${error.code})` : "";
            reject(new FxError(detail ? `fx failed${code}: ${detail}` : (prompt ? `fx could not run this prompt${code}. Check fx doctor.` : `Could not connect${code}. Check fx mcp list and server sign-in.`)));
          } else {
            resolve(value);
          }
        } catch {
          reject(new FxError(stderrText ? `fx failed: ${stderrText}` : "Could not read a response from Vercel’s fx CLI. Check fx --version and fx mcp list."));
        }
      },
    );
    child.stdin?.on("error", () => { /* The process can exit before reading the prompt. */ });
    child.stdin?.end(prompt);
  });
}

/** Resolve a Portless alias through its live route. fx doesn't accept HTTP on *.localhost. */
export async function transportOrigin(url: URL): Promise<string> {
  const target = previewServer(url.href);
  if (!target || target.name !== url.href) throw new FxError("Invalid preview endpoint.");
  if (target.source === "Deployment") return url.origin;
  const route = (await activePortlessSessions()).find((item) => new URL(item.url).origin === url.origin);
  if (!route || !Number.isInteger(route.port) || route.port < 1 || route.port > 65535) {
    throw new FxError("This Portless route is no longer running. Refresh the preview.");
  }
  return `http://127.0.0.1:${route.port}`;
}

async function inspectEndpoint(
  runtime: FxResolvedRuntime,
  cwd: string,
  url: URL,
  origin: string,
  signal: AbortSignal,
  auth?: McpAuth,
): Promise<McpInspection> {
  const paths = endpointPaths(url);
  const found = new AbortController();
  const combined = AbortSignal.any([signal, found.signal]);
  const protectedPaths = new Set<string>();
  const fxErrors = new Map<string, string>();
  // Each candidate has a disposable profile. No project commands, browser cookies or model calls.
  const attempts = paths.map(async (pathname, index) => {
    const home = path.join(cwd, String(index));
    await mkdir(path.join(home, ".fx"), { recursive: true });
    const serverConfig: Record<string, unknown> = {
      type: "http",
      url: origin + pathname,
      startup_timeout_ms: 4500,
    };
    let extraEnv: Record<string, string> | undefined;
    if (auth?.type === "bearer") {
      serverConfig.bearer_token_env = "REVIEW_NINJA_MCP_TOKEN";
      extraEnv = { REVIEW_NINJA_MCP_TOKEN: auth.token };
    } else if (auth?.type === "header") {
      serverConfig.headers = { [auth.name]: auth.value };
    }
    const config = { mcp: { preview: serverConfig } };
    await writeFile(path.join(home, ".fx/mcp.json"), JSON.stringify(config), { mode: 0o600 });
    try {
      const result = parseInspection(
        await run(runtime, home, ["mcp", "show", "preview", "--json"], combined, undefined, true, extraEnv),
      );
      if (result.signIn) {
        protectedPaths.add(pathname);
        throw new FxError("Sign-in required.");
      }
      return { ...result, endpoint: url.origin + pathname };
    } catch (err) {
      if (!protectedPaths.has(pathname)) {
        fxErrors.set(pathname, err instanceof Error ? err.message : String(err));
      }
      throw err;
    }
  });
  try {
    const resolved = await Promise.any(attempts);
    if (!resolved.signIn && resolved.tools.length > 0 && resolved.endpoint) {
      try {
        const resolvedPath = new URL(resolved.endpoint).pathname;
        const enriched = await fetchToolDetails(`${origin}${resolvedPath}`, auth, signal);
        if (enriched.size > 0) {
          resolved.tools = resolved.tools.map((tool) => {
            const rich = enriched.get(tool.name);
            if (!rich) return tool;
            return {
              ...tool,
              title: tool.title ?? rich.title,
              description: tool.description || rich.description,
              schema: tool.schema ?? rich.schema,
              outputSchema: tool.outputSchema ?? rich.outputSchema,
              annotations: tool.annotations ?? rich.annotations,
            };
          });
        }
      } catch {
        // Non-fatal: keep fx's base tool list.
      }
    }
    return resolved;
  } catch {
    const protectedPath = paths.find((candidate) => protectedPaths.has(candidate));
    if (protectedPath) {
      const endpoint = url.origin + protectedPath;
      const report = !auth ? await detectOAuthReport(new URL(endpoint), origin, signal) : undefined;
      return {
        endpoint,
        signIn: "browser",
        oauth: report?.metadata,
        oauthAttempts: report?.attempts.length ? report.attempts : undefined,
        tools: [],
      };
    }
    const diagnosticAttempts: McpOAuthProbeAttempt[] = [];
    let firstProbeSummary: string | null = null;
    for (const pathname of paths) {
      const publicEndpoint = new URL(url.origin + pathname);
      const fxDetail = fxErrors.get(pathname);
      if (fxDetail) {
        diagnosticAttempts.push({
          step: "fx",
          method: "MCP",
          url: publicEndpoint.href,
          source: "fx",
          outcome: "error",
          detail: fxDetail,
        });
      }
      const probe = await diagnoseHandshakeFailure(publicEndpoint, origin, auth, signal);
      diagnosticAttempts.push(probe.attempt);
      if (!firstProbeSummary && probe.summary) firstProbeSummary = probe.summary;
    }
    const base = `No MCP handshake from ${url.host} at ${paths.join(", ")}.`;
    const summary = firstProbeSummary ? `${base} ${firstProbeSummary}` : `${base} Check the server, deployment access and route.`;
    throw new FxError(summary, { title: "MCP handshake failed", attempts: diagnosticAttempts });
  } finally {
    found.abort();
    await Promise.allSettled(attempts);
  }
}

export function parseServers(value: unknown): McpServer[] {
  if (!value || typeof value !== "object" || !("servers" in value) || !Array.isArray(value.servers)) {
    throw new FxError("Expected an MCP server list from fx.");
  }
  return value.servers.flatMap((item) => {
    const { name, source, transport, status } = item ?? {};
    if (typeof name !== "string" || !/^[a-zA-Z0-9_][a-zA-Z0-9_.-]*$/.test(name) ||
        typeof source !== "string" || typeof transport !== "string" || typeof status !== "string") return [];
    return [{ name, source, transport, status }];
  }).sort((a, b) => Number(b.source === "project") - Number(a.source === "project"));
}

export function parseInspection(value: unknown): McpInspection {
  if (value && typeof value === "object" && "status" in value && value.status === "needs_login") {
    return { signIn: "fx", tools: [] };
  }
  if (!value || typeof value !== "object" || !("status" in value) || value.status !== "ready" ||
      !("tools" in value) || !Array.isArray(value.tools)) {
    throw new FxError("The server isn’t ready. Check fx mcp list.");
  }
  return {
    version: "version" in value && typeof value.version === "string" ? value.version : undefined,
    tools: value.tools.flatMap((tool) => typeof tool?.name === "string"
      ? [{ name: tool.name, description: typeof tool.description === "string" ? tool.description : "" }]
      : []),
  };
}

function prettyField(value: unknown): string | undefined {
  if (value === undefined || value === null) return undefined;
  if (typeof value === "string") return value.length > 0 ? value : undefined;
  try {
    return JSON.stringify(value, null, 2);
  } catch {
    return String(value);
  }
}

function composePrompt(prompt: string, history?: { role: string; text: string }[]): string {
  if (!history || history.length === 0) return prompt;
  const turns = history.slice(-12).flatMap((turn) => {
    const text = turn.text.trim();
    if (!text) return [];
    const role = turn.role === "assistant" ? "Assistant" : "User";
    const clipped = text.length > 1200 ? `${text.slice(0, 1200)}…` : text;
    return [`${role}: ${clipped}`];
  });
  if (turns.length === 0) return prompt;
  return `Previous conversation in this MCP debugging session:\n${turns.join("\n")}\n\nNew user message:\n${prompt}`;
}

export function parseAnswer(value: unknown, meta?: { durationMs?: number; systemPrompt?: string }): FxAnswer {
  if (!value || typeof value !== "object") throw new FxError("Invalid fx response.");
  const obj = value as Record<string, unknown>;
  const text = obj.final_output || obj.output;
  if (typeof text !== "string" || !text.trim()) throw new FxError("fx returned no answer.");
  const rawCalls = Array.isArray(obj.tool_calls) ? obj.tool_calls : [];
  const calls = rawCalls.flatMap((call) => {
    if (!call || typeof call !== "object") return [];
    const c = call as Record<string, unknown>;
    if (typeof c.name !== "string" || typeof c.status !== "string") return [];
    const entry: FxAnswer["calls"][number] = { name: c.name, status: c.status };
    if (typeof c.id === "string") entry.id = c.id;
    if (typeof c.kind === "string") entry.kind = c.kind;
    const input = prettyField(c.input ?? c.rawInput ?? c.arguments);
    if (input) entry.input = input;
    const output = prettyField(c.output ?? c.rawOutput ?? c.result);
    if (output) entry.output = output;
    const error = prettyField(c.error);
    if (error) entry.error = error;
    const dur = typeof c.durationMs === "number" ? c.durationMs : typeof c.duration_ms === "number" ? c.duration_ms : undefined;
    if (dur !== undefined) entry.durationMs = dur;
    return [entry];
  });
  const answer: FxAnswer = { text, calls };
  if (meta?.durationMs !== undefined) answer.durationMs = meta.durationMs;
  if (meta?.systemPrompt) answer.systemPrompt = meta.systemPrompt;
  if (typeof obj.model === "string") answer.model = obj.model;
  if (typeof obj.stop_reason === "string") answer.stopReason = obj.stop_reason;
  if (obj.usage && typeof obj.usage === "object") {
    const u = obj.usage as Record<string, unknown>;
    const num = (a: unknown, b: unknown) => (typeof a === "number" ? a : typeof b === "number" ? b : undefined);
    const usage = {
      inputTokens: num(u.inputTokens, u.input_tokens),
      outputTokens: num(u.outputTokens, u.output_tokens),
      cacheReadTokens: num(u.cacheReadTokens, u.cache_read_tokens),
      cacheWriteTokens: num(u.cacheWriteTokens, u.cache_write_tokens),
    };
    if (Object.values(usage).some((v) => v !== undefined)) answer.usage = usage;
  }
  return answer;
}

interface PendingFxLogin {
  server: string;
  folder: string | null;
  waitForExit: Promise<void>;
  cancel: () => void;
  expiresAt: number;
}

const FX_LOGIN_TTL_MS = 5 * 60 * 1000;
const pendingFxLogins = new Map<string, PendingFxLogin>();

function pruneFxLogins() {
  const now = Date.now();
  for (const [id, entry] of pendingFxLogins) {
    if (entry.expiresAt <= now) {
      entry.cancel();
      pendingFxLogins.delete(id);
    }
  }
}

async function startFxLogin(
  runtime: FxResolvedRuntime,
  folder: string | null,
  serverName: string,
  signal: AbortSignal,
): Promise<McpOAuthStartResult> {
  pruneFxLogins();
  if (pendingFxLogins.size >= 16) {
    const oldest = pendingFxLogins.keys().next().value;
    if (oldest) {
      pendingFxLogins.get(oldest)?.cancel();
      pendingFxLogins.delete(oldest);
    }
  }
  const cwd = folder ?? await mkdtemp(path.join(tmpdir(), "review-ninja-fx-login-"));
  const ownsCwd = !folder;
  const child = spawn(runtime.bin, ["mcp", "login", "--no-browser", serverName], {
    cwd,
    env: { ...process.env, ...runtime.env },
    stdio: ["pipe", "pipe", "ignore"],
  });
  child.stdin?.on("error", () => {});
  child.stdin?.end();

  const flowId = randomBytes(24).toString("base64url");
  let cleaned = false;
  const cleanup = () => {
    if (cleaned) return;
    cleaned = true;
    if (ownsCwd) void rm(cwd, { recursive: true, force: true }).catch(() => {});
  };

  const timers: { overall?: ReturnType<typeof setTimeout> } = {};
  const cancel = () => {
    if (timers.overall) clearTimeout(timers.overall);
    if (!child.killed && child.exitCode === null) child.kill("SIGKILL");
    cleanup();
  };

  let resolveExit!: () => void;
  let rejectExit!: (error: Error) => void;
  const waitForExit = new Promise<void>((resolve, reject) => {
    resolveExit = resolve;
    rejectExit = reject;
  });
  // Prevent unhandled rejections if the flow expires or cancels before oauth_complete is called.
  waitForExit.catch(() => {});

  const authorizeUrl = await new Promise<string>((resolve, reject) => {
    let settled = false;
    let output = "";
    const startupTimer = setTimeout(() => {
      if (settled) return;
      settled = true;
      cancel();
      reject(new FxError("Timed out starting OAuth sign-in for this server."));
    }, 15_000);
    const onAbort = () => {
      if (settled) return;
      settled = true;
      clearTimeout(startupTimer);
      cancel();
      reject(new FxError("Preview cancelled."));
    };
    if (signal.aborted) {
      onAbort();
      return;
    }
    signal.addEventListener("abort", onAbort, { once: true });

    child.stdout?.on("data", (chunk: Buffer) => {
      if (output.length < 256 * 1024) output += chunk.toString("utf8");
      if (settled) return;
      const found = extractAuthorizeUrl(output);
      if (found) {
        settled = true;
        clearTimeout(startupTimer);
        signal.removeEventListener("abort", onAbort);
        resolve(found);
      }
    });

    child.once("error", () => {
      clearTimeout(startupTimer);
      signal.removeEventListener("abort", onAbort);
      cleanup();
      const err = new FxError("Could not start OAuth sign-in for this server.");
      if (!settled) {
        settled = true;
        reject(err);
      }
      rejectExit(err);
    });

    child.once("close", (code, sig) => {
      clearTimeout(startupTimer);
      if (timers.overall) clearTimeout(timers.overall);
      signal.removeEventListener("abort", onAbort);
      cleanup();
      if (code === 0 && !sig) {
        if (!settled) {
          settled = true;
          reject(new FxError("Could not start OAuth sign-in for this server."));
        }
        resolveExit();
      } else {
        const err = new FxError("OAuth sign-in did not complete. Try again.");
        if (!settled) {
          settled = true;
          reject(err);
        }
        rejectExit(err);
      }
    });
  });

  timers.overall = setTimeout(() => {
    pendingFxLogins.delete(flowId);
    cancel();
  }, FX_LOGIN_TTL_MS);
  pendingFxLogins.set(flowId, {
    server: serverName,
    folder,
    waitForExit,
    cancel,
    expiresAt: Date.now() + FX_LOGIN_TTL_MS,
  });
  return { flowId, authorizeUrl };
}

async function completeFxLogin(
  flowId: string,
  serverName: string,
  folder: string | null,
  signal: AbortSignal,
): Promise<void> {
  pruneFxLogins();
  const entry = pendingFxLogins.get(flowId);
  if (!entry || entry.server !== serverName || entry.folder !== folder) {
    throw new FxError("OAuth sign-in session expired. Try again.");
  }
  pendingFxLogins.delete(flowId);
  const onAbort = () => entry.cancel();
  if (signal.aborted) {
    entry.cancel();
    throw new FxError("Preview cancelled.");
  }
  signal.addEventListener("abort", onAbort, { once: true });
  try {
    await entry.waitForExit;
  } finally {
    signal.removeEventListener("abort", onAbort);
    entry.cancel();
  }
}

export function parseModelCatalog(modelsValue: unknown, statusValue?: unknown): FxModelCatalog {
  const models: FxModel[] = [];
  const seen = new Set<string>();
  const rawModels =
    modelsValue && typeof modelsValue === "object" && "models" in modelsValue && Array.isArray(modelsValue.models)
      ? modelsValue.models
      : [];
  for (const item of rawModels) {
    if (!item || typeof item !== "object") continue;
    const obj = item as Record<string, unknown>;
    if (!isValidModelId(obj.id) || seen.has(obj.id)) continue;
    seen.add(obj.id);
    const name = typeof obj.name === "string" && obj.name.trim() ? obj.name.trim() : obj.id;
    const efforts = Array.isArray(obj.efforts)
      ? obj.efforts.filter((e): e is string => isValidEffort(e) && e !== "auto")
      : [];
    models.push({ id: obj.id, name, efforts });
  }
  const statusObj = statusValue && typeof statusValue === "object" ? (statusValue as Record<string, unknown>) : null;
  const defaultModel = statusObj && isValidModelId(statusObj.model) ? statusObj.model : undefined;
  const defaultEffort = statusObj && isValidEffort(statusObj.effort) ? statusObj.effort : undefined;
  return { defaultModel, defaultEffort, models };
}

export async function previewMcp(
  folder: string | null,
  request: McpRequest,
  signal: AbortSignal,
  onEvent?: (event: FxStreamEvent) => void,
): Promise<McpServer[] | FxModelCatalog | McpInspection | FxAnswer | McpOAuthStartResult | { ok: true }> {
  if (request.action === "logout") {
    deleteMcpAuth(request.authId, request.server);
    return { ok: true };
  }

  const runtime = await resolveFxRuntime();
  if (request.action === "models") {
    const cwd = folder ?? await mkdtemp(path.join(tmpdir(), "review-ninja-fx-"));
    try {
      const [modelsRes, statusRes] = await Promise.allSettled([
        run(runtime, cwd, ["models", "--json"], signal),
        run(runtime, cwd, ["status", "--json"], signal),
      ]);
      if (modelsRes.status === "rejected" && statusRes.status === "rejected") {
        throw modelsRes.reason;
      }
      return parseModelCatalog(
        modelsRes.status === "fulfilled" ? modelsRes.value : null,
        statusRes.status === "fulfilled" ? statusRes.value : null,
      );
    } finally {
      if (!folder) await rm(cwd, { recursive: true, force: true });
    }
  }
  if (request.action !== "list" && request.server.includes("://")) {
    if (request.action === "login") throw new FxError("Sign in to a preview using OAuth or the browser.");
    if (previewServer(request.server)?.name !== request.server) throw new FxError("Invalid preview endpoint.");
    const url = new URL(request.server);
    const origin = await transportOrigin(url);

    if (request.action === "oauth_start") {
      return await startOAuthFlow(
        url,
        origin,
        { oauth: request.oauth, clientId: request.clientId, scopes: request.scopes },
        signal,
      );
    }

    const cwd = await mkdtemp(path.join(tmpdir(), "review-ninja-mcp-"));
    try {
      if (request.action === "oauth_complete") {
        const tokens = await completeOAuthFlowWithTokens(request.flowId, url.href, signal);
        const auth: McpAuth = { type: "bearer", token: tokens.accessToken };
        const result = await inspectEndpoint(runtime, cwd, url, origin, signal, auth);
        if (result.signIn) {
          const diagUrl = new URL(result.endpoint ?? url.href);
          const diag = await diagnoseAuthRejection(diagUrl, origin, auth, signal);
          return { ...result, authError: diag.summary, oauthAttempts: diag.attempts };
        }
        const endpoint = result.endpoint ?? url.href;
        const { authId } = savePersistedOAuthSession(endpoint, tokens, "OAuth");
        return { ...result, authId, authLabel: "OAuth" };
      }

      if (request.action === "auth") {
        const candidate: McpAuth =
          request.method === "bearer"
            ? { type: "bearer", token: request.token }
            : { type: "header", name: request.headerName, value: request.headerValue };
        const { auth, label } = validateAuth(candidate);
        const result = await inspectEndpoint(runtime, cwd, url, origin, signal, auth);
        if (result.signIn) {
          const diagUrl = new URL(result.endpoint ?? url.href);
          const diag = await diagnoseAuthRejection(diagUrl, origin, auth, signal);
          return { ...result, authError: diag.summary, oauthAttempts: diag.attempts };
        }
        const endpoint = result.endpoint ?? url.href;
        const authId = storeMcpAuth(endpoint, auth, label);
        return { ...result, authId, authLabel: label };
      }

      let stored = getMcpAuth(request.authId, url.href);
      let activeAuthId = stored ? request.authId : undefined;
      let oauthSession: PersistedOAuthSession | undefined = stored?.oauthKey
        ? getPersistedOAuthSession(stored.oauthKey)
        : undefined;
      if (!stored) {
        const remembered = findPersistedOAuthSession(url, endpointPaths(url));
        if (remembered) {
          oauthSession = remembered.session;
          activeAuthId = remembered.authId;
          stored = {
            endpoint: remembered.session.endpoint,
            auth: { type: "bearer", token: remembered.session.accessToken },
            label: remembered.session.label,
            expiresAt: Date.now() + 60_000,
            oauthKey: remembered.session.endpoint,
          };
        }
      }

      if (request.action === "inspect") {
        if (oauthSession) {
          let currentSession = oauthSession;
          let refreshed = false;
          const targetUrl = new URL(currentSession.endpoint);
          if (isOAuthSessionExpiring(currentSession) && currentSession.refreshToken) {
            const next = await refreshOAuthSession(currentSession, targetUrl, origin, signal);
            if (next) {
              currentSession = next.session;
              activeAuthId = next.authId;
              refreshed = true;
            }
          }
          let result = await inspectEndpoint(
            runtime,
            cwd,
            targetUrl,
            origin,
            signal,
            { type: "bearer", token: currentSession.accessToken },
          );
          if (result.signIn && !refreshed && currentSession.refreshToken) {
            const next = await refreshOAuthSession(currentSession, targetUrl, origin, signal);
            if (next) {
              currentSession = next.session;
              activeAuthId = next.authId;
              result = await inspectEndpoint(
                runtime,
                cwd,
                targetUrl,
                origin,
                signal,
                { type: "bearer", token: currentSession.accessToken },
              );
            }
          }
          if (!result.signIn) {
            return { ...result, authId: activeAuthId, authLabel: currentSession.label };
          }
          // Saved OAuth session was rejected (and refresh failed/unavailable); forget it and fall back to normal discovery.
          deletePersistedOAuthSession(currentSession.endpoint);
          if (request.authId) deleteMcpAuth(request.authId);
          return await inspectEndpoint(runtime, cwd, url, origin, signal);
        }
        const result = await inspectEndpoint(runtime, cwd, url, origin, signal, stored?.auth);
        if (result.signIn && request.authId) deleteMcpAuth(request.authId);
        return stored && !result.signIn ? { ...result, authId: activeAuthId, authLabel: stored.label } : result;
      }

      let askAuth = stored?.auth;
      if (oauthSession && isOAuthSessionExpiring(oauthSession) && oauthSession.refreshToken) {
        const next = await refreshOAuthSession(oauthSession, url, origin, signal);
        if (next) {
          askAuth = { type: "bearer", token: next.session.accessToken };
        }
      }
      return await askEndpoint(
        runtime.bin,
        cwd,
        origin + url.pathname,
        composePrompt(request.prompt, request.history),
        signal,
        authToRequestHeaders(askAuth),
        onEvent,
        {
          model: request.model,
          effort: request.effort,
          systemPrompt: request.systemPrompt,
          disabledBuiltInTools: request.disabledBuiltInTools,
          env: runtime.env,
        },
      );
    } finally {
      await rm(cwd, { recursive: true, force: true });
    }
  }
  // A deployment without a local checkout can still use the user's fx profile.
  // Don't accidentally run in the Review Ninja server's working directory.
  if (request.action === "auth") {
    throw new FxError("This sign-in action applies only to preview HTTP endpoints.");
  }
  const cwd = folder ?? await mkdtemp(path.join(tmpdir(), "review-ninja-fx-"));
  try {
    const servers = parseServers(await run(runtime, cwd, ["mcp", "list", "--json"], signal));
    if (request.action === "list") return servers;
    const server = servers.find((s) => s.name === request.server);
    if (!server) throw new FxError("Server not found. Refresh the server list.");
    const notice = serverNotice(server);
    if (notice) throw new FxError(notice);
    if (request.action === "oauth_start") {
      if (server.transport !== "http") throw new FxError("Only HTTP servers support sign-in.");
      return await startFxLogin(runtime, folder, server.name, signal);
    }
    if (request.action === "oauth_complete") {
      if (server.transport !== "http") throw new FxError("Only HTTP servers support sign-in.");
      await completeFxLogin(request.flowId, server.name, folder, signal);
      const inspected = parseInspection(await run(runtime, cwd, ["mcp", "show", server.name, "--json"], signal));
      return !inspected.signIn ? { ...inspected, authLabel: "OAuth (fx)" } : inspected;
    }
    if (request.action === "login") {
      if (server.transport !== "http") throw new FxError("Only HTTP servers support sign-in.");
      await run(runtime, cwd, ["mcp", "login", server.name], signal);
    }
    if (request.action === "inspect" || request.action === "login") {
      const inspected = parseInspection(await run(runtime, cwd, ["mcp", "show", server.name, "--json"], signal));
      return request.action === "login" && !inspected.signIn ? { ...inspected, authLabel: "OAuth (fx)" } : inspected;
    }
    const system = request.systemPrompt?.trim() || undefined;
    const composed = composePrompt(request.prompt, request.history);
    return await askConfiguredServer(runtime.bin, cwd, server.name, composed, signal, onEvent, {
      model: request.model,
      effort: request.effort,
      systemPrompt: system,
      disabledBuiltInTools: request.disabledBuiltInTools,
      env: runtime.env,
    });
  } finally {
    if (!folder) await rm(cwd, { recursive: true, force: true });
  }
}
