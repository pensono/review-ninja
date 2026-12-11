import "server-only";

import { execFile } from "node:child_process";
import { existsSync, readFileSync, statSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import { promisify } from "node:util";

import type { PreviewPage } from "@/lib/github/types";
import { githubRepoOf } from "./git-parse";

const execFileAsync = promisify(execFile);

export interface PortlessSession {
  hostname: string;
  url: string;
  label: string;
  port: number;
  pid: number;
  cwd: string | null;
  repoRoot: string | null;
  branch: string | null;
  repos: string[];
}

interface RawPortlessRoute {
  hostname?: unknown;
  port?: unknown;
  pid?: unknown;
}

/** Default `portless` state directory (`PORTLESS_STATE_DIR` -> `~/.portless` -> `/tmp/portless`). */
export function defaultPortlessStateDir(): string {
  const custom = process.env.PORTLESS_STATE_DIR?.trim();
  if (custom) return custom;
  const homeDir = path.join(os.homedir(), ".portless");
  if (existsSync(path.join(homeDir, "routes.json"))) return homeDir;
  const tmpDir = "/tmp/portless";
  if (existsSync(path.join(tmpDir, "routes.json"))) return tmpDir;
  return homeDir;
}

/** Whether a local process ID exists (`EPERM` still means the process is alive, e.g. elevated root proxy). */
export function isProcessAlive(pid: number): boolean {
  if (!Number.isInteger(pid) || pid <= 0) return false;
  try {
    process.kill(pid, 0);
    return true;
  } catch (error: unknown) {
    return (error as NodeJS.ErrnoException)?.code === "EPERM";
  }
}

/** Builds a friendly chip label from a portless hostname, e.g. `6075da.research.localhost` -> `Local · research`. */
export function portlessAppLabel(hostname: string): string {
  const lower = hostname.toLowerCase();
  const stripped = lower.endsWith(".localhost")
    ? lower.slice(0, -".localhost".length)
    : lower.endsWith(".local")
      ? lower.slice(0, -".local".length)
      : lower;
  const segments = stripped.split(".").filter(Boolean);
  const app = segments[segments.length - 1];
  return app ? `Local · ${app}` : "Local";
}

/** Builds the browser URL for a portless route given proxy TLS and port settings. */
export function portlessRouteUrl(hostname: string, tls: boolean, proxyPort: number): string {
  const scheme = tls ? "https" : "http";
  const isDefaultPort = (tls && proxyPort === 443) || (!tls && proxyPort === 80);
  return isDefaultPort ? `${scheme}://${hostname}/` : `${scheme}://${hostname}:${proxyPort}/`;
}

/** Walks up from `folder` to the nearest directory containing a `.git` file or directory. */
export function findGitRoot(folder: string): string | null {
  let current = path.resolve(folder);
  while (true) {
    if (existsSync(path.join(current, ".git"))) return current;
    const parent = path.dirname(current);
    if (parent === current) return null;
    current = parent;
  }
}

function readGitMetadata(repoRoot: string): { branch: string | null; repos: string[] } {
  const dotGit = path.join(repoRoot, ".git");
  let gitDir: string;
  try {
    const info = statSync(dotGit);
    if (info.isDirectory()) {
      gitDir = dotGit;
    } else {
      const pointer = readFileSync(dotGit, "utf8").trim();
      if (!pointer.startsWith("gitdir:")) return { branch: null, repos: [] };
      gitDir = path.resolve(repoRoot, pointer.slice("gitdir:".length).trim());
    }
  } catch {
    return { branch: null, repos: [] };
  }

  let branch: string | null = null;
  try {
    const head = readFileSync(path.join(gitDir, "HEAD"), "utf8").trim();
    if (head.startsWith("ref: refs/heads/")) branch = head.slice("ref: refs/heads/".length);
  } catch {}

  let commonDir = gitDir;
  try {
    const common = readFileSync(path.join(gitDir, "commondir"), "utf8").trim();
    if (common) commonDir = path.resolve(gitDir, common);
  } catch {}

  const repos: string[] = [];
  try {
    const config = readFileSync(path.join(commonDir, "config"), "utf8");
    let inRemote = false;
    for (const rawLine of config.split(/\r?\n/)) {
      const line = rawLine.trim();
      if (line.startsWith("[")) {
        inRemote = line.toLowerCase().startsWith("[remote ");
        continue;
      }
      if (!inRemote) continue;
      const equals = line.indexOf("=");
      if (equals === -1) continue;
      if (line.slice(0, equals).trim().toLowerCase() !== "url") continue;
      const repo = githubRepoOf(line.slice(equals + 1).trim());
      if (repo && !repos.includes(repo)) repos.push(repo);
    }
  } catch {}

  return { branch, repos };
}

/** Batch-resolves working directories for a list of local PIDs in a single `lsof` invocation. */
export async function resolveProcessCwds(pids: readonly number[]): Promise<Map<number, string>> {
  const map = new Map<number, string>();
  if (pids.length === 0) return map;
  try {
    const { stdout } = await execFileAsync(
      "lsof",
      ["-a", "-d", "cwd", "-Fn", "-p", pids.join(",")],
      { timeout: 2000, maxBuffer: 256 * 1024 },
    );
    let currentPid: number | null = null;
    for (const line of stdout.split(/\r?\n/)) {
      if (line.startsWith("p")) {
        const parsed = Number.parseInt(line.slice(1), 10);
        currentPid = Number.isInteger(parsed) ? parsed : null;
      } else if (line.startsWith("n") && currentPid !== null) {
        const dir = line.slice(1).trim();
        if (dir) map.set(currentPid, path.resolve(dir));
      }
    }
  } catch {
    // lsof unavailable or returned non-zero; fall back to empty map.
  }
  return map;
}

/** Reads all live `portless` sessions from `stateDir`. */
export async function activePortlessSessions(options?: {
  stateDir?: string;
  isAlive?: (pid: number) => boolean;
  resolveCwds?: (pids: readonly number[]) => Promise<Map<number, string>>;
}): Promise<PortlessSession[]> {
  const stateDir = options?.stateDir ?? defaultPortlessStateDir();
  const alive = options?.isAlive ?? isProcessAlive;
  const resolveCwds = options?.resolveCwds ?? resolveProcessCwds;

  const routesPath = path.join(stateDir, "routes.json");
  if (!existsSync(routesPath)) return [];

  try {
    const proxyPidText = readFileSync(path.join(stateDir, "proxy.pid"), "utf8").trim();
    const proxyPid = Number.parseInt(proxyPidText, 10);
    if (Number.isInteger(proxyPid) && !alive(proxyPid)) return [];
  } catch {
    // Missing proxy.pid: continue and validate individual route PIDs.
  }

  let portText: string | null = null;
  let tlsText: string | null = null;
  try {
    portText = readFileSync(path.join(stateDir, "proxy.port"), "utf8").trim();
  } catch {}
  try {
    tlsText = readFileSync(path.join(stateDir, "proxy.tls"), "utf8").trim();
  } catch {}

  const parsedPort = portText ? Number.parseInt(portText, 10) : Number.NaN;
  const validPort = Number.isInteger(parsedPort) && parsedPort > 0 ? parsedPort : null;
  const tls = tlsText === "1" || (tlsText === null && validPort === 443);
  const proxyPort = validPort ?? (tls ? 443 : 80);

  let rawRoutes: RawPortlessRoute[];
  try {
    const parsed = JSON.parse(readFileSync(routesPath, "utf8")) as unknown;
    if (!Array.isArray(parsed)) return [];
    rawRoutes = parsed as RawPortlessRoute[];
  } catch {
    return [];
  }

  const liveRoutes = rawRoutes
    .filter(
      (r): r is { hostname: string; port: number; pid: number } =>
        typeof r.hostname === "string" &&
        r.hostname.length > 0 &&
        typeof r.port === "number" &&
        typeof r.pid === "number" &&
        r.pid > 0 &&
        alive(r.pid),
    );

  if (liveRoutes.length === 0) return [];

  const cwds = await resolveCwds(liveRoutes.map((r) => r.pid));
  const gitCache = new Map<string, { repoRoot: string | null; branch: string | null; repos: string[] }>();

  const sessions: PortlessSession[] = [];
  for (const route of liveRoutes) {
    const cwd = cwds.get(route.pid) ?? null;
    let meta = { repoRoot: null as string | null, branch: null as string | null, repos: [] as string[] };
    if (cwd) {
      const cached = gitCache.get(cwd);
      if (cached) {
        meta = cached;
      } else {
        const repoRoot = findGitRoot(cwd);
        if (repoRoot) {
          const info = readGitMetadata(repoRoot);
          meta = { repoRoot, branch: info.branch, repos: info.repos };
        }
        gitCache.set(cwd, meta);
      }
    }

    sessions.push({
      hostname: route.hostname,
      url: portlessRouteUrl(route.hostname, tls, proxyPort),
      label: portlessAppLabel(route.hostname),
      port: route.port,
      pid: route.pid,
      cwd,
      repoRoot: meta.repoRoot,
      branch: meta.branch,
      repos: meta.repos,
    });
  }

  return sessions;
}

/** Matches live `portless` sessions to a local checkout folder and/or GitHub `(owner/repo, branch)`. */
export function matchingPortlessSessions(
  sessions: readonly PortlessSession[],
  target: { folder?: string | null; repo?: string | null; repos?: readonly string[]; branch?: string | null },
): PortlessSession[] {
  const normalizedFolder = target.folder ? path.resolve(target.folder).replace(/\/+$/, "") : null;
  const normalizedRepos = new Set<string>();
  for (const r of target.repos ?? []) {
    const trimmed = r.trim().toLowerCase();
    if (trimmed) normalizedRepos.add(trimmed);
  }
  const singleRepo = target.repo?.trim().toLowerCase();
  if (singleRepo) normalizedRepos.add(singleRepo);
  const normalizedBranch = target.branch?.trim() || null;

  const seenUrls = new Set<string>();
  const matched: PortlessSession[] = [];

  for (const session of sessions) {
    const folderMatches =
      normalizedFolder !== null &&
      (session.repoRoot === normalizedFolder ||
        session.cwd === normalizedFolder ||
        Boolean(session.cwd && session.cwd.startsWith(`${normalizedFolder}/`)));

    const branchMatches =
      normalizedRepos.size > 0 &&
      normalizedBranch !== null &&
      session.branch === normalizedBranch &&
      session.repos.some((r) => normalizedRepos.has(r));

    if (!folderMatches && !branchMatches) continue;
    if (seenUrls.has(session.url)) continue;
    seenUrls.add(session.url);
    matched.push(session);
  }

  return matched.sort((a, b) => a.label.localeCompare(b.label) || a.hostname.localeCompare(b.hostname));
}

/** Returns `PreviewPage` entries for any live `portless` dev servers matching the branch/folder. */
export async function discoverPortlessPages(target: {
  folder?: string | null;
  repo?: string | null;
  repos?: readonly string[];
  branch?: string | null;
}): Promise<PreviewPage[]> {
  const hasRepo = Boolean(target.repo?.trim() || target.repos?.some((r) => r.trim()));
  if (!target.folder && !(hasRepo && target.branch)) return [];
  const active = await activePortlessSessions();
  return matchingPortlessSessions(active, target).map((session) => ({
    label: session.label,
    url: session.url,
  }));
}
