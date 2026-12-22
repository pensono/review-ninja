import "server-only";

import { execFile, spawn } from "node:child_process";
import { randomBytes } from "node:crypto";
import { constants } from "node:fs";
import { access, chmod, mkdir, mkdtemp, rename, rm, writeFile } from "node:fs/promises";
import { arch, homedir, platform, tmpdir } from "node:os";
import path from "node:path";
import { promisify } from "node:util";

import { cookies } from "next/headers";

import {
  getFxProviderMeta,
  isFxProvider,
  parseFxRuntimeMethod,
  type FxAuthStatus,
  type FxBinarySource,
  type FxLoginChoice,
  type FxLoginChoicePrompt,
  type FxProvider,
  type FxProviderLoginPollPayload,
  type FxProviderLoginStartPayload,
  type FxRuntimeMethod,
  type FxRuntimeStatusPayload,
} from "@/lib/fx-runtime";

import { FxError } from "./fx-ask";

const execFileAsync = promisify(execFile);

const FX_METHOD_COOKIE = "rn_fx_method";
const FX_PROVIDER_COOKIE = "rn_fx_provider";
const FX_API_KEY_COOKIE = "rn_fx_api_key";
const FX_API_PROVIDER_COOKIE = "rn_fx_api_provider";
const ONE_YEAR = 60 * 60 * 24 * 365;

const COOKIE_OPTIONS = {
  httpOnly: true,
  sameSite: "lax" as const,
  secure: process.env.NODE_ENV === "production",
  path: "/",
  maxAge: ONE_YEAR,
};

export interface FxResolvedRuntime {
  bin: string;
  source: FxBinarySource;
  isBundled: boolean;
  env: Record<string, string>;
}

export interface FxRuntimePaths {
  bundledCandidates: string[];
  managedBinaryPath: string;
  embeddedHomePath: string;
}

export type FxEnvMap = Record<string, string | undefined>;

export function defaultFxRuntimePaths(env: FxEnvMap = process.env): FxRuntimePaths {
  const home = env.HOME || homedir();
  const cacheBase = env.XDG_CACHE_HOME || path.join(home, ".cache");
  const configBase = env.XDG_CONFIG_HOME || path.join(home, ".config");
  const bundledCandidates: string[] = [];
  if (env.REVIEW_NINJA_EMBEDDED_FX) {
    bundledCandidates.push(env.REVIEW_NINJA_EMBEDDED_FX);
  }
  bundledCandidates.push(path.join(process.cwd(), ".fx-bin", "fx"));
  return {
    bundledCandidates,
    managedBinaryPath: path.join(cacheBase, "review-ninja", "bin", "fx"),
    embeddedHomePath: path.join(configBase, "review-ninja", "fx-home"),
  };
}

async function isExecutable(candidate: string): Promise<boolean> {
  return access(candidate, constants.X_OK).then(() => true, () => false);
}

export async function findLocalFxBinary(
  env: FxEnvMap = process.env,
  paths: FxRuntimePaths = defaultFxRuntimePaths(env),
): Promise<string | null> {
  const home = env.HOME || homedir();
  const excluded = new Set([...paths.bundledCandidates, paths.managedBinaryPath]);
  const directories = [
    path.join(home, ".local/bin"),
    "/opt/homebrew/bin",
    "/usr/local/bin",
    ...(env.PATH ?? "").split(path.delimiter),
  ];
  for (const dir of directories) {
    if (!dir || !path.isAbsolute(dir) || dir.includes("/node_modules/")) continue;
    const candidate = path.join(dir, "fx");
    if (excluded.has(candidate)) continue;
    if (await isExecutable(candidate)) return candidate;
  }
  return null;
}

export async function findEmbeddedFxBinary(
  paths: FxRuntimePaths = defaultFxRuntimePaths(),
): Promise<{ path: string; isBundled: boolean } | null> {
  for (const candidate of paths.bundledCandidates) {
    if (candidate && await isExecutable(candidate)) {
      return { path: candidate, isBundled: true };
    }
  }
  if (paths.managedBinaryPath && await isExecutable(paths.managedBinaryPath)) {
    return { path: paths.managedBinaryPath, isBundled: false };
  }
  return null;
}

export async function getFxRuntimeMethod(): Promise<FxRuntimeMethod> {
  try {
    const raw = (await cookies()).get(FX_METHOD_COOKIE)?.value;
    return parseFxRuntimeMethod(raw);
  } catch {
    return "auto";
  }
}

export async function setFxRuntimeMethod(method: FxRuntimeMethod): Promise<void> {
  const store = await cookies();
  if (method === "auto") {
    store.delete(FX_METHOD_COOKIE);
  } else {
    store.set(FX_METHOD_COOKIE, method, COOKIE_OPTIONS);
  }
}

export async function getFxProvider(): Promise<FxProvider> {
  try {
    const raw = (await cookies()).get(FX_PROVIDER_COOKIE)?.value;
    return isFxProvider(raw) ? raw : "vercel";
  } catch {
    return "vercel";
  }
}

export async function setFxProvider(provider: FxProvider): Promise<void> {
  const store = await cookies();
  store.set(FX_PROVIDER_COOKIE, provider, COOKIE_OPTIONS);
}

export async function getSavedFxApiKey(): Promise<{ provider: FxProvider; key: string } | null> {
  try {
    const store = await cookies();
    const rawProvider = store.get(FX_API_PROVIDER_COOKIE)?.value;
    const key = store.get(FX_API_KEY_COOKIE)?.value?.trim();
    if (!isFxProvider(rawProvider) || !key) return null;
    const meta = getFxProviderMeta(rawProvider);
    if (!meta.apiKeyEnvName) return null;
    return { provider: rawProvider, key };
  } catch {
    return null;
  }
}

export async function setSavedFxApiKey(provider: FxProvider, key: string): Promise<void> {
  const meta = getFxProviderMeta(provider);
  if (!meta.apiKeyEnvName) {
    throw new FxError(`${meta.label} does not support API key authentication.`);
  }
  const trimmed = key.trim();
  if (!trimmed) throw new FxError("API key is required.");
  const store = await cookies();
  store.set(FX_PROVIDER_COOKIE, provider, COOKIE_OPTIONS);
  store.set(FX_API_PROVIDER_COOKIE, provider, COOKIE_OPTIONS);
  store.set(FX_API_KEY_COOKIE, trimmed, COOKIE_OPTIONS);
}

export async function clearSavedFxApiKey(): Promise<void> {
  const store = await cookies();
  store.delete(FX_API_KEY_COOKIE);
  store.delete(FX_API_PROVIDER_COOKIE);
}

export function buildFxProcessEnv(options: {
  source: FxBinarySource;
  method?: FxRuntimeMethod;
  embeddedHomePath: string;
  savedApiKey?: { provider: FxProvider; key: string } | null;
  isolatedProfilePath?: string;
  includeApiKey?: boolean;
}): Record<string, string> {
  const env: Record<string, string> = {};
  const method = options.method ?? "embedded-api-key";
  const allowApiKey =
    options.includeApiKey !== false
    && options.source === "embedded"
    && (method === "embedded-api-key" || (method === "auto" && Boolean(options.savedApiKey)));

  if (options.source === "embedded") {
    env.FX_AUTO_UPGRADE = "0";
    env.FX_DISABLE_KEYCHAIN = "1";
    if (!options.isolatedProfilePath) {
      env.FX_HOME = options.embeddedHomePath;
    }
    if (allowApiKey && options.savedApiKey) {
      const meta = getFxProviderMeta(options.savedApiKey.provider);
      if (meta.apiKeyEnvName) {
        env.FX_PROVIDER = meta.envProviderName;
        env[meta.apiKeyEnvName] = options.savedApiKey.key;
      }
    }
  }
  if (options.isolatedProfilePath) {
    env.FX_HOME = options.isolatedProfilePath;
  }
  return env;
}

export async function resolveFxRuntime(options?: {
  method?: FxRuntimeMethod;
  savedApiKey?: { provider: FxProvider; key: string } | null;
  includeApiKey?: boolean;
  isolatedProfilePath?: string;
  paths?: FxRuntimePaths;
  env?: FxEnvMap;
}): Promise<FxResolvedRuntime> {
  const method = options?.method ?? await getFxRuntimeMethod();
  const savedApiKey = options?.savedApiKey !== undefined ? options.savedApiKey : await getSavedFxApiKey();
  const paths = options?.paths ?? defaultFxRuntimePaths(options?.env);
  const processEnv = options?.env ?? process.env;

  let chosen: { bin: string; source: FxBinarySource; isBundled: boolean } | null = null;
  if (method === "auto") {
    const local = await findLocalFxBinary(processEnv, paths);
    if (local) {
      chosen = { bin: local, source: "local", isBundled: false };
    } else {
      const embedded = await findEmbeddedFxBinary(paths);
      if (embedded) chosen = { bin: embedded.path, source: "embedded", isBundled: embedded.isBundled };
    }
  } else if (method === "local") {
    const local = await findLocalFxBinary(processEnv, paths);
    if (local) chosen = { bin: local, source: "local", isBundled: false };
  } else {
    const embedded = await findEmbeddedFxBinary(paths);
    if (embedded) chosen = { bin: embedded.path, source: "embedded", isBundled: embedded.isBundled };
  }

  if (!chosen) {
    if (method === "local") {
      throw new FxError("Local fx CLI not found. Install it from fx.sh or switch to Embedded in Settings → Logins.");
    }
    if (method === "embedded-oauth" || method === "embedded-api-key") {
      throw new FxError("Embedded fx is not installed yet. Download it in Settings → Logins, then refresh.");
    }
    throw new FxError("Install Vercel’s fx CLI from fx.sh or download Embedded fx in Settings → Logins, then refresh.");
  }

  if (chosen.source === "embedded") {
    await mkdir(paths.embeddedHomePath, { recursive: true, mode: 0o700 });
  }

  return {
    bin: chosen.bin,
    source: chosen.source,
    isBundled: chosen.isBundled,
    env: buildFxProcessEnv({
      source: chosen.source,
      method,
      embeddedHomePath: paths.embeddedHomePath,
      savedApiKey,
      isolatedProfilePath: options?.isolatedProfilePath,
      includeApiKey: options?.includeApiKey,
    }),
  };
}

export function extractUserCode(text: string): string | null {
  for (const rawLine of text.split(/\r?\n/)) {
    const line = rawLine.trim();
    if (!line.toLowerCase().startsWith("code:")) continue;
    const code = line.slice(5).trim();
    if (code && code.length <= 32) return code;
  }
  return null;
}

export function extractProviderAuthorizeUrl(text: string): string | null {
  for (const rawLine of text.split(/\r?\n/)) {
    for (const rawToken of rawLine.split(/\s+/)) {
      const token = rawToken.replace(/^[<>"'()[\].,;]+|[<>"'()[\].,;]+$/g, "");
      if (!token.startsWith("https://")) continue;
      try {
        const parsed = new URL(token);
        if (parsed.protocol === "https:" && parsed.hostname) {
          return parsed.toString();
        }
      } catch {
        continue;
      }
    }
  }
  return null;
}

export function extractChoicePrompt(text: string): FxLoginChoicePrompt | null {
  const lines = text.split(/\r?\n/);
  let promptIndex = -1;
  let defaultValue: string | null = null;
  for (let i = lines.length - 1; i >= 0; i -= 1) {
    const trimmed = lines[i].trim();
    if (!trimmed) continue;
    const match = /^[A-Za-z][A-Za-z0-9 _-]*\[(\d+)\]:$/.exec(trimmed);
    if (match) {
      promptIndex = i;
      defaultValue = match[1];
    }
    break;
  }
  if (promptIndex < 0) return null;

  const choices: FxLoginChoice[] = [];
  let cursor = promptIndex - 1;
  while (cursor >= 0) {
    const trimmed = lines[cursor].trim();
    if (!trimmed) {
      if (choices.length === 0) {
        cursor -= 1;
        continue;
      }
      break;
    }
    const match = /^(\d+)\.\s+(.+)$/.exec(trimmed);
    if (!match) break;
    const value = match[1];
    let label = match[2].trim();
    let isDefault = value === defaultValue;
    if (label.endsWith(" (default)")) {
      label = label.slice(0, -" (default)".length).trim();
      isDefault = true;
    }
    choices.push({ value, label, isDefault });
    cursor -= 1;
  }
  if (choices.length === 0) return null;
  choices.reverse();

  let title = "Choose an option";
  for (let i = cursor; i >= 0 && i >= cursor - 5; i -= 1) {
    const trimmed = lines[i].trim();
    if (trimmed.endsWith(":") && trimmed.length > 1) {
      title = trimmed.slice(0, -1).trim();
      break;
    }
  }
  return { title, choices };
}

export function parseFxStatusJson(raw: string): FxAuthStatus | null {
  try {
    const obj = JSON.parse(raw) as Record<string, unknown>;
    const auth = typeof obj.auth === "string" ? obj.auth : "";
    if (!auth) return null;
    return {
      authenticated: auth.toLowerCase() !== "missing",
      auth,
      authRefreshable: Boolean(obj.auth_refreshable),
      authHelp: typeof obj.auth_help === "string" ? obj.auth_help : undefined,
      team: typeof obj.team === "string" ? obj.team : undefined,
      model: typeof obj.model === "string" ? obj.model : undefined,
      fxHome: typeof obj.fx_home === "string" ? obj.fx_home : undefined,
    };
  } catch {
    return null;
  }
}

async function readVersion(bin: string, extraEnv?: Record<string, string>): Promise<string | null> {
  try {
    const { stdout } = await execFileAsync(bin, ["--version"], {
      timeout: 4_000,
      env: extraEnv ? { ...process.env, ...extraEnv } : process.env,
    });
    const line = stdout.trim().split(/\r?\n/)[0]?.trim();
    return line || null;
  } catch {
    return null;
  }
}

async function readAuthStatus(runtime: FxResolvedRuntime): Promise<FxAuthStatus | null> {
  const cwd = await mkdtemp(path.join(tmpdir(), "review-ninja-fx-status-"));
  try {
    const { stdout } = await execFileAsync(runtime.bin, ["status", "--json"], {
      cwd,
      timeout: 6_000,
      env: { ...process.env, ...runtime.env },
    });
    return parseFxStatusJson(stdout);
  } catch {
    return null;
  } finally {
    await rm(cwd, { recursive: true, force: true }).catch(() => {});
  }
}

export async function getFxRuntimeStatus(): Promise<FxRuntimeStatusPayload> {
  const [method, provider, savedApiKey] = await Promise.all([
    getFxRuntimeMethod(),
    getFxProvider(),
    getSavedFxApiKey(),
  ]);
  const paths = defaultFxRuntimePaths();
  const [localBin, embedded] = await Promise.all([
    findLocalFxBinary(process.env, paths),
    findEmbeddedFxBinary(paths),
  ]);

  const autoSource: FxBinarySource | null = localBin ? "local" : embedded ? "embedded" : null;
  const autoLabel = localBin
    ? "Auto (Local CLI)"
    : embedded
      ? savedApiKey
        ? "Auto (Embedded - API Key)"
        : "Auto (Embedded - Sign In)"
      : "Auto (None)";

  let activeRuntime: FxResolvedRuntime | null = null;
  try {
    activeRuntime = await resolveFxRuntime({ method, savedApiKey, paths });
  } catch {
    activeRuntime = null;
  }

  const [localVersion, embeddedVersion, status] = await Promise.all([
    localBin ? readVersion(localBin, { FX_AUTO_UPGRADE: "0" }) : Promise.resolve(null),
    embedded ? readVersion(embedded.path, { FX_AUTO_UPGRADE: "0" }) : Promise.resolve(null),
    activeRuntime ? readAuthStatus(activeRuntime) : Promise.resolve(null),
  ]);

  return {
    method,
    provider,
    localInstalled: localBin !== null,
    localVersion,
    embeddedInstalled: embedded !== null,
    embeddedVersion,
    embeddedBundled: embedded?.isBundled ?? false,
    autoSource,
    autoLabel,
    activeSource: activeRuntime?.source ?? null,
    status,
    hasSavedApiKey: savedApiKey !== null,
    savedApiKeyProvider: savedApiKey?.provider ?? null,
  };
}

function fxReleasePlatformTarget(): string {
  const osName = platform();
  const cpu = arch();
  const targetOs = osName === "darwin" ? "macos" : osName === "linux" ? "linux" : null;
  const targetArch = cpu === "arm64" ? "aarch64" : cpu === "x64" ? "x86_64" : null;
  if (!targetOs || !targetArch) {
    throw new FxError(`Unsupported platform for embedded fx: ${osName}-${cpu}.`);
  }
  return `${targetOs}-${targetArch}`;
}

export async function installEmbeddedFx(
  destinationPath: string = defaultFxRuntimePaths().managedBinaryPath,
): Promise<{ version: string; path: string }> {
  const versionRes = await fetch("https://releases.fx.sh/latest.txt", {
    signal: AbortSignal.timeout(15_000),
  });
  if (!versionRes.ok) {
    throw new FxError("Could not check the latest fx release from releases.fx.sh.");
  }
  const version = (await versionRes.text()).trim();
  if (!/^v[0-9A-Za-z._-]+$/.test(version)) {
    throw new FxError("Received an invalid fx release version.");
  }

  const target = fxReleasePlatformTarget();
  const archiveUrl = `https://releases.fx.sh/${version}/fx-${target}.tar.gz`;
  const archiveRes = await fetch(archiveUrl, { signal: AbortSignal.timeout(60_000) });
  if (!archiveRes.ok) {
    throw new FxError(`Could not download embedded fx ${version}.`);
  }

  const staging = await mkdtemp(path.join(tmpdir(), "review-ninja-fx-install-"));
  try {
    const archivePath = path.join(staging, "fx.tar.gz");
    await writeFile(archivePath, Buffer.from(await archiveRes.arrayBuffer()));
    await execFileAsync("tar", ["-xzf", archivePath, "-C", staging], { timeout: 30_000 });

    const extracted = path.join(staging, "fx");
    await access(extracted, constants.F_OK);
    await chmod(extracted, 0o755);

    const parentDir = path.dirname(destinationPath);
    await mkdir(parentDir, { recursive: true });
    const tempDest = path.join(parentDir, `.fx.${randomBytes(6).toString("hex")}`);
    await rename(extracted, tempDest);
    await rename(tempDest, destinationPath);

    return { version, path: destinationPath };
  } finally {
    await rm(staging, { recursive: true, force: true }).catch(() => {});
  }
}

interface PendingProviderLogin {
  id: string;
  provider: FxProvider;
  status: "pending" | "completed" | "failed";
  prompt: FxLoginChoicePrompt | null;
  error?: string;
  sendInput: (value: string) => void;
  cancel: () => void;
  expiresAt: number;
}

const PROVIDER_LOGIN_TTL_MS = 5 * 60 * 1000;
const pendingProviderLogins = new Map<string, PendingProviderLogin>();

function pruneProviderLogins() {
  const now = Date.now();
  for (const [id, entry] of pendingProviderLogins) {
    if (entry.expiresAt <= now) {
      entry.cancel();
      pendingProviderLogins.delete(id);
    }
  }
}

export async function startFxProviderLogin(provider: FxProvider): Promise<FxProviderLoginStartPayload> {
  pruneProviderLogins();
  if (pendingProviderLogins.size >= 8) {
    const oldest = pendingProviderLogins.keys().next().value;
    if (oldest) {
      pendingProviderLogins.get(oldest)?.cancel();
      pendingProviderLogins.delete(oldest);
    }
  }

  await setFxProvider(provider);

  // Auto-install embedded fx if it isn't downloaded yet.
  const runtime: FxResolvedRuntime = await (async () => {
    try {
      return await resolveFxRuntime({ method: "embedded-oauth", includeApiKey: false });
    } catch {
      await installEmbeddedFx();
      return await resolveFxRuntime({ method: "embedded-oauth", includeApiKey: false });
    }
  })();

  const cwd = await mkdtemp(path.join(tmpdir(), "review-ninja-fx-provider-login-"));
  const child = spawn(runtime.bin, ["login", provider], {
    cwd,
    env: {
      ...process.env,
      ...runtime.env,
      FX_NO_OPEN_BROWSER: "1",
      FX_AUTO_UPGRADE: "0",
    },
    stdio: ["pipe", "pipe", "pipe"],
  });
  child.stdin?.on("error", () => {});

  let cleaned = false;
  const cleanup = () => {
    if (cleaned) return;
    cleaned = true;
    void rm(cwd, { recursive: true, force: true }).catch(() => {});
  };

  const timers: { overall?: ReturnType<typeof setTimeout> } = {};
  const cancel = () => {
    if (timers.overall) clearTimeout(timers.overall);
    try { child.stdin?.end(); } catch { /* ignore */ }
    if (!child.killed && child.exitCode === null) child.kill("SIGKILL");
    cleanup();
  };

  const loginId = randomBytes(24).toString("base64url");
  const meta = getFxProviderMeta(provider);
  let output = "";
  let scanOffset = 0;

  const entry: PendingProviderLogin = {
    id: loginId,
    provider,
    status: "pending",
    prompt: null,
    sendInput: (value: string) => {
      entry.prompt = null;
      scanOffset = output.length;
      try {
        child.stdin?.write(`${value}\n`);
      } catch {
        // ignore if already closed
      }
    },
    cancel,
    expiresAt: Date.now() + PROVIDER_LOGIN_TTL_MS,
  };

  let stderrText = "";
  child.stderr?.on("data", (chunk: Buffer) => {
    if (stderrText.length < 16 * 1024) stderrText += chunk.toString("utf8");
  });

  const started = await new Promise<{ authorizeUrl: string; userCode: string | null }>((resolve, reject) => {
    let settled = false;
    const startupTimer = setTimeout(() => {
      if (settled) return;
      settled = true;
      cancel();
      reject(new FxError(`Timed out starting ${meta.label} sign-in.`));
    }, 15_000);

    child.stdout?.on("data", (chunk: Buffer) => {
      if (output.length < 256 * 1024) output += chunk.toString("utf8");
      if (!settled) {
        const authorizeUrl = extractProviderAuthorizeUrl(output);
        if (!authorizeUrl) return;
        const userCode = extractUserCode(output);
        if (provider === "vercel" && !userCode && !output.includes("Waiting for")) return;
        settled = true;
        scanOffset = output.length;
        clearTimeout(startupTimer);
        resolve({ authorizeUrl, userCode });
      } else {
        const prompt = extractChoicePrompt(output.slice(scanOffset));
        if (prompt) {
          entry.prompt = prompt;
        }
      }
    });

    child.once("error", () => {
      clearTimeout(startupTimer);
      cleanup();
      entry.status = "failed";
      entry.prompt = null;
      entry.error = `Could not start ${meta.label} sign-in.`;
      if (!settled) {
        settled = true;
        reject(new FxError(entry.error));
      }
    });

    child.once("close", (code, sig) => {
      clearTimeout(startupTimer);
      if (timers.overall) clearTimeout(timers.overall);
      cleanup();
      entry.prompt = null;
      if (code === 0 && !sig) {
        entry.status = "completed";
        if (!settled) {
          settled = true;
          reject(new FxError(`Could not start ${meta.label} sign-in.`));
        }
      } else {
        entry.status = "failed";
        entry.error = stderrText.trim() || `${meta.label} sign-in did not complete. Try again.`;
        if (!settled) {
          settled = true;
          reject(new FxError(entry.error));
        }
      }
    });
  });

  timers.overall = setTimeout(() => {
    pendingProviderLogins.delete(loginId);
    cancel();
  }, PROVIDER_LOGIN_TTL_MS);

  pendingProviderLogins.set(loginId, entry);
  return {
    loginId,
    provider,
    authorizeUrl: started.authorizeUrl,
    userCode: started.userCode,
    acceptsManualInput: meta.acceptsManualInput,
  };
}

export function pollFxProviderLogin(loginId: string): FxProviderLoginPollPayload {
  pruneProviderLogins();
  const entry = pendingProviderLogins.get(loginId);
  if (!entry) {
    return { status: "failed", error: "Sign-in session expired. Try again." };
  }
  if (entry.status !== "pending") {
    pendingProviderLogins.delete(loginId);
  }
  return {
    status: entry.status,
    prompt: entry.prompt,
    ...(entry.error ? { error: entry.error } : {}),
  };
}

export function submitFxProviderLoginInput(loginId: string, value: string): boolean {
  pruneProviderLogins();
  const entry = pendingProviderLogins.get(loginId);
  if (!entry || entry.status !== "pending") return false;
  entry.sendInput(value.trim());
  return true;
}

export function cancelFxProviderLogin(loginId: string): void {
  const entry = pendingProviderLogins.get(loginId);
  if (!entry) return;
  pendingProviderLogins.delete(loginId);
  entry.cancel();
}

export async function logoutFx(): Promise<void> {
  let runtime: FxResolvedRuntime | null = null;
  try {
    runtime = await resolveFxRuntime({ method: "embedded-oauth", includeApiKey: false });
  } catch {
    return;
  }
  const cwd = await mkdtemp(path.join(tmpdir(), "review-ninja-fx-logout-"));
  try {
    for (const provider of ["vercel", "google", "codex", "grok"] as const) {
      await execFileAsync(runtime.bin, ["logout", provider], {
        cwd,
        timeout: 6_000,
        env: { ...process.env, ...runtime.env },
      }).catch(() => {});
    }
  } finally {
    await rm(cwd, { recursive: true, force: true }).catch(() => {});
  }
}
