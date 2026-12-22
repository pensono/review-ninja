import "server-only";

import { createHash, randomBytes, timingSafeEqual } from "node:crypto";
import { mkdirSync, readFileSync, renameSync, writeFileSync } from "node:fs";
import { createServer, type Server } from "node:http";
import { homedir } from "node:os";
import path from "node:path";

import type { McpOAuthMetadata, McpOAuthProbeAttempt, McpOAuthStartResult } from "@/lib/mcp-preview";

import { FxError } from "./fx-ask";

export type McpAuth =
  | { type: "bearer"; token: string }
  | { type: "header"; name: string; value: string };

export interface OAuthTokenSet {
  accessToken: string;
  refreshToken?: string;
  expiresAt?: number;
  tokenEndpoint: string;
  clientId: string;
  clientSecret?: string;
  resource?: string;
}

export interface PersistedOAuthSession extends OAuthTokenSet {
  endpoint: string;
  label: string;
  updatedAt: number;
}

export interface StoredAuth {
  endpoint: string;
  auth: McpAuth;
  label: string;
  expiresAt: number;
  oauthKey?: string;
}

interface PendingFlow {
  endpoint: string;
  server: Server;
  waitForCode: Promise<string>;
  cancel: (reason?: Error) => void;
  tokenPublicUrl: string;
  tokenTransportUrl: string;
  redirectUri: string;
  clientId: string;
  clientSecret?: string;
  codeVerifier: string;
  resource?: string;
  expiresAt: number;
}

const AUTH_TTL_MS = 2 * 60 * 60 * 1000;
const PERSISTED_AUTH_TTL_MS = 30 * 24 * 60 * 60 * 1000;
const TOKEN_REFRESH_SKEW_MS = 60 * 1000;
const FLOW_TTL_MS = 5 * 60 * 1000;
const MAX_BODY_BYTES = 64 * 1024;
const RFC6749_ERRORS = new Set([
  "invalid_request",
  "invalid_client",
  "invalid_grant",
  "unauthorized_client",
  "unsupported_grant_type",
]);

const authStore = new Map<string, StoredAuth>();
const pendingFlows = new Map<string, PendingFlow>();

export function normalizeOAuthEndpoint(raw: string): string {
  try {
    const parsed = new URL(raw);
    const pathname = parsed.pathname === "/" ? "/" : parsed.pathname.replace(/\/+$/, "");
    return `${parsed.origin}${pathname}`;
  } catch {
    return raw.trim();
  }
}

function oauthStorePath(): string {
  const override = process.env.REVIEW_NINJA_MCP_OAUTH_PATH?.trim();
  if (override) return override;
  return path.join(homedir(), ".review-ninja", "mcp-oauth.json");
}

function readPersistedSessions(): Record<string, PersistedOAuthSession> {
  try {
    const raw = readFileSync(oauthStorePath(), "utf8");
    const parsed = JSON.parse(raw) as { version?: unknown; sessions?: unknown } | null;
    if (!parsed || typeof parsed !== "object" || !parsed.sessions || typeof parsed.sessions !== "object") {
      return {};
    }
    const out: Record<string, PersistedOAuthSession> = {};
    for (const [key, value] of Object.entries(parsed.sessions as Record<string, unknown>)) {
      if (!value || typeof value !== "object") continue;
      const obj = value as Record<string, unknown>;
      if (
        typeof obj.endpoint !== "string" || !obj.endpoint ||
        typeof obj.accessToken !== "string" || !obj.accessToken ||
        typeof obj.tokenEndpoint !== "string" || !obj.tokenEndpoint ||
        typeof obj.clientId !== "string" || !obj.clientId
      ) {
        continue;
      }
      const normKey = normalizeOAuthEndpoint(obj.endpoint || key);
      out[normKey] = {
        endpoint: obj.endpoint,
        accessToken: obj.accessToken,
        refreshToken: typeof obj.refreshToken === "string" && obj.refreshToken ? obj.refreshToken : undefined,
        expiresAt: typeof obj.expiresAt === "number" && Number.isFinite(obj.expiresAt) ? obj.expiresAt : undefined,
        tokenEndpoint: obj.tokenEndpoint,
        clientId: obj.clientId,
        clientSecret: typeof obj.clientSecret === "string" && obj.clientSecret ? obj.clientSecret : undefined,
        resource: typeof obj.resource === "string" && obj.resource ? obj.resource : undefined,
        label: typeof obj.label === "string" && obj.label ? obj.label : "OAuth",
        updatedAt: typeof obj.updatedAt === "number" && Number.isFinite(obj.updatedAt) ? obj.updatedAt : Date.now(),
      };
    }
    return out;
  } catch {
    return {};
  }
}

function writePersistedSessions(sessions: Record<string, PersistedOAuthSession>): void {
  const filePath = oauthStorePath();
  try {
    mkdirSync(path.dirname(filePath), { recursive: true, mode: 0o700 });
    const tmpPath = `${filePath}.${process.pid}.${randomBytes(6).toString("hex")}.tmp`;
    writeFileSync(tmpPath, JSON.stringify({ version: 1, sessions }, null, 2), { mode: 0o600 });
    renameSync(tmpPath, filePath);
  } catch {
    // Non-fatal: in-memory session still works even if the filesystem is read-only.
  }
}

function upsertMemoryAuthForOAuth(session: PersistedOAuthSession): string {
  pruneAuthStore();
  const key = normalizeOAuthEndpoint(session.endpoint);
  for (const [id, entry] of authStore) {
    if (entry.oauthKey === key) {
      authStore.set(id, {
        endpoint: session.endpoint,
        auth: { type: "bearer", token: session.accessToken },
        label: session.label,
        expiresAt: Date.now() + PERSISTED_AUTH_TTL_MS,
        oauthKey: key,
      });
      return id;
    }
  }
  const id = randomBytes(24).toString("base64url");
  authStore.set(id, {
    endpoint: session.endpoint,
    auth: { type: "bearer", token: session.accessToken },
    label: session.label,
    expiresAt: Date.now() + PERSISTED_AUTH_TTL_MS,
    oauthKey: key,
  });
  return id;
}

export function savePersistedOAuthSession(
  endpoint: string,
  tokens: OAuthTokenSet,
  label = "OAuth",
): { authId: string; session: PersistedOAuthSession } {
  const norm = normalizeOAuthEndpoint(endpoint);
  const session: PersistedOAuthSession = {
    endpoint: norm,
    accessToken: tokens.accessToken,
    refreshToken: tokens.refreshToken,
    expiresAt: tokens.expiresAt,
    tokenEndpoint: tokens.tokenEndpoint,
    clientId: tokens.clientId,
    clientSecret: tokens.clientSecret,
    resource: tokens.resource,
    label,
    updatedAt: Date.now(),
  };
  const sessions = readPersistedSessions();
  sessions[norm] = session;
  writePersistedSessions(sessions);
  const authId = upsertMemoryAuthForOAuth(session);
  return { authId, session };
}

export function getPersistedOAuthSession(endpoint: string): PersistedOAuthSession | undefined {
  const sessions = readPersistedSessions();
  return sessions[normalizeOAuthEndpoint(endpoint)];
}

export function findPersistedOAuthSession(
  url: URL,
  candidatePaths: string[],
): { authId: string; session: PersistedOAuthSession } | undefined {
  const sessions = readPersistedSessions();
  const exactKey = normalizeOAuthEndpoint(url.href);
  const exact = sessions[exactKey];
  if (exact) {
    return { authId: upsertMemoryAuthForOAuth(exact), session: exact };
  }
  if (url.pathname === "/") {
    for (const candidate of candidatePaths) {
      const key = normalizeOAuthEndpoint(`${url.origin}${candidate}`);
      const hit = sessions[key];
      if (hit) {
        return { authId: upsertMemoryAuthForOAuth(hit), session: hit };
      }
    }
  }
  return undefined;
}

export function deletePersistedOAuthSession(endpoint: string): void {
  const key = normalizeOAuthEndpoint(endpoint);
  for (const [id, entry] of authStore) {
    if (entry.oauthKey === key || normalizeOAuthEndpoint(entry.endpoint) === key) {
      authStore.delete(id);
    }
  }
  const sessions = readPersistedSessions();
  if (key in sessions) {
    delete sessions[key];
    writePersistedSessions(sessions);
  }
}

export function isOAuthSessionExpiring(session: PersistedOAuthSession): boolean {
  return typeof session.expiresAt === "number" && session.expiresAt <= Date.now() + TOKEN_REFRESH_SKEW_MS;
}

export async function refreshOAuthSession(
  session: PersistedOAuthSession,
  publicUrl: URL,
  transportOrigin: string,
  signal: AbortSignal,
): Promise<{ authId: string; session: PersistedOAuthSession } | null> {
  if (!session.refreshToken) return null;
  const allowLoopback = transportOrigin.startsWith("http://");
  const tokenUrl = isSafeOAuthUrl(session.tokenEndpoint, allowLoopback);
  if (!tokenUrl) return null;
  const tokenTransportUrl = mapOrigin(tokenUrl, publicUrl.origin, transportOrigin);

  const form = new URLSearchParams({
    grant_type: "refresh_token",
    refresh_token: session.refreshToken,
    client_id: session.clientId,
  });
  if (session.clientSecret) form.set("client_secret", session.clientSecret);
  if (session.resource) form.set("resource", session.resource);

  try {
    const response = await fetch(tokenTransportUrl, {
      method: "POST",
      headers: { "Content-Type": "application/x-www-form-urlencoded", Accept: "application/json" },
      body: form.toString(),
      signal: AbortSignal.any([signal, AbortSignal.timeout(15_000)]),
    });
    const data = (await response.json().catch(() => null)) as {
      access_token?: unknown;
      refresh_token?: unknown;
      expires_in?: unknown;
    } | null;
    if (!response.ok || typeof data?.access_token !== "string" || !data.access_token) {
      return null;
    }
    const expiresIn = typeof data.expires_in === "number" && Number.isFinite(data.expires_in) && data.expires_in > 0
      ? data.expires_in
      : undefined;
    const rotatedRefresh = typeof data.refresh_token === "string" && data.refresh_token
      ? data.refresh_token
      : session.refreshToken;
    return savePersistedOAuthSession(
      session.endpoint,
      {
        accessToken: data.access_token,
        refreshToken: rotatedRefresh,
        expiresAt: expiresIn ? Date.now() + expiresIn * 1000 : undefined,
        tokenEndpoint: session.tokenEndpoint,
        clientId: session.clientId,
        clientSecret: session.clientSecret,
        resource: session.resource,
      },
      session.label,
    );
  } catch {
    return null;
  }
}

export function validateAuth(input: McpAuth): { auth: McpAuth; label: string } {
  if (input.type === "bearer") {
    const token = input.token.trim();
    if (!token || /[\r\n]/.test(token)) throw new FxError("Enter a valid Bearer token.");
    return { auth: { type: "bearer", token }, label: "Bearer token" };
  }
  const name = input.name.trim();
  const value = input.value.trim();
  if (!/^[!#$%&'*+\-.^_`|~0-9A-Za-z]+$/.test(name)) throw new FxError("Enter a valid HTTP header name.");
  if (!value || /[\r\n]/.test(value)) throw new FxError("Enter a valid header value.");
  if (name.toLowerCase() === "authorization") {
    if (/^bearer\s+/i.test(value)) {
      const token = value.replace(/^bearer\s+/i, "").trim();
      if (!token) throw new FxError("Enter a valid Bearer token.");
      return { auth: { type: "bearer", token }, label: "Bearer token" };
    }
    throw new FxError(
      "fx only supports Bearer tokens in the Authorization header. Use Bearer token or another header name such as X-API-Key.",
    );
  }
  return { auth: { type: "header", name, value }, label: name };
}

export function authToRequestHeaders(auth?: McpAuth): { name: string; value: string }[] {
  if (!auth) return [];
  if (auth.type === "bearer") return [{ name: "Authorization", value: `Bearer ${auth.token}` }];
  return [{ name: auth.name, value: auth.value }];
}

function pruneAuthStore() {
  const now = Date.now();
  for (const [id, entry] of authStore) {
    if (entry.expiresAt <= now) authStore.delete(id);
  }
  while (authStore.size > 64) {
    const first = authStore.keys().next().value;
    if (!first) break;
    authStore.delete(first);
  }
}

export function storeMcpAuth(endpoint: string, auth: McpAuth, label: string): string {
  pruneAuthStore();
  const id = randomBytes(24).toString("base64url");
  authStore.set(id, { endpoint, auth, label, expiresAt: Date.now() + AUTH_TTL_MS });
  return id;
}

export function getMcpAuth(authId: string | undefined, endpoint: string): StoredAuth | undefined {
  if (!authId) return undefined;
  pruneAuthStore();
  const entry = authStore.get(authId);
  if (!entry) return undefined;
  if (normalizeOAuthEndpoint(entry.endpoint) !== normalizeOAuthEndpoint(endpoint)) return undefined;
  if (entry.oauthKey) {
    const persisted = getPersistedOAuthSession(entry.oauthKey);
    if (!persisted) {
      authStore.delete(authId);
      return undefined;
    }
    const updated: StoredAuth = {
      ...entry,
      endpoint: persisted.endpoint,
      auth: { type: "bearer", token: persisted.accessToken },
      label: persisted.label,
    };
    authStore.set(authId, updated);
    return updated;
  }
  return entry;
}

export function deleteMcpAuth(authId?: string, endpoint?: string): void {
  let oauthKey: string | undefined;
  if (authId) {
    const entry = authStore.get(authId);
    oauthKey = entry?.oauthKey;
    authStore.delete(authId);
  }
  if (oauthKey) deletePersistedOAuthSession(oauthKey);
  if (endpoint) deletePersistedOAuthSession(endpoint);
}

function isLinkLocal(host: string): boolean {
  return host.startsWith("169.254.") || host.startsWith("fe80:") || host.startsWith("[fe80:");
}

function isPrivateHost(host: string): boolean {
  const bare = host.replace(/^\[|\]$/g, "");
  if (isLinkLocal(bare) || bare === "0.0.0.0" || bare.endsWith(".local")) return true;
  if (bare.startsWith("10.") || bare.startsWith("192.168.") || bare.startsWith("127.")) return true;
  if (bare.startsWith("172.")) {
    const second = Number(bare.split(".")[1]);
    if (second >= 16 && second <= 31) return true;
  }
  if ((bare.startsWith("fc") || bare.startsWith("fd")) && bare.includes(":")) return true;
  return false;
}

export function isSafeOAuthUrl(raw: string, allowLoopback: boolean): URL | null {
  let url: URL;
  try {
    url = new URL(raw);
  } catch {
    return null;
  }
  if (url.username || url.password || url.hash) return null;
  const host = url.hostname.toLowerCase();
  const loopback =
    host === "127.0.0.1" || host === "localhost" || host === "::1" || host === "[::1]" || /^([a-z0-9-]+\.)+localhost$/.test(host);
  if (url.protocol === "https:") {
    if (!allowLoopback && (loopback || isPrivateHost(host))) return null;
    return isLinkLocal(host) ? null : url;
  }
  if (url.protocol === "http:" && allowLoopback && loopback) return url;
  return null;
}

export function extractAuthorizeUrl(text: string): string | null {
  for (const line of text.split(/\r?\n/)) {
    for (const rawToken of line.split(/\s+/)) {
      const token = rawToken.replace(/^[<>"'()[\].,;]+|[<>"'()[\].,;]+$/g, "");
      if (!token.startsWith("https://") && !token.startsWith("http://")) continue;
      const safe = isSafeOAuthUrl(token, true);
      if (safe) return safe.href;
    }
  }
  return null;
}

function mapOrigin(url: URL, fromOrigin: string, toOrigin: string): string {
  if (fromOrigin === toOrigin || url.origin !== fromOrigin) return url.href;
  return `${toOrigin}${url.pathname}${url.search}`;
}

export function parseWwwAuthenticate(header: string): Record<string, string> {
  const out: Record<string, string> = {};
  const pattern = /([a-zA-Z0-9_-]+)\s*=\s*(?:"([^"]*)"|([^\s,]+))/g;
  let match: RegExpExecArray | null;
  while ((match = pattern.exec(header)) !== null) {
    const key = match[1].toLowerCase();
    if (!(key in out)) out[key] = match[2] ?? match[3] ?? "";
  }
  return out;
}

async function readBoundedText(response: Response): Promise<string | null> {
  const reader = response.body?.getReader();
  if (!reader) return "";
  let total = 0;
  const chunks: Uint8Array[] = [];
  try {
    for (;;) {
      const { value, done } = await reader.read();
      if (done) break;
      total += value.byteLength;
      if (total > MAX_BODY_BYTES) return null;
      chunks.push(value);
    }
    return Buffer.concat(chunks).toString("utf8");
  } finally {
    await reader.cancel().catch(() => {});
  }
}

type ProbeOutcome =
  | { ok: true; status: number; headers: Headers; text: string }
  | { ok: false; error: string };

async function probeRequest(
  method: "GET" | "POST",
  url: string,
  signal: AbortSignal,
  headers: Record<string, string> = {},
  body?: string,
): Promise<ProbeOutcome> {
  try {
    const timeout = AbortSignal.timeout(2500);
    const response = await fetch(url, {
      method,
      headers: { Accept: "application/json", ...headers },
      body,
      redirect: "manual",
      cache: "no-store",
      signal: AbortSignal.any([signal, timeout]),
    });
    const text = await readBoundedText(response);
    if (text === null) {
      return { ok: false, error: `HTTP ${response.status} response exceeded ${MAX_BODY_BYTES / 1024} KB` };
    }
    return { ok: true, status: response.status, headers: response.headers, text };
  } catch (err) {
    return { ok: false, error: err instanceof Error ? err.message : String(err) };
  }
}

async function fetchJson<T>(
  step: McpOAuthProbeAttempt["step"],
  publicUrl: string,
  fetchUrl: string,
  signal: AbortSignal,
  attempts: McpOAuthProbeAttempt[],
): Promise<T | null> {
  const reply = await probeRequest("GET", fetchUrl, signal);
  if (!reply.ok) {
    attempts.push({ step, method: "GET", url: publicUrl, source: "server", outcome: "error", detail: reply.error });
    return null;
  }
  if (reply.status >= 300 && reply.status < 400) {
    const location = reply.headers.get("location") ?? undefined;
    const detail = location ? `HTTP ${reply.status} redirect → ${location}` : `HTTP ${reply.status} redirect`;
    attempts.push({ step, method: "GET", url: publicUrl, source: "server", status: reply.status, location, outcome: "error", detail });
    return null;
  }
  if (reply.status !== 200) {
    attempts.push({ step, method: "GET", url: publicUrl, source: "server", status: reply.status, outcome: "miss", detail: `HTTP ${reply.status}` });
    return null;
  }
  try {
    return JSON.parse(reply.text) as T;
  } catch {
    const contentType = (reply.headers.get("content-type") ?? "").split(";")[0]?.trim() || "non-JSON";
    attempts.push({
      step,
      method: "GET",
      url: publicUrl,
      source: "server",
      status: reply.status,
      outcome: "miss",
      detail: `HTTP 200 (${contentType} — not valid JSON)`,
    });
    return null;
  }
}

export interface OAuthDiscoveryReport {
  metadata?: McpOAuthMetadata;
  attempts: McpOAuthProbeAttempt[];
  message: string;
}

/** Summarizes what OAuth discovery tried and highlights the clearest root cause (redirects, CORS, non-JSON, etc.). */
export function formatOAuthDiscoveryFailure(attempts: readonly McpOAuthProbeAttempt[]): string {
  if (attempts.length === 0) {
    return "No OAuth endpoints found at common /.well-known/ paths. Enter OAuth URLs below or choose another method.";
  }
  const ssoRedirect = attempts.find((a) => {
    const loc = (a.location ?? "").toLowerCase();
    const det = a.detail.toLowerCase();
    return (
      loc.includes("vercel.com/sso-api") ||
      loc.includes("/login") ||
      det.includes("deployment protection") ||
      det.includes("opaque redirect")
    );
  });
  const corsError = attempts.find((a) => a.detail.toLowerCase().includes("cors"));
  const anyRedirect = attempts.find((a) => (a.status ?? 0) >= 300 && (a.status ?? 0) < 400);

  const wellKnownAttempts = attempts.filter((a) => a.step === "prm" || a.step === "as");
  const allWellKnown401 = wellKnownAttempts.length > 0 && wellKnownAttempts.every((a) => a.status === 401);

  let headline: string;
  if (ssoRedirect) {
    const target = ssoRedirect.location ? ` → ${ssoRedirect.location}` : "";
    headline = `OAuth discovery was blocked by a login redirect on ${ssoRedirect.url}${target}. Sign in to the preview site in your browser first, then retry OAuth.`;
  } else if (corsError) {
    headline = `Browser OAuth discovery failed on ${corsError.url}: ${corsError.detail}.`;
  } else if (allWellKnown401) {
    headline = "All /.well-known/ OAuth probes returned HTTP 401 without a WWW-Authenticate header — the preview is likely behind Deployment Protection. Open the preview tab and sign in first, then retry OAuth.";
  } else if (anyRedirect) {
    const target = anyRedirect.location ? ` → ${anyRedirect.location}` : "";
    headline = `OAuth discovery hit HTTP ${anyRedirect.status ?? 302} redirect on ${anyRedirect.url}${target}.`;
  } else {
    headline = `No OAuth endpoints found after checking ${attempts.length} URL${attempts.length === 1 ? "" : "s"}.`;
  }

  const lines = attempts.slice(0, 10).map((a) => {
    const loc = a.location ? ` → ${a.location}` : "";
    return `• [${a.source}] ${a.method} ${a.url} — ${a.detail}${loc && !a.detail.includes(loc) ? loc : ""}`;
  });
  const extra = attempts.length > 10 ? `\n• …and ${attempts.length - 10} more (see Trace for full list)` : "";
  return `${headline}\n\nTried:\n${lines.join("\n")}${extra}`;
}

/** Autodetects common MCP OAuth endpoints (RFC 9728, RFC 8414, OIDC, and direct fallback). */
export async function detectOAuth(
  publicUrl: URL,
  transportOrigin: string,
  signal: AbortSignal,
): Promise<McpOAuthMetadata | undefined> {
  return (await detectOAuthReport(publicUrl, transportOrigin, signal)).metadata;
}

/** Autodetects MCP OAuth endpoints while capturing every probed URL and failure reason for diagnostics. */
export async function detectOAuthReport(
  publicUrl: URL,
  transportOrigin: string,
  signal: AbortSignal,
): Promise<OAuthDiscoveryReport> {
  const publicOrigin = publicUrl.origin;
  const allowLoopback = transportOrigin.startsWith("http://");
  const attempts: McpOAuthProbeAttempt[] = [];

  // 1. Probe MCP endpoint for HTTP 401 WWW-Authenticate hints.
  let wwwParams: Record<string, string> = {};
  const probe = await probeRequest("POST", `${transportOrigin}${publicUrl.pathname}`, signal, {
    "Content-Type": "application/json",
  });
  if (!probe.ok) {
    attempts.push({ step: "probe", method: "POST", url: publicUrl.href, source: "server", outcome: "error", detail: probe.error });
  } else if (probe.status >= 300 && probe.status < 400) {
    const location = probe.headers.get("location") ?? undefined;
    const detail = location ? `HTTP ${probe.status} redirect → ${location}` : `HTTP ${probe.status} redirect`;
    attempts.push({ step: "probe", method: "POST", url: publicUrl.href, source: "server", status: probe.status, location, outcome: "error", detail });
  } else {
    const www = probe.headers.get("www-authenticate");
    if (www) wwwParams = parseWwwAuthenticate(www);
    attempts.push({
      step: "probe",
      method: "POST",
      url: publicUrl.href,
      source: "server",
      status: probe.status,
      outcome: www ? "ok" : "miss",
      detail: www ? `HTTP ${probe.status} with WWW-Authenticate header` : `HTTP ${probe.status} (no WWW-Authenticate header)`,
    });
  }
  const headerScopes = (wwwParams.scope ?? "").split(/\s+/).filter(Boolean);

  // 2. RFC 9728 Protected Resource Metadata.
  const trimmedPath = publicUrl.pathname === "/" ? "" : publicUrl.pathname.replace(/\/+$/, "");
  const prmCandidates: string[] = [];
  if (wwwParams.resource_metadata && isSafeOAuthUrl(wwwParams.resource_metadata, allowLoopback)) {
    prmCandidates.push(wwwParams.resource_metadata);
  }
  if (trimmedPath) prmCandidates.push(`${publicOrigin}/.well-known/oauth-protected-resource${trimmedPath}`);
  prmCandidates.push(`${publicOrigin}/.well-known/oauth-protected-resource`);
  prmCandidates.push(`${publicOrigin}/api/auth/.well-known/oauth-protected-resource`);

  let prm: { resource?: string; authorization_servers?: string[]; scopes_supported?: string[] } | undefined;
  for (const candidate of new Set(prmCandidates)) {
    const data = await fetchJson<{ resource?: unknown; authorization_servers?: unknown; scopes_supported?: unknown }>(
      "prm",
      candidate,
      mapOrigin(new URL(candidate), publicOrigin, transportOrigin),
      signal,
      attempts,
    );
    if (!data || typeof data !== "object") continue;
    const servers = Array.isArray(data.authorization_servers)
      ? data.authorization_servers.filter((s): s is string => typeof s === "string")
      : [];
    const resource = typeof data.resource === "string" ? data.resource : undefined;
    const scopesSupported = Array.isArray(data.scopes_supported)
      ? data.scopes_supported.filter((s): s is string => typeof s === "string")
      : [];
    if (servers.length > 0 || resource) {
      prm = { resource, authorization_servers: servers, scopes_supported: scopesSupported };
      attempts.push({
        step: "prm",
        method: "GET",
        url: candidate,
        source: "server",
        status: 200,
        outcome: "ok",
        detail: `Found PRM (${servers.length} authorization server${servers.length === 1 ? "" : "s"})`,
      });
      break;
    }
    attempts.push({
      step: "prm",
      method: "GET",
      url: candidate,
      source: "server",
      status: 200,
      outcome: "miss",
      detail: "HTTP 200, JSON missing authorization_servers and resource",
    });
  }

  // 3. RFC 8414 Authorization Server Metadata & OpenID Connect Discovery.
  const issuers: URL[] = [];
  for (const raw of prm?.authorization_servers ?? []) {
    const parsed = isSafeOAuthUrl(raw, allowLoopback);
    if (parsed) issuers.push(parsed);
  }
  issuers.push(new URL(publicOrigin));

  const seenIssuers = new Set<string>();
  for (const issuerUrl of issuers) {
    if (seenIssuers.has(issuerUrl.href)) continue;
    seenIssuers.add(issuerUrl.href);
    const issuerOrigin = issuerUrl.origin;
    const issuerPath = issuerUrl.pathname === "/" ? "" : issuerUrl.pathname.replace(/\/+$/, "");
    const candidates: { url: string; source: string }[] = [];
    if (issuerPath) {
      candidates.push({
        url: `${issuerOrigin}/.well-known/oauth-authorization-server${issuerPath}`,
        source: prm ? "RFC 9728" : "RFC 8414",
      });
      candidates.push({
        url: `${issuerOrigin}/.well-known/openid-configuration${issuerPath}`,
        source: prm ? "RFC 9728" : "OpenID Connect",
      });
      candidates.push({
        url: `${issuerOrigin}${issuerPath}/.well-known/openid-configuration`,
        source: prm ? "RFC 9728" : "OpenID Connect",
      });
    }
    candidates.push({
      url: `${issuerOrigin}/.well-known/oauth-authorization-server`,
      source: prm ? "RFC 9728" : "RFC 8414",
    });
    candidates.push({
      url: `${issuerOrigin}/.well-known/openid-configuration`,
      source: prm ? "RFC 9728" : "OpenID Connect",
    });
    if (issuerOrigin === publicOrigin) {
      candidates.push({
        url: `${issuerOrigin}/api/auth/.well-known/oauth-authorization-server`,
        source: prm ? "RFC 9728" : "RFC 8414",
      });
      candidates.push({
        url: `${issuerOrigin}/api/auth/.well-known/openid-configuration`,
        source: prm ? "RFC 9728" : "OpenID Connect",
      });
    }

    for (const candidate of candidates) {
      const meta = await fetchJson<{
        issuer?: unknown;
        authorization_endpoint?: unknown;
        token_endpoint?: unknown;
        registration_endpoint?: unknown;
        scopes_supported?: unknown;
      }>("as", candidate.url, mapOrigin(new URL(candidate.url), publicOrigin, transportOrigin), signal, attempts);
      if (!meta || typeof meta !== "object") continue;
      const authUrl = typeof meta.authorization_endpoint === "string" ? isSafeOAuthUrl(meta.authorization_endpoint, allowLoopback) : null;
      const tokenUrl = typeof meta.token_endpoint === "string" ? isSafeOAuthUrl(meta.token_endpoint, allowLoopback) : null;
      if (!authUrl || !tokenUrl) {
        attempts.push({
          step: "as",
          method: "GET",
          url: candidate.url,
          source: "server",
          status: 200,
          outcome: "miss",
          detail: "HTTP 200, missing valid authorization_endpoint or token_endpoint",
        });
        continue;
      }
      const regUrl =
        typeof meta.registration_endpoint === "string"
          ? isSafeOAuthUrl(meta.registration_endpoint, allowLoopback)
          : null;
      const asScopes = Array.isArray(meta.scopes_supported)
        ? meta.scopes_supported.filter((s): s is string => typeof s === "string")
        : [];
      const prmScopes = prm?.scopes_supported ?? [];
      const scopes =
        headerScopes.length > 0
          ? headerScopes
          : prmScopes.length > 0
            ? prmScopes
            : asScopes.includes("offline_access")
              ? ["offline_access"]
              : [];
      attempts.push({
        step: "as",
        method: "GET",
        url: candidate.url,
        source: "server",
        status: 200,
        outcome: "ok",
        detail: `Found ${candidate.source} metadata`,
      });
      return {
        metadata: {
          issuer: typeof meta.issuer === "string" ? meta.issuer : undefined,
          authorizationEndpoint: mapOrigin(authUrl, transportOrigin, publicOrigin),
          tokenEndpoint: mapOrigin(tokenUrl, transportOrigin, publicOrigin),
          registrationEndpoint: regUrl ? mapOrigin(regUrl, transportOrigin, publicOrigin) : undefined,
          resource: prm?.resource,
          scopes,
          source: candidate.source,
        },
        attempts,
        message: "",
      };
    }
  }

  // 4. Direct OAuth endpoint fallback verified by RFC 6749 token error JSON.
  const directPairs = [
    { auth: "/authorize", token: "/token", register: "/register" },
    { auth: "/oauth/authorize", token: "/oauth/token", register: "/oauth/register" },
    { auth: "/oauth2/authorize", token: "/oauth2/token", register: "/oauth2/register" },
    { auth: "/api/oauth/authorize", token: "/api/oauth/token", register: "/api/oauth/register" },
    { auth: "/api/auth/oauth2/authorize", token: "/api/auth/oauth2/token", register: "/api/auth/oauth2/register" },
  ];
  for (const pair of directPairs) {
    const publicTokenUrl = `${publicOrigin}${pair.token}`;
    const reply = await probeRequest(
      "POST",
      `${transportOrigin}${pair.token}`,
      signal,
      { "Content-Type": "application/x-www-form-urlencoded" },
      "",
    );
    if (!reply.ok) {
      attempts.push({ step: "direct", method: "POST", url: publicTokenUrl, source: "server", outcome: "error", detail: reply.error });
      continue;
    }
    if (reply.status >= 300 && reply.status < 400) {
      const location = reply.headers.get("location") ?? undefined;
      const detail = location ? `HTTP ${reply.status} redirect → ${location}` : `HTTP ${reply.status} redirect`;
      attempts.push({ step: "direct", method: "POST", url: publicTokenUrl, source: "server", status: reply.status, location, outcome: "error", detail });
      continue;
    }
    if (reply.status !== 400 && reply.status !== 401) {
      attempts.push({ step: "direct", method: "POST", url: publicTokenUrl, source: "server", status: reply.status, outcome: "miss", detail: `HTTP ${reply.status}` });
      continue;
    }
    try {
      const parsed = JSON.parse(reply.text) as { error?: unknown };
      if (typeof parsed.error === "string" && RFC6749_ERRORS.has(parsed.error)) {
        attempts.push({ step: "direct", method: "POST", url: publicTokenUrl, source: "server", status: reply.status, outcome: "ok", detail: `Direct token endpoint (${parsed.error})` });
        return {
          metadata: {
            issuer: publicOrigin,
            authorizationEndpoint: `${publicOrigin}${pair.auth}`,
            tokenEndpoint: `${publicOrigin}${pair.token}`,
            registrationEndpoint: `${publicOrigin}${pair.register}`,
            resource: prm?.resource,
            scopes: headerScopes,
            source: "Direct endpoint",
          },
          attempts,
          message: "",
        };
      }
    } catch {
      // Not JSON — ignore SPA or plain error pages.
    }
    attempts.push({ step: "direct", method: "POST", url: publicTokenUrl, source: "server", status: reply.status, outcome: "miss", detail: `HTTP ${reply.status} (not an RFC 6749 JSON error)` });
  }

  return { metadata: undefined, attempts, message: formatOAuthDiscoveryFailure(attempts) };
}

/**
 * Probes an MCP endpoint directly with the given auth after `fx` reports HTTP 401 so we can surface
 * the exact status, `WWW-Authenticate` error, redirect `Location`, and error body snippet.
 */
export async function diagnoseAuthRejection(
  publicUrl: URL,
  transportOrigin: string,
  auth: McpAuth,
  signal: AbortSignal,
): Promise<{ summary: string; attempts: McpOAuthProbeAttempt[] }> {
  const headers: Record<string, string> = {
    "Content-Type": "application/json",
    Accept: "application/json, text/event-stream",
  };
  if (auth.type === "bearer") {
    headers.Authorization = `Bearer ${auth.token}`;
  } else {
    headers[auth.name] = auth.value;
  }
  const initBody = JSON.stringify({
    jsonrpc: "2.0",
    id: 1,
    method: "initialize",
    params: { protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "Review Ninja", version: "1.0" } },
  });
  const reply = await probeRequest("POST", `${transportOrigin}${publicUrl.pathname}`, signal, headers, initBody);
  if (!reply.ok) {
    const msg = `POST ${publicUrl.href} failed: ${reply.error}`;
    return {
      summary: msg,
      attempts: [{ step: "probe", method: "POST", url: publicUrl.href, source: "server", outcome: "error", detail: msg }],
    };
  }
  const { status, text } = reply;
  const www = reply.headers.get("www-authenticate");
  const location = reply.headers.get("location") ?? undefined;
  const vercelErr = reply.headers.get("x-vercel-error");
  const contentType = (reply.headers.get("content-type") ?? "").split(";")[0]?.trim() ?? "";
  const compact = text.slice(0, 512).replace(/\s+/g, " ").trim();
  const snippet = compact.length > 180 ? `${compact.slice(0, 180)}…` : compact;

  const detailParts = [`HTTP ${status}`];
  if (location) detailParts.push(`redirect → ${location}`);
  if (www) detailParts.push(`WWW-Authenticate: ${www}`);
  if (vercelErr) detailParts.push(`x-vercel-error: ${vercelErr}`);
  if (contentType) detailParts.push(contentType);
  if (snippet && !contentType.toLowerCase().includes("html")) detailParts.push(`body: ${snippet}`);

  let summary: string;
  if (www) {
    const params = parseWwwAuthenticate(www);
    if (params.error) {
      const desc = params.error_description ? ` — ${params.error_description}` : "";
      summary = `MCP server rejected the token (HTTP ${status}: ${params.error}${desc}).`;
    } else {
      summary = `MCP server returned HTTP ${status} with WWW-Authenticate: ${www}.`;
    }
  } else if (status >= 300 && status < 400 && location) {
    summary = `MCP endpoint redirected (HTTP ${status} → ${location}) instead of accepting the token.`;
  } else if (status === 401 && contentType.toLowerCase().includes("html")) {
    summary = "MCP endpoint returned HTTP 401 HTML without WWW-Authenticate — likely Deployment Protection or an upstream proxy rejecting the request.";
  } else if (snippet && !contentType.toLowerCase().includes("html")) {
    summary = `MCP endpoint returned HTTP ${status}: ${snippet}`;
  } else {
    summary = `MCP endpoint returned HTTP ${status} without a WWW-Authenticate header (likely Deployment Protection or missing server-side token support).`;
  }

  return {
    summary,
    attempts: [
      {
        step: "probe",
        method: "POST",
        url: publicUrl.href,
        source: "server",
        status,
        location,
        outcome: "error",
        detail: detailParts.join(" · "),
      },
    ],
  };
}

function extractHtmlTitle(html: string): string | null {
  const match = html.match(/<title[^>]*>([\s\S]*?)<\/title>/i);
  if (!match) return null;
  const cleaned = match[1].replace(/<[^>]+>/g, "").replace(/\s+/g, " ").trim();
  return cleaned ? cleaned.slice(0, 120) : null;
}

/**
 * Probes an MCP endpoint directly with a JSON-RPC `initialize` POST after `fx` fails its handshake so we can
 * surface exact HTTP status, redirects, `x-vercel-error`, `WWW-Authenticate`, and response snippet.
 */
export async function diagnoseHandshakeFailure(
  publicUrl: URL,
  transportOrigin: string,
  auth: McpAuth | undefined,
  signal: AbortSignal,
): Promise<{ summary: string; attempt: McpOAuthProbeAttempt }> {
  const headers: Record<string, string> = {
    "Content-Type": "application/json",
    Accept: "application/json, text/event-stream",
  };
  if (auth?.type === "bearer") {
    headers.Authorization = `Bearer ${auth.token}`;
  } else if (auth?.type === "header") {
    headers[auth.name] = auth.value;
  }
  const initBody = JSON.stringify({
    jsonrpc: "2.0",
    id: 1,
    method: "initialize",
    params: { protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "Review Ninja", version: "1.0" } },
  });
  const reply = await probeRequest("POST", `${transportOrigin}${publicUrl.pathname}`, signal, headers, initBody);
  if (!reply.ok) {
    const msg = `POST failed: ${reply.error}`;
    return {
      summary: msg,
      attempt: { step: "probe", method: "POST", url: publicUrl.href, source: "server", outcome: "error", detail: msg },
    };
  }
  const { status, text } = reply;
  const www = reply.headers.get("www-authenticate");
  const location = reply.headers.get("location") ?? undefined;
  const vercelErr = reply.headers.get("x-vercel-error");
  const contentType = (reply.headers.get("content-type") ?? "").split(";")[0]?.trim() ?? "";
  const sample = text.slice(0, 2048);
  const trimmedLower = sample.trim().toLowerCase();
  const isHtml = contentType.toLowerCase().includes("html")
    || trimmedLower.startsWith("<!doctype")
    || trimmedLower.startsWith("<html");
  const htmlTitle = isHtml ? extractHtmlTitle(sample) : null;
  const compact = sample.slice(0, 512).replace(/\s+/g, " ").trim();
  const snippet = compact.length > 220 ? `${compact.slice(0, 220)}…` : compact;

  const detailParts = [`HTTP ${status}`];
  if (location) detailParts.push(`redirect → ${location}`);
  if (www) detailParts.push(`WWW-Authenticate: ${www}`);
  if (vercelErr) detailParts.push(`x-vercel-error: ${vercelErr}`);
  if (contentType) detailParts.push(contentType);
  if (htmlTitle) detailParts.push(`title: ${htmlTitle}`);
  else if (snippet && !isHtml) detailParts.push(`body: ${snippet}`);

  let summary: string;
  if (vercelErr) {
    summary = `HTTP ${status} (${vercelErr}).`;
  } else if (status >= 300 && status < 400 && location) {
    const ssoHint = location.includes("vercel.com") || location.includes("sso")
      ? " — likely Vercel Deployment Protection"
      : "";
    summary = `HTTP ${status} redirect → ${location}${ssoHint}.`;
  } else if (status === 401 || status === 403) {
    summary = `HTTP ${status}${publicUrl.hostname.endsWith(".vercel.app") ? " — check Deployment Protection or server auth" : ""}.`;
  } else if (status === 404 || status === 405) {
    const extra = htmlTitle ? ` (${htmlTitle})` : (!isHtml && snippet ? `: ${snippet}` : "");
    summary = `HTTP ${status}${extra} — route may not accept MCP POST requests.`;
  } else if (!isHtml && snippet) {
    summary = `HTTP ${status}: ${snippet}`;
  } else if (htmlTitle) {
    summary = `HTTP ${status} (${contentType || "HTML"}: ${htmlTitle}).`;
  } else {
    summary = `HTTP ${status} (${contentType || "empty response"}).`;
  }

  return {
    summary,
    attempt: {
      step: "probe",
      method: "POST",
      url: publicUrl.href,
      source: "server",
      status,
      location,
      outcome: status >= 200 && status < 300 ? "miss" : "error",
      detail: detailParts.join(" · "),
    },
  };
}

/**
 * Queries an HTTP MCP endpoint directly (`initialize` → `tools/list`) to recover full tool metadata
 * (`title`, `inputSchema`, `outputSchema`, `annotations`) that `fx mcp show --json` omits.
 * Non-fatal: returns an empty map on error or timeout.
 */
export async function fetchToolDetails(
  transportEndpoint: string,
  auth: McpAuth | undefined,
  signal: AbortSignal,
): Promise<Map<string, import("@/lib/mcp-preview").McpToolInfo>> {
  const result = new Map<string, import("@/lib/mcp-preview").McpToolInfo>();
  const headers: Record<string, string> = {
    "Content-Type": "application/json",
    Accept: "application/json, text/event-stream",
  };
  if (auth?.type === "bearer") {
    headers.Authorization = `Bearer ${auth.token}`;
  } else if (auth?.type === "header") {
    headers[auth.name] = auth.value;
  }

  let nextId = 0;
  const postRpc = async (
    method: string,
    params: Record<string, unknown>,
    notify = false,
  ): Promise<{ value: Record<string, unknown> | null; responseHeaders: Headers | null }> => {
    const id = notify ? undefined : ++nextId;
    const body = JSON.stringify({ jsonrpc: "2.0", method, params, ...(id !== undefined ? { id } : {}) });
    const timeout = AbortSignal.timeout(4000);
    let response: Response;
    try {
      response = await fetch(transportEndpoint, {
        method: "POST",
        headers,
        body,
        redirect: "manual",
        cache: "no-store",
        signal: AbortSignal.any([signal, timeout]),
      });
    } catch {
      return { value: null, responseHeaders: null };
    }
    if (!response.ok) {
      await response.body?.cancel().catch(() => {});
      return { value: null, responseHeaders: response.headers };
    }
    if (notify) {
      await response.body?.cancel().catch(() => {});
      return { value: {}, responseHeaders: response.headers };
    }
    const text = await response.text().catch(() => "");
    const ct = (response.headers.get("content-type") ?? "").toLowerCase();
    const chunks: string[] = ct.includes("text/event-stream")
      ? text
          .split(/\r?\n\r?\n/)
          .map((block) =>
            block
              .split(/\r?\n/)
              .filter((line) => line.startsWith("data:"))
              .map((line) => line.slice(5).trimStart())
              .join("\n")
              .trim(),
          )
          .filter(Boolean)
      : [text.trim()].filter(Boolean);

    for (const chunk of chunks) {
      try {
        const parsed = JSON.parse(chunk) as Record<string, unknown>;
        if (parsed.jsonrpc !== "2.0") continue;
        if (id !== undefined && parsed.id !== undefined && parsed.id !== id) continue;
        if (parsed.result && typeof parsed.result === "object") {
          return { value: parsed.result as Record<string, unknown>, responseHeaders: response.headers };
        }
      } catch {
        // Ignore non-JSON chunks
      }
    }
    return { value: null, responseHeaders: response.headers };
  };

  const init = await postRpc("initialize", {
    protocolVersion: "2025-06-18",
    capabilities: {},
    clientInfo: { name: "Review Ninja", version: "1.0" },
  });
  if (!init.value) return result;
  const sid = init.responseHeaders?.get("mcp-session-id");
  if (sid) headers["Mcp-Session-Id"] = sid;
  if (typeof init.value.protocolVersion === "string" && init.value.protocolVersion) {
    headers["MCP-Protocol-Version"] = init.value.protocolVersion;
  }
  await postRpc("notifications/initialized", {}, true);

  const prettyJson = (val: unknown): string | undefined => {
    if (!val || typeof val !== "object") return undefined;
    try {
      return JSON.stringify(val, null, 2);
    } catch {
      return undefined;
    }
  };

  let cursor: string | undefined;
  for (let page = 0; page < 5; page++) {
    const listed = await postRpc("tools/list", cursor ? { cursor } : {});
    if (!listed.value || !Array.isArray(listed.value.tools)) break;
    for (const raw of listed.value.tools) {
      if (!raw || typeof raw !== "object") continue;
      const rec = raw as Record<string, unknown>;
      if (typeof rec.name !== "string" || !rec.name) continue;
      const rawAnn = rec.annotations && typeof rec.annotations === "object"
        ? (rec.annotations as Record<string, unknown>)
        : null;
      const annotations = rawAnn
        ? {
            ...(typeof rawAnn.title === "string" && rawAnn.title ? { title: rawAnn.title } : {}),
            ...(typeof rawAnn.readOnlyHint === "boolean" ? { readOnlyHint: rawAnn.readOnlyHint } : {}),
            ...(typeof rawAnn.destructiveHint === "boolean" ? { destructiveHint: rawAnn.destructiveHint } : {}),
            ...(typeof rawAnn.idempotentHint === "boolean" ? { idempotentHint: rawAnn.idempotentHint } : {}),
            ...(typeof rawAnn.openWorldHint === "boolean" ? { openWorldHint: rawAnn.openWorldHint } : {}),
          }
        : undefined;
      const hasAnn = annotations && Object.keys(annotations).length > 0;
      const title = (typeof rec.title === "string" && rec.title) || annotations?.title || undefined;
      result.set(rec.name, {
        name: rec.name,
        ...(title ? { title } : {}),
        description: typeof rec.description === "string" ? rec.description : "",
        schema: prettyJson(rec.inputSchema),
        outputSchema: prettyJson(rec.outputSchema),
        ...(hasAnn ? { annotations } : {}),
      });
    }
    if (typeof listed.value.nextCursor === "string" && listed.value.nextCursor) {
      cursor = listed.value.nextCursor;
    } else {
      break;
    }
  }
  return result;
}

function pruneFlows() {
  const now = Date.now();
  for (const [id, flow] of pendingFlows) {
    if (flow.expiresAt <= now) {
      flow.cancel(new FxError("OAuth sign-in timed out."));
      pendingFlows.delete(id);
    }
  }
}

function safeEqual(a: string, b: string): boolean {
  const left = Buffer.from(a);
  const right = Buffer.from(b);
  return left.length === right.length && timingSafeEqual(left, right);
}

export async function startOAuthFlow(
  publicUrl: URL,
  transportOrigin: string,
  options: {
    oauth?: {
      authorizationEndpoint?: string;
      tokenEndpoint?: string;
      registrationEndpoint?: string;
      issuer?: string;
      resource?: string;
    };
    clientId?: string;
    scopes?: string[];
  },
  signal: AbortSignal,
): Promise<McpOAuthStartResult> {
  pruneFlows();
  const allowLoopback = transportOrigin.startsWith("http://");
  const publicOrigin = publicUrl.origin;

  let metadata: McpOAuthMetadata | undefined;
  let discoveryReport: OAuthDiscoveryReport | undefined;
  if (options.oauth?.authorizationEndpoint && options.oauth?.tokenEndpoint) {
    metadata = {
      issuer: options.oauth.issuer,
      authorizationEndpoint: options.oauth.authorizationEndpoint,
      tokenEndpoint: options.oauth.tokenEndpoint,
      registrationEndpoint: options.oauth.registrationEndpoint,
      resource: options.oauth.resource,
      scopes: options.scopes ?? [],
      source: "Custom OAuth",
    };
  } else {
    discoveryReport = await detectOAuthReport(publicUrl, transportOrigin, signal);
    metadata = discoveryReport.metadata;
  }

  if (!metadata) {
    return {
      needsClientId: true,
      message: discoveryReport?.message ?? formatOAuthDiscoveryFailure([]),
      attempts: discoveryReport?.attempts ?? [],
    };
  }

  const authUrl = isSafeOAuthUrl(metadata.authorizationEndpoint, allowLoopback);
  const tokenUrl = isSafeOAuthUrl(metadata.tokenEndpoint, allowLoopback);
  if (!authUrl || !tokenUrl) throw new FxError("Invalid OAuth endpoint URL.");

  const state = randomBytes(24).toString("base64url");
  const codeVerifier = randomBytes(32).toString("base64url");
  const codeChallenge = createHash("sha256").update(codeVerifier).digest("base64url");

  let resolveCode!: (code: string) => void;
  let rejectCode!: (err: Error) => void;
  let settled = false;
  const waitForCode = new Promise<string>((resolve, reject) => {
    resolveCode = resolve;
    rejectCode = reject;
  });

  const server = createServer((req, res) => {
    const reqUrl = new URL(req.url ?? "/", "http://127.0.0.1");
    if (req.method !== "GET" || reqUrl.pathname !== "/callback") {
      res.writeHead(404, { "content-type": "text/plain; charset=utf-8" }).end("Not found.");
      return;
    }
    const err = reqUrl.searchParams.get("error");
    if (err) {
      const desc = reqUrl.searchParams.get("error_description") ?? err;
      res.writeHead(400, { "content-type": "text/html; charset=utf-8" }).end(
        "<!doctype html><title>Sign-in failed</title><p>OAuth sign-in did not complete. You can close this tab.</p>",
      );
      if (!settled) {
        settled = true;
        rejectCode(new FxError(`OAuth sign-in failed: ${desc}`));
      }
      server.close();
      return;
    }
    const returnedState = reqUrl.searchParams.get("state") ?? "";
    const code = reqUrl.searchParams.get("code") ?? "";
    if (!code || !safeEqual(returnedState, state)) {
      res.writeHead(400, { "content-type": "text/plain; charset=utf-8" }).end("Invalid OAuth state.");
      if (!settled) {
        settled = true;
        rejectCode(new FxError("OAuth callback state mismatch."));
      }
      server.close();
      return;
    }
    res.writeHead(200, { "content-type": "text/html; charset=utf-8" }).end(
      "<!doctype html><meta charset=\"utf-8\"><title>Signed in</title><body style=\"font-family:system-ui,sans-serif;padding:32px\"><h2>Signed in</h2><p>You can close this tab and return to Review Ninja.</p></body>",
    );
    if (!settled) {
      settled = true;
      resolveCode(code);
    }
    server.close();
  });

  await new Promise<void>((resolve, reject) => {
    server.once("error", reject);
    server.listen(0, "127.0.0.1", () => resolve());
  });
  const address = server.address();
  if (!address || typeof address === "string") {
    server.close();
    throw new FxError("Could not start OAuth callback listener.");
  }
  const redirectUri = `http://127.0.0.1:${address.port}/callback`;

  let clientId = options.clientId?.trim() ?? "";
  let clientSecret: string | undefined;
  let dcrError: string | undefined;

  if (!clientId && metadata.registrationEndpoint) {
    const regUrl = isSafeOAuthUrl(metadata.registrationEndpoint, allowLoopback);
    if (regUrl) {
      const registerWithGrants = async (grantTypes: string[]) => fetch(mapOrigin(regUrl, publicOrigin, transportOrigin), {
        method: "POST",
        headers: { "Content-Type": "application/json", Accept: "application/json" },
        body: JSON.stringify({
          client_name: "Review Ninja",
          redirect_uris: [redirectUri],
          grant_types: grantTypes,
          response_types: ["code"],
          token_endpoint_auth_method: "none",
        }),
        redirect: "manual",
        signal: AbortSignal.any([signal, AbortSignal.timeout(10_000)]),
      });
      try {
        let regResponse = await registerWithGrants(["authorization_code", "refresh_token"]);
        if (regResponse.status === 400) {
          regResponse = await registerWithGrants(["authorization_code"]);
        }
        if (regResponse.ok) {
          const regData = (await regResponse.json()) as { client_id?: unknown; client_secret?: unknown };
          if (typeof regData.client_id === "string" && regData.client_id) {
            clientId = regData.client_id;
            if (typeof regData.client_secret === "string") clientSecret = regData.client_secret;
          } else {
            dcrError = `POST ${metadata.registrationEndpoint} returned HTTP ${regResponse.status} without client_id`;
          }
        } else if (regResponse.status >= 300 && regResponse.status < 400) {
          const loc = regResponse.headers.get("location");
          dcrError = `POST ${metadata.registrationEndpoint} — HTTP ${regResponse.status} redirect${loc ? ` → ${loc}` : ""}`;
        } else {
          dcrError = `POST ${metadata.registrationEndpoint} — HTTP ${regResponse.status}`;
        }
      } catch (err) {
        dcrError = `POST ${metadata.registrationEndpoint} — ${err instanceof Error ? err.message : String(err)}`;
      }
    }
  }

  if (!clientId) {
    server.close();
    return {
      needsClientId: true,
      oauth: metadata,
      message: dcrError
        ? `Dynamic client registration failed (${dcrError}). Enter a Client ID to continue.`
        : "This OAuth server does not advertise dynamic client registration. Enter a Client ID to continue.",
    };
  }

  const finalAuth = new URL(authUrl.href);
  finalAuth.searchParams.set("response_type", "code");
  finalAuth.searchParams.set("client_id", clientId);
  finalAuth.searchParams.set("redirect_uri", redirectUri);
  finalAuth.searchParams.set("state", state);
  finalAuth.searchParams.set("code_challenge", codeChallenge);
  finalAuth.searchParams.set("code_challenge_method", "S256");
  if (metadata.resource) finalAuth.searchParams.set("resource", metadata.resource);
  const scopes = (options.scopes?.length ? options.scopes : metadata.scopes).filter(Boolean);
  if (scopes.length > 0) finalAuth.searchParams.set("scope", scopes.join(" "));

  const flowId = randomBytes(18).toString("base64url");
  const cancel = (reason?: Error) => {
    server.close();
    if (!settled) {
      settled = true;
      rejectCode(reason ?? new FxError("OAuth sign-in cancelled."));
    }
  };
  const timer = setTimeout(() => {
    pendingFlows.delete(flowId);
    cancel(new FxError("OAuth sign-in timed out."));
  }, FLOW_TTL_MS);
  timer.unref();
  waitForCode.finally(() => clearTimeout(timer)).catch(() => {});

  pendingFlows.set(flowId, {
    endpoint: publicUrl.href,
    server,
    waitForCode,
    cancel,
    tokenPublicUrl: mapOrigin(tokenUrl, transportOrigin, publicOrigin),
    tokenTransportUrl: mapOrigin(tokenUrl, publicOrigin, transportOrigin),
    redirectUri,
    clientId,
    clientSecret,
    codeVerifier,
    resource: metadata.resource,
    expiresAt: Date.now() + FLOW_TTL_MS,
  });

  return { flowId, authorizeUrl: finalAuth.href };
}

export async function completeOAuthFlowWithTokens(
  flowId: string,
  endpoint: string,
  signal: AbortSignal,
): Promise<OAuthTokenSet> {
  const flow = pendingFlows.get(flowId);
  if (!flow || normalizeOAuthEndpoint(flow.endpoint) !== normalizeOAuthEndpoint(endpoint)) {
    throw new FxError("OAuth sign-in session expired. Start Sign in with OAuth again.");
  }

  const onAbort = () => {
    pendingFlows.delete(flowId);
    flow.cancel(new FxError("OAuth sign-in cancelled."));
  };
  signal.addEventListener("abort", onAbort, { once: true });

  let code: string;
  try {
    code = await flow.waitForCode;
  } finally {
    signal.removeEventListener("abort", onAbort);
    pendingFlows.delete(flowId);
    flow.server.close();
  }

  const form = new URLSearchParams({
    grant_type: "authorization_code",
    code,
    redirect_uri: flow.redirectUri,
    client_id: flow.clientId,
    code_verifier: flow.codeVerifier,
  });
  if (flow.clientSecret) form.set("client_secret", flow.clientSecret);
  if (flow.resource) form.set("resource", flow.resource);

  const response = await fetch(flow.tokenTransportUrl, {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded", Accept: "application/json" },
    body: form.toString(),
    signal: AbortSignal.any([signal, AbortSignal.timeout(15_000)]),
  });
  const data = (await response.json().catch(() => null)) as {
    access_token?: unknown;
    refresh_token?: unknown;
    expires_in?: unknown;
    error?: unknown;
    error_description?: unknown;
  } | null;
  if (!response.ok || typeof data?.access_token !== "string" || !data.access_token) {
    const detail =
      (typeof data?.error_description === "string" && data.error_description) ||
      (typeof data?.error === "string" && data.error) ||
      `HTTP ${response.status}`;
    throw new FxError(`OAuth token exchange failed (${detail}).`);
  }
  const expiresIn = typeof data.expires_in === "number" && Number.isFinite(data.expires_in) && data.expires_in > 0
    ? data.expires_in
    : undefined;
  return {
    accessToken: data.access_token,
    refreshToken: typeof data.refresh_token === "string" && data.refresh_token ? data.refresh_token : undefined,
    expiresAt: expiresIn ? Date.now() + expiresIn * 1000 : undefined,
    tokenEndpoint: flow.tokenPublicUrl,
    clientId: flow.clientId,
    clientSecret: flow.clientSecret,
    resource: flow.resource,
  };
}

export async function completeOAuthFlow(flowId: string, endpoint: string, signal: AbortSignal): Promise<string> {
  const tokens = await completeOAuthFlowWithTokens(flowId, endpoint, signal);
  return tokens.accessToken;
}
