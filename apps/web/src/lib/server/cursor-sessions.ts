import type { CursorSession } from "@/lib/sessions";

/** Metadata stored by Grok Build in `~/.grok/agent-host-daemon/sessions/<sessionId>/meta.json`. */
export interface SessionMeta {
  sessionId?: string;
  title?: string;
  isArchived?: boolean;
  pinnedAtMs?: number;
  updatedAtMs?: number;
  createdAtMs?: number;
  workspacePaths?: string[];
  latestRootBlobIdHex?: string;
}

/**
 * The repository a folder is a checkout of: the one a Grok Build or Cursor worktree was made from, else the
 * folder's name.
 */
export function projectOf(folder: string): string {
  const parts = folder.split(/[\\/]/).filter(Boolean);
  const at = parts.lastIndexOf("worktrees");
  if (at > 0 && parts.length > at + 2) {
    const isCursor = parts[at - 1] === ".cursor";
    const isGrokBuild = at > 1 && parts[at - 2] === ".grok" && parts[at - 1] === "build-desktop";
    if (isCursor || isGrokBuild) return parts[at + 1];
  }
  return parts.at(-1) ?? folder;
}

/**
 * Converts a Grok Build `meta.json` record into a `CursorSession` when it is pinned and not archived.
 */
export function readSession(fallbackId: string, meta: SessionMeta): CursorSession | null {
  if (meta.isArchived === true) return null;
  if (typeof meta.pinnedAtMs !== "number" || !Number.isFinite(meta.pinnedAtMs) || meta.pinnedAtMs <= 0) return null;

  const id = meta.sessionId?.trim() || fallbackId;
  if (!id) return null;

  const folder = meta.workspacePaths?.find((p) => typeof p === "string" && p.trim().length > 0) ?? null;
  const timestampMs =
    typeof meta.updatedAtMs === "number" && Number.isFinite(meta.updatedAtMs)
      ? meta.updatedAtMs
      : typeof meta.createdAtMs === "number" && Number.isFinite(meta.createdAtMs)
        ? meta.createdAtMs
        : null;

  return {
    id,
    name: meta.title?.trim() || "New Agent",
    folder,
    project: folder ? projectOf(folder) : null,
    branch: null,
    updatedAt: timestampMs === null ? null : new Date(timestampMs).toISOString(),
  };
}

/** Most recently updated first; those without a timestamp last. */
export function bySessionUpdate(a: CursorSession, b: CursorSession): number {
  return (b.updatedAt ?? "").localeCompare(a.updatedAt ?? "");
}
