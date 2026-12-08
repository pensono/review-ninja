import "server-only";

import { readdirSync, readFileSync, statSync } from "node:fs";
import os from "node:os";
import path from "node:path";

import type { CursorSession } from "@/lib/sessions";
import { bySessionUpdate, readSession, type SessionMeta } from "./cursor-sessions";
import { githubRepoOf } from "./git-parse";

/** Reads the live branch and GitHub remotes (`"owner/repo"`) directly from a checkout's `.git` metadata. */
function gitMetadata(folder: string): { branch: string | null; repos: string[] } {
  const dotGit = path.join(folder, ".git");
  let gitDir: string;
  try {
    const info = statSync(dotGit);
    if (info.isDirectory()) {
      gitDir = dotGit;
    } else {
      const pointer = readFileSync(dotGit, "utf8").trim();
      if (!pointer.startsWith("gitdir:")) return { branch: null, repos: [] };
      gitDir = path.resolve(folder, pointer.slice("gitdir:".length).trim());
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

/** Where Grok Build's local agent host daemon keeps sessions; `GROK_BUILD_DIR` points elsewhere. */
export function grokBuildDir(override?: string): string {
  if (override) return override;
  const envDir = process.env.GROK_BUILD_DIR?.trim();
  if (envDir) return envDir;
  return path.join(os.homedir(), ".grok", "agent-host-daemon");
}

/** Whether Grok Build's local sessions directory exists on this machine. */
export function hasCursorLocalDatabase(dirOverride?: string): boolean {
  try {
    return statSync(path.join(grokBuildDir(dirOverride), "sessions")).isDirectory();
  } catch {
    return false;
  }
}

function readPinnedSessionFromDir(sessionsDir: string, entryId: string): CursorSession | null {
  let raw: string;
  try {
    raw = readFileSync(path.join(sessionsDir, entryId, "meta.json"), "utf8");
  } catch {
    return null;
  }
  let meta: SessionMeta;
  try {
    meta = JSON.parse(raw) as SessionMeta;
  } catch {
    return null;
  }
  const session = readSession(entryId, meta);
  if (!session?.folder) return session;
  const git = gitMetadata(session.folder);
  return {
    ...session,
    branch: git.branch ?? session.branch,
    ...(git.repos.length > 0 ? { repos: git.repos } : {}),
  };
}

/** The sessions pinned in Grok Build, leaving out archived ones. */
export function pinnedSessions(dirOverride?: string): CursorSession[] {
  const sessionsDir = path.join(grokBuildDir(dirOverride), "sessions");
  let entries: string[];
  try {
    entries = readdirSync(sessionsDir);
  } catch {
    return [];
  }

  const sessions: CursorSession[] = [];
  for (const entry of entries) {
    if (entry.startsWith(".")) continue;
    const session = readPinnedSessionFromDir(sessionsDir, entry);
    if (session) sessions.push(session);
  }
  return sessions.sort(bySessionUpdate);
}

/** One pinned session, which is all the changes routes will act on. */
export function pinnedSession(id: string, dirOverride?: string): CursorSession | null {
  if (!id || id.includes("/") || id.includes("\\") || id === "." || id === "..") return null;
  const sessionsDir = path.join(grokBuildDir(dirOverride), "sessions");
  const direct = readPinnedSessionFromDir(sessionsDir, id);
  if (direct && direct.id === id) return direct;
  return pinnedSessions(dirOverride).find((session) => session.id === id) ?? null;
}
