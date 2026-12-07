import "server-only";

import { execFile } from "node:child_process";
import { accessSync, constants } from "node:fs";
import { promisify } from "node:util";

import { cookies } from "next/headers";

import { hasCursorLocalDatabase } from "./cursor";
import { hasDesktopBridge } from "./cursor-bridge";

const execFileAsync = promisify(execFile);

const COOKIE = "rn_token";
const GITHUB_METHOD_COOKIE = "rn_github_method";
const CURSOR_KEY_COOKIE = "rn_cursor_key";
const CURSOR_METHOD_COOKIE = "rn_cursor_method";
const ONE_YEAR = 60 * 60 * 24 * 365;

export type TokenSource = "cookie" | "env" | "cli";
export type GitHubLoginMethod = "auto" | "cli" | "token" | "env";
export type CursorLoginMethod = "auto" | "key" | "env";

export interface DetectedGitHubLogins {
  hasEnvToken: boolean;
  cliInstalled: boolean;
  cliAuthenticated: boolean;
  hasCookieToken: boolean;
  autoMethod: Exclude<GitHubLoginMethod, "auto"> | null;
  autoLabel: string;
}

export interface DetectedCursorLogins {
  hasCookieKey: boolean;
  hasEnvKey: boolean;
  hasLocalDatabase: boolean;
  hasDesktopBridge: boolean;
  localLabel: string;
  autoMethod: Exclude<CursorLoginMethod, "auto"> | null;
  autoLabel: string;
}

const GITHUB_METHOD_LABELS: Record<Exclude<GitHubLoginMethod, "auto">, string> = {
  cli: "GitHub CLI",
  token: "Personal Access Token",
  env: "GITHUB_TOKEN",
};

const CURSOR_METHOD_LABELS: Record<Exclude<CursorLoginMethod, "auto">, string> = {
  key: "API Key",
  env: "CURSOR_API_KEY",
};

const COOKIE_OPTIONS = {
  httpOnly: true,
  sameSite: "lax" as const,
  secure: process.env.NODE_ENV === "production",
  path: "/",
  maxAge: ONE_YEAR,
};

function findGhBinary(): string | null {
  const candidates = [
    "/opt/homebrew/bin/gh",
    "/usr/local/bin/gh",
    "/usr/bin/gh",
    ...(process.env.PATH ?? "")
      .split(":")
      .filter(Boolean)
      .map((dir) => `${dir}/gh`),
  ];
  for (const candidate of candidates) {
    try {
      accessSync(candidate, constants.X_OK);
      return candidate;
    } catch {
      continue;
    }
  }
  return null;
}

let cachedCliToken: { token: string | null; at: number } | null = null;
const CLI_CACHE_MS = 15_000;

async function getCliToken(fresh = false): Promise<{ installed: boolean; token: string | null }> {
  const gh = findGhBinary();
  if (!gh) {
    cachedCliToken = { token: null, at: Date.now() };
    return { installed: false, token: null };
  }
  if (!fresh && cachedCliToken && Date.now() - cachedCliToken.at < CLI_CACHE_MS) {
    return { installed: true, token: cachedCliToken.token };
  }
  try {
    const { stdout } = await execFileAsync(gh, ["auth", "token"], { timeout: 3_000 });
    const token = stdout.trim() || null;
    cachedCliToken = { token, at: Date.now() };
    return { installed: true, token };
  } catch {
    cachedCliToken = { token: null, at: Date.now() };
    return { installed: true, token: null };
  }
}

export function isGitHubLoginMethod(value: unknown): value is GitHubLoginMethod {
  return value === "auto" || value === "cli" || value === "token" || value === "env";
}

export function isCursorLoginMethod(value: unknown): value is CursorLoginMethod {
  return value === "auto" || value === "key" || value === "env";
}

export async function getGitHubLoginMethod(): Promise<GitHubLoginMethod> {
  const raw = (await cookies()).get(GITHUB_METHOD_COOKIE)?.value;
  return isGitHubLoginMethod(raw) ? raw : "auto";
}

export async function setGitHubLoginMethod(method: GitHubLoginMethod): Promise<void> {
  if (method === "auto") {
    (await cookies()).delete(GITHUB_METHOD_COOKIE);
  } else {
    (await cookies()).set(GITHUB_METHOD_COOKIE, method, COOKIE_OPTIONS);
  }
}

export async function detectGitHubLogins(fresh = false): Promise<DetectedGitHubLogins> {
  const jar = await cookies();
  const hasCookieToken = Boolean(jar.get(COOKIE)?.value?.trim());
  const hasEnvToken = Boolean(process.env.GITHUB_TOKEN?.trim());
  const cli = await getCliToken(fresh);
  const cliAuthenticated = cli.token !== null;

  let autoMethod: Exclude<GitHubLoginMethod, "auto"> | null = null;
  if (hasCookieToken) autoMethod = "token";
  else if (hasEnvToken) autoMethod = "env";
  else if (cliAuthenticated) autoMethod = "cli";

  return {
    hasEnvToken,
    cliInstalled: cli.installed,
    cliAuthenticated,
    hasCookieToken,
    autoMethod,
    autoLabel: `Auto (${autoMethod ? GITHUB_METHOD_LABELS[autoMethod] : "None"})`,
  };
}

/**
 * Resolves the GitHub token for the current request, respecting any explicit
 * override from Settings → Logins (`rn_github_method`).
 */
export async function getToken(
  overrideMethod?: GitHubLoginMethod,
  freshCli = false,
): Promise<{ token: string; source: TokenSource } | null> {
  const jar = await cookies();
  const method = overrideMethod ?? (await getGitHubLoginMethod());
  const fromCookie = jar.get(COOKIE)?.value?.trim() || null;
  const fromEnv = process.env.GITHUB_TOKEN?.trim() || null;

  if (method === "token") {
    return fromCookie ? { token: fromCookie, source: "cookie" } : null;
  }
  if (method === "env") {
    return fromEnv ? { token: fromEnv, source: "env" } : null;
  }
  if (method === "cli") {
    const cli = await getCliToken(freshCli);
    return cli.token ? { token: cli.token, source: "cli" } : null;
  }

  // Auto: saved cookie token → GITHUB_TOKEN → GitHub CLI.
  if (fromCookie) return { token: fromCookie, source: "cookie" };
  if (fromEnv) return { token: fromEnv, source: "env" };
  const cli = await getCliToken(freshCli);
  if (cli.token) return { token: cli.token, source: "cli" };
  return null;
}

export async function setToken(token: string): Promise<void> {
  (await cookies()).set(COOKIE, token, COOKIE_OPTIONS);
}

export async function clearToken(): Promise<void> {
  (await cookies()).delete(COOKIE);
}

export async function getCursorLoginMethod(): Promise<CursorLoginMethod> {
  const raw = (await cookies()).get(CURSOR_METHOD_COOKIE)?.value;
  return isCursorLoginMethod(raw) ? raw : "auto";
}

export async function setCursorLoginMethod(method: CursorLoginMethod): Promise<void> {
  if (method === "auto") {
    (await cookies()).delete(CURSOR_METHOD_COOKIE);
  } else {
    (await cookies()).set(CURSOR_METHOD_COOKIE, method, COOKIE_OPTIONS);
  }
}

export async function detectCursorLogins(): Promise<DetectedCursorLogins> {
  const hasCookieKey = Boolean((await cookies()).get(CURSOR_KEY_COOKIE)?.value?.trim());
  const hasEnvKey = Boolean(process.env.CURSOR_API_KEY?.trim());
  const hasLocalDatabase = hasCursorLocalDatabase();
  const hasDesktopBridgeAvailable = hasDesktopBridge();
  let localLabel = "Not Detected";
  if (hasLocalDatabase && hasDesktopBridgeAvailable) localLabel = "Read from filesystem & Desktop Bridge";
  else if (hasLocalDatabase) localLabel = "Read from filesystem";
  else if (hasDesktopBridgeAvailable) localLabel = "Desktop Bridge";

  let autoMethod: Exclude<CursorLoginMethod, "auto"> | null = null;
  if (hasCookieKey) autoMethod = "key";
  else if (hasEnvKey) autoMethod = "env";
  return {
    hasCookieKey,
    hasEnvKey,
    hasLocalDatabase,
    hasDesktopBridge: hasDesktopBridgeAvailable,
    localLabel,
    autoMethod,
    autoLabel: `Auto (${autoMethod ? CURSOR_METHOD_LABELS[autoMethod] : "None"})`,
  };
}

/**
 * Resolves the optional Cursor Cloud Agents API key, respecting any override
 * from Settings → Logins (`rn_cursor_method`).
 */
export async function getCursorKey(): Promise<{ key: string; source: "cookie" | "env" } | null> {
  const jar = await cookies();
  const method = await getCursorLoginMethod();
  const fromCookie = jar.get(CURSOR_KEY_COOKIE)?.value?.trim() || null;
  const fromEnv = process.env.CURSOR_API_KEY?.trim() || null;

  if (method === "key") {
    return fromCookie ? { key: fromCookie, source: "cookie" } : null;
  }
  if (method === "env") {
    return fromEnv ? { key: fromEnv, source: "env" } : null;
  }

  if (fromCookie) return { key: fromCookie, source: "cookie" };
  if (fromEnv) return { key: fromEnv, source: "env" };
  return null;
}

export async function setCursorKey(key: string): Promise<void> {
  (await cookies()).set(CURSOR_KEY_COOKIE, key, COOKIE_OPTIONS);
}

export async function clearCursorKey(): Promise<void> {
  (await cookies()).delete(CURSOR_KEY_COOKIE);
}
