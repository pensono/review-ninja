import "server-only";

import { existsSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import { DatabaseSync } from "node:sqlite";

import type { CursorSession } from "@/lib/sessions";
import { bySessionUpdate, draftTitle, parsePins, readSession, type HeaderRow } from "./cursor-sessions";

/** Where Cursor keeps its settings and sessions; `CURSOR_USER_DIR` points elsewhere. */
function userDir(): string {
  if (process.env.CURSOR_USER_DIR) return process.env.CURSOR_USER_DIR;
  const home = os.homedir();
  if (process.platform === "darwin") return path.join(home, "Library", "Application Support", "Cursor", "User");
  if (process.platform === "win32") {
    return path.join(process.env.APPDATA ?? path.join(home, "AppData", "Roaming"), "Cursor", "User");
  }
  return path.join(process.env.XDG_CONFIG_HOME ?? path.join(home, ".config"), "Cursor", "User");
}

/** Opens one of Cursor's databases without ever writing to it; null if Cursor has not made it. */
function open(file: string): DatabaseSync | null {
  return existsSync(file) ? new DatabaseSync(file, { readOnly: true }) : null;
}

function withDatabase<T>(file: string, fallback: T, read: (db: DatabaseSync) => T): T {
  const db = open(file);
  if (!db) return fallback;
  try {
    return read(db);
  } finally {
    db.close();
  }
}

function item(db: DatabaseSync, table: "ItemTable" | "cursorDiskKV", key: string): string | null {
  const row = db.prepare(`SELECT value FROM ${table} WHERE key = ?`).get(key) as { value: unknown } | undefined;
  if (row?.value == null) return null;
  return typeof row.value === "string" ? row.value : Buffer.from(row.value as Uint8Array).toString("utf8");
}

/**
 * The sessions pinned in Cursor's agents window, leaving out archived ones. The window keeps its pins in the
 * storage of a window with no folder open, rather than with the rest of Cursor's settings.
 */
export function pinnedSessions(): CursorSession[] {
  const dir = userDir();
  const pins = withDatabase(path.join(dir, "workspaceStorage", "empty-window", "state.vscdb"), [], (db) =>
    parsePins(item(db, "ItemTable", "cursor/pinnedComposers")),
  );
  if (pins.length === 0) return [];

  return withDatabase(path.join(dir, "globalStorage", "state.vscdb"), [], (db) => {
    const rows = db
      .prepare(
        `SELECT composerId, isArchived, lastUpdatedAt, value FROM composerHeaders
         WHERE composerId IN (${pins.map(() => "?").join(", ")})`,
      )
      .all(...pins) as { composerId: string; isArchived: number | null; lastUpdatedAt: number | null; value: string }[];
    const byId = new Map<string, HeaderRow>(
      rows.map((row) => [
        row.composerId,
        { id: row.composerId, archived: row.isArchived === 1, updatedAt: row.lastUpdatedAt, value: row.value },
      ]),
    );
    return pins
      .map((id) => {
        const row = byId.get(id);
        const unnamed = row && !row.archived && !/"name":"[^"]/.test(row.value);
        return readSession(id, row, unnamed ? draftTitle(item(db, "cursorDiskKV", `composerData:${id}`)) : null);
      })
      .filter((session): session is CursorSession => session !== null)
      .sort(bySessionUpdate);
  });
}

/** One pinned session, which is all the changes routes will act on. */
export function pinnedSession(id: string): CursorSession | null {
  return pinnedSessions().find((session) => session.id === id) ?? null;
}
