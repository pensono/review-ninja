import type { PreviewPage } from "./github/types";

export interface McpServer {
  name: string;
  source: string;
  transport: string;
  status: string;
  preview?: boolean;
}

export interface McpOAuthMetadata {
  issuer?: string;
  authorizationEndpoint: string;
  tokenEndpoint: string;
  registrationEndpoint?: string;
  resource?: string;
  scopes: string[];
  source: string;
}

export interface McpOAuthProbeAttempt {
  step: "probe" | "prm" | "as" | "direct" | "fx";
  method: "GET" | "POST" | "MCP";
  url: string;
  source: "browser" | "server" | "native" | "fx";
  status?: number;
  location?: string;
  outcome: "ok" | "miss" | "error";
  detail: string;
}

export interface McpToolAnnotations {
  title?: string;
  readOnlyHint?: boolean;
  destructiveHint?: boolean;
  idempotentHint?: boolean;
  openWorldHint?: boolean;
}

export interface McpToolInfo {
  name: string;
  title?: string;
  description: string;
  schema?: string;
  outputSchema?: string;
  annotations?: McpToolAnnotations;
}

export interface McpInspection {
  endpoint?: string;
  signIn?: "browser" | "fx";
  browser?: boolean;
  oauth?: McpOAuthMetadata;
  oauthAttempts?: McpOAuthProbeAttempt[];
  authError?: string;
  authId?: string;
  authLabel?: string;
  version?: string;
  tools: McpToolInfo[];
}

export type McpOAuthStartResult =
  | { flowId: string; authorizeUrl: string }
  | { needsClientId: true; oauth?: McpOAuthMetadata; message: string; attempts?: McpOAuthProbeAttempt[] };

export interface FxToolOutputItem {
  type: string;
  text: string;
  mimeType?: string;
  uri?: string;
}

export interface FxToolCall {
  id?: string;
  name: string;
  status: string;
  kind?: string;
  server?: string;
  tool?: string;
  input?: string;
  output?: string;
  outputItems?: FxToolOutputItem[];
  outputTruncated?: boolean;
  error?: string;
  durationMs?: number;
}

export interface FxDebugEvent {
  offsetMs: number;
  direction: string;
  type: string;
  summary: string;
  payload?: string;
}

export interface FxUsage {
  inputTokens?: number;
  outputTokens?: number;
  cacheReadTokens?: number;
  cacheWriteTokens?: number;
}

export interface FxAnswer {
  text: string;
  thinking?: string;
  calls: FxToolCall[];
  events?: FxDebugEvent[];
  usage?: FxUsage;
  stopReason?: string;
  durationMs?: number;
  model?: string;
  systemPrompt?: string;
}

export type FxStreamEvent =
  | { type: "text_delta"; text: string }
  | { type: "thinking_delta"; text: string }
  | { type: "status"; text: string }
  | { type: "tool_call"; call: FxToolCall }
  | { type: "event"; event: FxDebugEvent }
  | { type: "done"; answer: FxAnswer }
  | { type: "error"; error: string };

export interface McpHistoryTurn {
  role: "user" | "assistant";
  text: string;
}

export interface FxModel {
  id: string;
  name: string;
  efforts: string[];
}

export interface FxModelCatalog {
  defaultModel?: string;
  defaultEffort?: string;
  models: FxModel[];
}

export const FX_EFFORT_VALUES = new Set(["auto", "none", "minimal", "low", "medium", "high", "xhigh", "max"]);

export const FX_BUILTIN_TOOLS = [
  "exa_search",
  "web_fetch",
  "shell",
  "read_file",
  "glob_files",
  "grep_files",
  "edit_file",
  "write_file",
  "ask_user_question",
] as const;

export type FxBuiltInTool = (typeof FX_BUILTIN_TOOLS)[number];

export const FX_DEFAULT_DISABLED_BUILTIN_TOOLS: readonly FxBuiltInTool[] = ["exa_search"];

const FX_BUILTIN_TOOL_SET = new Set<string>(FX_BUILTIN_TOOLS);

export function isValidBuiltInTool(value: unknown): value is FxBuiltInTool {
  return typeof value === "string" && FX_BUILTIN_TOOL_SET.has(value);
}

export function isValidModelId(value: unknown): value is string {
  return typeof value === "string" && /^[a-zA-Z0-9][a-zA-Z0-9_./:-]{0,127}$/.test(value);
}

export function isValidEffort(value: unknown): value is string {
  return typeof value === "string" && FX_EFFORT_VALUES.has(value);
}

export const MAX_SYSTEM_PROMPT_LENGTH = 8000;

export type McpRequest =
  | { action: "list" }
  | { action: "models" }
  | { action: "inspect"; server: string; authId?: string }
  | { action: "login"; server: string }
  | { action: "auth"; server: string; method: "bearer"; token: string }
  | { action: "auth"; server: string; method: "header"; headerName: string; headerValue: string }
  | {
      action: "oauth_start";
      server: string;
      oauth?: {
        authorizationEndpoint?: string;
        tokenEndpoint?: string;
        registrationEndpoint?: string;
        issuer?: string;
        resource?: string;
      };
      clientId?: string;
      scopes?: string[];
    }
  | { action: "oauth_complete"; server: string; flowId: string }
  | { action: "logout"; authId?: string; server?: string }
  | {
      action: "ask";
      server: string;
      prompt: string;
      authId?: string;
      history?: McpHistoryTurn[];
      stream?: boolean;
      model?: string;
      effort?: string;
      systemPrompt?: string;
      disabledBuiltInTools?: string[];
    };

/** Use only preview origins, never pass a page's query, credentials or fragment to fx. */
export function previewServer(raw: string): McpServer | null {
  let url: URL;
  try {
    url = new URL(raw);
  } catch {
    return null;
  }
  if (url.username || url.password || !/^https?:$/.test(url.protocol)) return null;
  const local = /^([a-z0-9-]+\.)+(localhost|local)$/.test(url.hostname);
  const deployment = url.protocol === "https:" && !url.port && /^[a-z0-9-]+\.vercel\.app$/.test(url.hostname);
  if (!local && !deployment) return null;
  const path = /^(?:\/[a-zA-Z0-9_-]+)*\/mcp\/?$/i.test(url.pathname) ? url.pathname : "/";
  return {
    name: url.origin + path,
    source: local ? "Portless" : "Deployment",
    transport: "http",
    status: "not_started",
    preview: true,
  };
}

/** Prefer explicit endpoint links, then MCP-named apps, then other branch previews. */
export function previewServers(pages: readonly PreviewPage[]): McpServer[] {
  const hosts = new Map<string, McpServer>();
  for (const page of pages) {
    const server = previewServer(page.url);
    if (!server || page.deploymentReady === false) continue;
    const url = new URL(server.name);
    if (url.pathname !== "/") hosts.delete(url.origin + "/");
    else if ([...hosts.keys()].some((key) => key.startsWith(server.name))) continue;
    hosts.set(server.name, server);
  }
  const rank = (server: McpServer) =>
    (new URL(server.name).pathname !== "/" ? 0 : /mcp[.-]/i.test(server.name) ? 2 : 4) +
    Number(server.source !== "Portless");
  return [...hosts.values()].sort((a, b) => rank(a) - rank(b));
}

export function endpointPaths(url: URL): string[] {
  if (url.pathname !== "/") return [url.pathname];
  return ["/mcp", "/api/mcp", "/"];
}

export type ParsedMcpUrl =
  | { kind: "servers" }
  | { kind: "configured"; name: string }
  | { kind: "preview"; url: string };

export const MCP_SERVERS_URL = "mcp://servers";

export function isMcpUrl(raw: string | null | undefined): boolean {
  return typeof raw === "string" && /^mcp:\/\//i.test(raw.trim());
}

/** Normalizes text typed in the address bar when it uses the `mcp://` scheme. */
export function normalizeMcpAddress(raw: string): string | null {
  const trimmed = raw.trim();
  if (!/^mcp:\/\//i.test(trimmed)) return null;
  const rest = trimmed.slice(6).trim();
  if (!rest || rest === "/" || /^servers\/?$/i.test(rest)) return MCP_SERVERS_URL;
  if (/^fx\//i.test(rest)) {
    const name = rest.slice(3).replace(/^\/+|\/+$/g, "");
    if (!/^[a-zA-Z0-9_][a-zA-Z0-9_.-]*$/.test(name)) return null;
    return `mcp://fx/${name}`;
  }
  if (/^https?:\/\//i.test(rest)) {
    try {
      const inner = new URL(rest);
      return toMcpUrl(inner.href);
    } catch {
      return null;
    }
  }
  try {
    const parsed = new URL(`https://${rest}`);
    const path = parsed.pathname || "/";
    return `mcp://${parsed.host}${path}`;
  } catch {
    return null;
  }
}

export function parseMcpUrl(raw: string): ParsedMcpUrl | null {
  if (!isMcpUrl(raw)) return null;
  const rest = raw.trim().slice(6);
  if (!rest || rest === "/" || /^servers\/?$/i.test(rest)) return { kind: "servers" };
  if (/^https?:\/\//i.test(rest)) {
    const target = previewServer(rest);
    if (target) return { kind: "preview", url: target.name };
    try {
      return { kind: "preview", url: new URL(rest).href };
    } catch {
      return null;
    }
  }
  try {
    const asHttps = new URL(`https://${rest}`);
    const host = asHttps.hostname.toLowerCase();
    if (host === "servers") return { kind: "servers" };
    if (host === "fx") {
      const name = asHttps.pathname.replace(/^\/+|\/+$/g, "");
      if (!/^[a-zA-Z0-9_][a-zA-Z0-9_.-]*$/.test(name)) return { kind: "servers" };
      return { kind: "configured", name };
    }
    const scheme = host === "localhost" || host === "127.0.0.1" || host === "[::1]" ? "http:" : "https:";
    const candidate = `${scheme}//${asHttps.host}${asHttps.pathname || "/"}`;
    const target = previewServer(candidate);
    return { kind: "preview", url: target ? target.name : candidate };
  } catch {
    return { kind: "servers" };
  }
}

export function toMcpUrl(raw?: string | null, pages: readonly PreviewPage[] = []): string {
  if (raw && isMcpUrl(raw)) return normalizeMcpAddress(raw) ?? MCP_SERVERS_URL;
  if (raw) {
    const target = previewServer(raw);
    if (target) {
      const u = new URL(target.name);
      if (u.pathname === "/") {
        const specific = previewServers(pages).find((s) => s.name.startsWith(target.name));
        if (specific) {
          const su = new URL(specific.name);
          return `mcp://${su.host}${su.pathname}`;
        }
      }
      return `mcp://${u.host}${u.pathname}`;
    }
  }
  const first = previewServers(pages)[0];
  if (first) {
    const u = new URL(first.name);
    return `mcp://${u.host}${u.pathname}`;
  }
  return MCP_SERVERS_URL;
}

export function mcpTabTitle(raw: string): string {
  const parsed = parseMcpUrl(raw);
  if (!parsed || parsed.kind === "servers") return "MCP";
  if (parsed.kind === "configured") return `MCP · ${parsed.name}`;
  try {
    const u = new URL(parsed.url);
    return u.pathname && u.pathname !== "/" ? `MCP · ${u.host}${u.pathname}` : `MCP · ${u.host}`;
  } catch {
    return "MCP";
  }
}

export function serverNotice(server: McpServer): string | null {
  switch (server.status) {
    case "not_started":
    case "idle":
    case "ready":
    case "needs_login":
      return null;
    case "waiting_for_approval":
      return `Review .mcp.json first. If you trust this server, run fx mcp approve ${server.name} in the checkout, then refresh.`;
    default:
      return `fx reports: ${server.status.replaceAll("_", " ")}. Check fx mcp list, then refresh.`;
  }
}
