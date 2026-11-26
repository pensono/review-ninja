import type { CursorSession } from "@/lib/sessions";

/** A row of Cursor's `composerHeaders` table, which holds a summary of each session. */
export interface HeaderRow {
  id: string;
  archived: boolean;
  /** Milliseconds since the epoch. */
  updatedAt: number | null;
  /** The summary itself, as JSON. */
  value: string;
}

interface Header {
  name?: string;
  workspaceIdentifier?: { uri?: { fsPath?: string } };
  trackedGitRepos?: {
    repoPath?: string;
    branches?: { branchName?: string; lastInteractionAt?: number }[];
  }[];
}

/** The session ids in Cursor's `cursor/pinnedComposers` setting, in the order pinned. */
export function parsePins(value: string | null): string[] {
  if (!value) return [];
  try {
    const parsed: unknown = JSON.parse(value);
    return Array.isArray(parsed) ? parsed.filter((id): id is string => typeof id === "string") : [];
  } catch {
    return [];
  }
}

/** The first line of a session's unsent prompt, which names a draft that has no name of its own yet. */
export function draftTitle(composerData: string | null): string | null {
  if (!composerData) return null;
  try {
    const { text } = JSON.parse(composerData) as { text?: unknown };
    if (typeof text !== "string") return null;
    const line = text
      .split("\n")
      .map((part) => part.trim())
      .find(Boolean);
    return line ? (line.length > 80 ? `${line.slice(0, 79)}…` : line) : null;
  } catch {
    return null;
  }
}

/** The repository a folder is a checkout of: the one a Cursor worktree was made from, else the folder's name. */
export function projectOf(folder: string): string {
  const parts = folder.split(/[\\/]/).filter(Boolean);
  const at = parts.lastIndexOf("worktrees");
  if (at > 0 && parts[at - 1] === ".cursor" && parts.length > at + 2) return parts[at + 1];
  return parts.at(-1) ?? folder;
}

/**
 * A pinned session as its summary describes it. Null when it is archived. A session with no summary on this
 * computer, such as a cloud agent, is listed without a folder.
 */
export function readSession(id: string, row: HeaderRow | undefined, draft: string | null): CursorSession | null {
  if (!row) {
    const name = id.startsWith("bc-") ? "Cloud agent" : "Session";
    return { id, name, folder: null, project: null, branch: null, updatedAt: null };
  }
  if (row.archived) return null;
  let header: Header = {};
  try {
    header = JSON.parse(row.value) as Header;
  } catch {}

  const repos = header.trackedGitRepos ?? [];
  const workspace = header.workspaceIdentifier?.uri?.fsPath;
  const repo = repos.find((tracked) => tracked.repoPath === workspace) ?? repos[0];
  const folder = workspace ?? repo?.repoPath ?? null;
  const latest = (repo?.branches ?? []).reduce<{ branchName?: string; lastInteractionAt?: number } | undefined>(
    (best, branch) => ((branch.lastInteractionAt ?? 0) >= (best?.lastInteractionAt ?? 0) ? branch : best),
    undefined,
  );

  return {
    id,
    name: header.name?.trim() || draft || "New Agent",
    folder,
    project: folder ? projectOf(folder) : null,
    branch: latest?.branchName ?? null,
    updatedAt: row.updatedAt === null ? null : new Date(row.updatedAt).toISOString(),
  };
}

/** Most recently updated first, as Cursor lists them; those it knows nothing about last. */
export function bySessionUpdate(a: CursorSession, b: CursorSession): number {
  return (b.updatedAt ?? "").localeCompare(a.updatedAt ?? "");
}
