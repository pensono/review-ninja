import "server-only";

import { createHash, randomBytes, timingSafeEqual } from "node:crypto";
import { mkdirSync, readFileSync, renameSync, writeFileSync } from "node:fs";
import { createServer, type Server } from "node:http";
import { homedir } from "node:os";
import path from "node:path";

import type { McpOAuthMetadata, McpOAuthStartResult } from "@/lib/mcp-preview";

import { FxError } from "./fx-acp";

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

export function authToAcpHeaders(auth?: McpAuth): { name: string; value: string }[] {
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

async function probeRequest(
  method: "GET" | "POST",
  url: string,
  signal: AbortSignal,
  headers: Record<string, string> = {},
  body?: string,
): Promise<{ status: number; headers: Headers; text: string } | null> {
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
    if (text === null) return null;
    return { status: response.status, headers: response.headers, text };
  } catch {
    return null;
  }
}

async function fetchJson<T>(url: string, signal: AbortSignal): Promise<T | null> {
  const reply = await probeRequest("GET", url, signal);
  if (!reply || reply.status !== 200) return null;
  try {
    return JSON.parse(reply.text) as T;
  } catch {
    return null;
  }
}

/** Autodetects common MCP OAuth endpoints (RFC 9728, RFC 8414, OIDC, and direct fallback). */
export async function detectOAuth(
  publicUrl: URL,
  transportOrigin: string,
  signal: AbortSignal,
): Promise<McpOAuthMetadata | undefined> {
  const publicOrigin = publicUrl.origin;
  const allowLoopback = transportOrigin.startsWith("http://");

  // 1. Probe MCP endpoint for HTTP 401 WWW-Authenticate hints.
  let wwwParams: Record<string, string> = {};
  const probe = await probeRequest("POST", `${transportOrigin}${publicUrl.pathname}`, signal, {
    "Content-Type": "application/json",
  });
  const www = probe?.headers.get("www-authenticate");
  if (www) wwwParams = parseWwwAuthenticate(www);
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
      mapOrigin(new URL(candidate), publicOrigin, transportOrigin),
      signal,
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
      break;
    }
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
      }>(mapOrigin(new URL(candidate.url), publicOrigin, transportOrigin), signal);
      if (!meta || typeof meta.authorization_endpoint !== "string" || typeof meta.token_endpoint !== "string") continue;
      const authUrl = isSafeOAuthUrl(meta.authorization_endpoint, allowLoopback);
      const tokenUrl = isSafeOAuthUrl(meta.token_endpoint, allowLoopback);
      if (!authUrl || !tokenUrl) continue;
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
      return {
        issuer: typeof meta.issuer === "string" ? meta.issuer : undefined,
        authorizationEndpoint: mapOrigin(authUrl, transportOrigin, publicOrigin),
        tokenEndpoint: mapOrigin(tokenUrl, transportOrigin, publicOrigin),
        registrationEndpoint: regUrl ? mapOrigin(regUrl, transportOrigin, publicOrigin) : undefined,
        resource: prm?.resource,
        scopes,
        source: candidate.source,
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
    const reply = await probeRequest(
      "POST",
      `${transportOrigin}${pair.token}`,
      signal,
      { "Content-Type": "application/x-www-form-urlencoded" },
      "",
    );
    if (!reply || (reply.status !== 400 && reply.status !== 401)) continue;
    try {
      const parsed = JSON.parse(reply.text) as { error?: unknown };
      if (typeof parsed.error === "string" && RFC6749_ERRORS.has(parsed.error)) {
        return {
          issuer: publicOrigin,
          authorizationEndpoint: `${publicOrigin}${pair.auth}`,
          tokenEndpoint: `${publicOrigin}${pair.token}`,
          registrationEndpoint: `${publicOrigin}${pair.register}`,
          resource: prm?.resource,
          scopes: headerScopes,
          source: "Direct endpoint",
        };
      }
    } catch {
      // Not JSON — ignore SPA or plain error pages.
    }
  }

  return undefined;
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
    metadata = await detectOAuth(publicUrl, transportOrigin, signal);
  }

  if (!metadata) {
    return {
      needsClientId: true,
      message: "No OAuth endpoints found at common /.well-known/ paths. Enter OAuth URLs below or choose another method.",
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
          }
        }
      } catch {
        // Fall through to clientId required prompt.
      }
    }
  }

  if (!clientId) {
    server.close();
    return {
      needsClientId: true,
      oauth: metadata,
      message: "This OAuth server does not advertise dynamic client registration. Enter a Client ID to continue.",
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
