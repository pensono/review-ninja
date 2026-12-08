import { createHash } from "node:crypto";
import { existsSync, readFileSync, realpathSync, statSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import { DatabaseSync } from "node:sqlite";
import { fileURLToPath } from "node:url";

import { diffArrays } from "diff";

import { splitLines } from "@/lib/diff/patch";
import type { FileContent, FileStatus } from "@/lib/github/types";
import type { CursorTurn, LocalChangeKind, SessionFile } from "@/lib/sessions";
import { isBinary, isSafePath, isStaged, isUnstaged, stagedState, type StatusEntry } from "./git-parse";

const MAX_TURNS = 40;
const MAX_TEXT_BYTES = 2 * 1024 * 1024;
const MAX_FILES = 3000;
const CHECKPOINT_PREFIX = "agentHost:checkpoints:";
const CHECKPOINT_RANGE_END = "agentHost:checkpoints;";
const BASE_TURN_DIGITS = 12;

interface CheckpointRow {
  path?: string;
  before?: string;
}

interface SessionManifest {
  latestRootBlobIdHex?: string;
}

interface RootHeader {
  turns?: [number, number];
  lastTurn?: string;
}

interface FileCheckpoint {
  baseTurnCount: number;
  before: string | null;
}

interface TurnInfo {
  id: string;
  headline: string;
  at: string;
}

/** Cleans a user message's text into a single-line prompt headline. */
export function cleanTurnHeadline(text: string | null | undefined): string {
  if (!text) return "Turn";
  const stripped = text
    .replace(/<timestamp>[\s\S]*?<\/timestamp>/g, "")
    .replace(/<system_reminder>[\s\S]*?<\/system_reminder>/g, "")
    .replace(/<attached_files>[\s\S]*?<\/attached_files>/g, "")
    .replace(/<\/?user_query>/g, "");
  const line =
    stripped
      .split(/\r?\n/)
      .map((part) => part.trim())
      .find(Boolean) ?? "Turn";
  return line.length > 80 ? `${line.slice(0, 79)}…` : line;
}

/** Parses the 12-digit `baseTurnCount` from an `agentHost:checkpoints:<12-digit>:<hash>` key. */
export function parseCheckpointTurnIndex(key: string): number | null {
  if (!key.startsWith(CHECKPOINT_PREFIX)) return null;
  const start = CHECKPOINT_PREFIX.length;
  const digits = key.slice(start, start + BASE_TURN_DIGITS);
  if (!/^[0-9]{12}$/.test(digits)) return null;
  const after = key[start + BASE_TURN_DIGITS];
  if (after !== undefined && after !== ":") return null;
  return Number(digits);
}

function grokDir(override?: string): string {
  if (override) return override;
  const envDir = process.env.GROK_BUILD_DIR?.trim();
  if (envDir) return envDir;
  return path.join(os.homedir(), ".grok", "agent-host-daemon");
}

function isSafeSessionId(sessionId: string): boolean {
  return (
    Boolean(sessionId) &&
    !sessionId.startsWith("bc-") &&
    !sessionId.includes("/") &&
    !sessionId.includes("\\") &&
    sessionId !== "." &&
    sessionId !== ".."
  );
}

function withSessionDb<T>(sessionId: string, fallback: T, read: (db: DatabaseSync) => T, baseDir?: string): T {
  if (!isSafeSessionId(sessionId)) return fallback;
  const file = path.join(grokDir(baseDir), "sessions", sessionId, "session.sqlite");
  if (!existsSync(file)) return fallback;
  const db = new DatabaseSync(file, { readOnly: true });
  try {
    return read(db);
  } finally {
    db.close();
  }
}

function decodeText(value: unknown): string | null {
  if (value == null) return null;
  return typeof value === "string" ? value : Buffer.from(value as Uint8Array).toString("utf8");
}

function decodeBytes(value: unknown): Buffer | null {
  if (value == null) return null;
  if (typeof value === "string") return Buffer.from(value, "utf8");
  return Buffer.from(value as Uint8Array);
}

function readItemText(db: DatabaseSync, table: "ItemTable" | "cursorDiskKV", key: string): string | null {
  const row = db.prepare(`SELECT value FROM ${table} WHERE key = ?`).get(key) as { value: unknown } | undefined;
  return decodeText(row?.value);
}

function readBlobBytes(db: DatabaseSync, key: string): Buffer | null {
  const row = db.prepare("SELECT value FROM cursorDiskKV WHERE key = ?").get(key) as { value: unknown } | undefined;
  return decodeBytes(row?.value);
}

function safeRealpath(p: string): string | null {
  try {
    return realpathSync(p);
  } catch {
    return null;
  }
}

function matchRelative(candidate: string, bases: readonly string[]): string | null {
  for (const base of bases) {
    const prefix = base.endsWith(path.sep) ? base : base + path.sep;
    if (candidate.startsWith(prefix)) {
      const rel = candidate.slice(prefix.length).split(path.sep).join("/");
      return isSafePath(rel) ? rel : null;
    }
  }
  return null;
}

/** Resolves symlinks on `filePath`, falling back to its nearest existing ancestor when `filePath` was deleted. */
function resolveThroughSymlinks(filePath: string): string {
  const direct = safeRealpath(filePath);
  if (direct) return direct;
  let current = path.dirname(filePath);
  const tail = [path.basename(filePath)];
  while (current && current !== path.dirname(current)) {
    const real = safeRealpath(current);
    if (real) return path.join(real, ...tail.reverse());
    tail.push(path.basename(current));
    current = path.dirname(current);
  }
  return filePath;
}

export function relativeCheckpointPath(uriOrPath: string, root: string, realRoot: string | null): string | null {
  let posix = uriOrPath;
  if (uriOrPath.startsWith("file://")) {
    try {
      posix = fileURLToPath(uriOrPath);
    } catch {
      const stripped = uriOrPath.slice("file://".length);
      try {
        posix = decodeURIComponent(stripped);
      } catch {
        posix = stripped;
      }
    }
  }
  const normalized = path.normalize(posix);
  const bases = [root, realRoot].filter((v): v is string => Boolean(v));
  const direct = matchRelative(normalized, bases);
  if (direct) return direct;
  const resolved = resolveThroughSymlinks(normalized);
  if (resolved !== normalized) return matchRelative(resolved, bases);
  return null;
}

function formatTurnIndex(index: number): string {
  return String(index).padStart(BASE_TURN_DIGITS, "0");
}

function parseTurnCheckpointId(id: string): number | null {
  if (!/^[0-9]+$/.test(id)) return null;
  const parsed = Number(id);
  return Number.isSafeInteger(parsed) && parsed >= 0 ? parsed : null;
}

function loadCheckpoints(
  db: DatabaseSync,
  root: string,
  realRoot: string | null,
  fromTurn: number | null,
): { byPath: Map<string, FileCheckpoint[]>; turnIndices: number[] } {
  const lowerBound = fromTurn !== null && fromTurn > 0 ? `${CHECKPOINT_PREFIX}${formatTurnIndex(fromTurn)}:` : CHECKPOINT_PREFIX;
  const rows = db
    .prepare("SELECT key, value FROM ItemTable WHERE key >= ? AND key < ?")
    .all(lowerBound, CHECKPOINT_RANGE_END) as { key: string; value: unknown }[];

  const byPath = new Map<string, FileCheckpoint[]>();
  const turnSet = new Set<number>();

  for (const row of rows) {
    const baseTurnCount = parseCheckpointTurnIndex(row.key);
    if (baseTurnCount === null) continue;
    const raw = decodeText(row.value);
    if (!raw) continue;
    let parsed: CheckpointRow;
    try {
      parsed = JSON.parse(raw) as CheckpointRow;
    } catch {
      continue;
    }
    if (typeof parsed.path !== "string" || !parsed.path) continue;
    const rel = relativeCheckpointPath(parsed.path, root, realRoot);
    if (!rel) continue;
    const before = typeof parsed.before === "string" ? parsed.before : null;
    const list = byPath.get(rel);
    if (list) {
      list.push({ baseTurnCount, before });
    } else {
      byPath.set(rel, [{ baseTurnCount, before }]);
    }
    turnSet.add(baseTurnCount);
  }

  for (const entries of byPath.values()) {
    entries.sort((a, b) => a.baseTurnCount - b.baseTurnCount);
  }
  const turnIndices = [...turnSet].sort((a, b) => a - b);
  return { byPath, turnIndices };
}

function readWorktreeText(root: string, realRoot: string | null, relPath: string): string | null {
  if (!realRoot) return null;
  const full = path.join(root, relPath);
  const real = safeRealpath(full);
  if (!real || !real.startsWith(realRoot + path.sep)) return null;
  try {
    const info = statSync(real);
    if (!info.isFile() || info.size > MAX_TEXT_BYTES) return null;
    const bytes = readFileSync(real);
    if (isBinary(bytes)) return null;
    return bytes.toString("utf8");
  } catch {
    return null;
  }
}

function cachedWorktreeText(
  relPath: string,
  root: string,
  realRoot: string | null,
  cache: Map<string, string | null>,
): string | null {
  if (cache.has(relPath)) return cache.get(relPath) ?? null;
  const value = readWorktreeText(root, realRoot, relPath);
  cache.set(relPath, value);
  return value;
}

function reconstructFile(
  relPath: string,
  turnIndex: number,
  byPath: ReadonlyMap<string, FileCheckpoint[]>,
  root: string,
  realRoot: string | null,
  worktreeCache: Map<string, string | null>,
): string | null {
  const entries = byPath.get(relPath);
  if (entries) {
    const match = entries.find((entry) => entry.baseTurnCount >= turnIndex);
    if (match) return match.before;
  }
  return cachedWorktreeText(relPath, root, realRoot, worktreeCache);
}

// MARK: Minimal protobuf wire decoder for Grok Build turn blobs

interface ProtoField {
  field: number;
  varint?: number;
  bytes?: Buffer;
}

function decodeProtoFields(buf: Buffer): ProtoField[] {
  const out: ProtoField[] = [];
  let i = 0;
  const n = buf.length;
  while (i < n) {
    let tag = 0;
    let shift = 0;
    while (i < n) {
      const byte = buf[i++];
      tag |= (byte & 0x7f) << shift;
      if (!(byte & 0x80)) break;
      shift += 7;
      if (shift >= 35) return out;
    }
    const field = tag >>> 3;
    const wire = tag & 7;
    if (wire === 0) {
      let val = 0;
      let factor = 1;
      let bytes = 0;
      while (i < n) {
        const byte = buf[i++];
        val += (byte & 0x7f) * factor;
        if (!(byte & 0x80)) break;
        factor *= 128;
        bytes += 1;
        if (bytes >= 10) return out;
      }
      out.push({ field, varint: val });
    } else if (wire === 1) {
      if (i + 8 > n) break;
      i += 8;
    } else if (wire === 2) {
      let len = 0;
      let s = 0;
      while (i < n) {
        const byte = buf[i++];
        len |= (byte & 0x7f) << s;
        if (!(byte & 0x80)) break;
        s += 7;
        if (s >= 35) return out;
      }
      if (len < 0 || i + len > n) break;
      out.push({ field, bytes: buf.subarray(i, i + len) });
      i += len;
    } else if (wire === 5) {
      if (i + 4 > n) break;
      i += 4;
    } else {
      break;
    }
  }
  return out;
}

function loadRootHeader(db: DatabaseSync, sessionId: string, baseDir?: string): RootHeader | null {
  let rootHex: string | undefined;
  const rawManifest = readItemText(db, "ItemTable", "agentHost:sessionManifest");
  if (rawManifest) {
    try {
      const manifest = JSON.parse(rawManifest) as SessionManifest;
      rootHex = manifest.latestRootBlobIdHex;
    } catch {}
  }
  if (!rootHex) {
    try {
      const metaRaw = readFileSync(path.join(grokDir(baseDir), "sessions", sessionId, "meta.json"), "utf8");
      const meta = JSON.parse(metaRaw) as SessionManifest;
      rootHex = meta.latestRootBlobIdHex;
    } catch {}
  }
  if (!rootHex) return null;
  const rootBytes = readBlobBytes(db, `agentKv:blob:${rootHex}`);
  if (!rootBytes || rootBytes.length < 4) return null;
  const headerLength = rootBytes.readUInt32LE(0);
  if (headerLength <= 0 || 4 + headerLength > rootBytes.length) return null;
  try {
    return JSON.parse(rootBytes.subarray(4, 4 + headerLength).toString("utf8")) as RootHeader;
  } catch {
    return null;
  }
}

function resolveTurnBlobHex(db: DatabaseSync, baseTurnCount: number, rootHeader: RootHeader | null): string | null {
  if (Array.isArray(rootHeader?.turns) && rootHeader.turns.length >= 2) {
    const [start, end] = rootHeader.turns;
    const listedCount = Math.max(0, end - start);
    if (baseTurnCount < listedCount) {
      const ref = readBlobBytes(db, `agentHost:turns:${formatTurnIndex(start + baseTurnCount)}`);
      return ref && ref.length === 32 ? ref.toString("hex") : null;
    }
    if (baseTurnCount === listedCount && rootHeader.lastTurn) {
      return rootHeader.lastTurn;
    }
    return null;
  }
  const ref = readBlobBytes(db, `agentHost:turns:${formatTurnIndex(baseTurnCount)}`);
  return ref && ref.length === 32 ? ref.toString("hex") : null;
}

function loadTurnInfo(db: DatabaseSync, baseTurnCount: number, rootHeader: RootHeader | null): TurnInfo {
  const fallback: TurnInfo = { id: `turn:${baseTurnCount}`, headline: "Turn", at: "" };
  const turnHex = resolveTurnBlobHex(db, baseTurnCount, rootHeader);
  if (!turnHex) return fallback;
  const turnBlob = readBlobBytes(db, `agentKv:blob:${turnHex}`);
  if (!turnBlob) return fallback;

  // ConversationTurnStructure: field 1 = AgentConversationTurnStructure
  const agentTurnBytes = decodeProtoFields(turnBlob).find((f) => f.field === 1)?.bytes;
  if (!agentTurnBytes) return fallback;
  const agentFields = decodeProtoFields(agentTurnBytes);
  const userRef = agentFields.find((f) => f.field === 1)?.bytes;
  if (!userRef || userRef.length !== 32) return fallback;
  const fallbackMsgId = agentFields.find((f) => f.field === 10)?.bytes?.toString("utf8");

  const userBlob = readBlobBytes(db, `agentKv:blob:${userRef.toString("hex")}`);
  if (!userBlob) return fallback;

  const userFields = decodeProtoFields(userBlob);
  let text = userFields.find((f) => f.field === 1)?.bytes?.toString("utf8") ?? "";
  if (!text) {
    const textBlobRef = userFields.find((f) => f.field === 18)?.bytes;
    if (textBlobRef && textBlobRef.length === 32) {
      const spilled = readBlobBytes(db, `agentKv:blob:${textBlobRef.toString("hex")}`);
      if (spilled) text = spilled.toString("utf8");
    }
  }
  const messageId = userFields.find((f) => f.field === 2)?.bytes?.toString("utf8");
  const dateMs =
    userFields.find((f) => f.field === 25)?.varint ?? userFields.find((f) => f.field === 26)?.varint ?? null;
  const at = dateMs !== null && Number.isFinite(dateMs) && dateMs > 0 ? new Date(dateMs).toISOString() : "";
  const id = messageId || fallbackMsgId || fallback.id;
  return { id, headline: cleanTurnHeadline(text), at };
}

function countLineDiff(oldText: string, newText: string): { additions: number; deletions: number } {
  const oldLines = splitLines(oldText);
  const newLines = splitLines(newText);
  let additions = 0;
  let deletions = 0;
  for (const part of diffArrays(oldLines, newLines)) {
    if (part.added) additions += part.value.length;
    else if (part.removed) deletions += part.value.length;
  }
  return { additions, deletions };
}

/** Lists recent turns of `sessionId` that modified at least one file in `root`, oldest first. */
export function loadCursorTurns(sessionId: string, root: string, grokBuildBaseDir?: string): CursorTurn[] {
  return withSessionDb(
    sessionId,
    [],
    (db) => {
      const realRoot = safeRealpath(root);
      const { byPath, turnIndices } = loadCheckpoints(db, root, realRoot, null);
      if (turnIndices.length === 0) return [];

      const filesByTurn = new Map<number, string[]>();
      for (const [relPath, entries] of byPath) {
        for (const entry of entries) {
          const list = filesByTurn.get(entry.baseTurnCount);
          if (list) list.push(relPath);
          else filesByTurn.set(entry.baseTurnCount, [relPath]);
        }
      }

      const worktreeCache = new Map<string, string | null>();
      const changedTurns: Array<{ startT: number; endT: number | null; changed: number }> = [];

      for (let i = 0; i < turnIndices.length; i += 1) {
        const startT = turnIndices[i];
        const endT = i + 1 < turnIndices.length ? turnIndices[i + 1] : null;
        const candidates = filesByTurn.get(startT) ?? [];
        let changed = 0;
        for (const relPath of candidates) {
          const baseText = reconstructFile(relPath, startT, byPath, root, realRoot, worktreeCache);
          const headText =
            endT !== null
              ? reconstructFile(relPath, endT, byPath, root, realRoot, worktreeCache)
              : cachedWorktreeText(relPath, root, realRoot, worktreeCache);
          if (baseText !== headText) changed += 1;
        }
        if (changed > 0) {
          changedTurns.push({ startT, endT, changed });
        }
      }

      if (changedTurns.length === 0) return [];
      const trimmed = changedTurns.length > MAX_TURNS ? changedTurns.slice(-MAX_TURNS) : changedTurns;
      const rootHeader = loadRootHeader(db, sessionId, grokBuildBaseDir);

      return trimmed.map((item, index) => {
        const info = loadTurnInfo(db, item.startT, rootHeader);
        return {
          id: info.id,
          number: index + 1,
          headline: info.headline,
          at: info.at,
          startCheckpointId: String(item.startT),
          endCheckpointId: item.endT === null ? null : String(item.endT),
          changedFiles: item.changed,
        };
      });
    },
    grokBuildBaseDir,
  );
}

/** Reconstructs a single file's content at `checkpointId` (a `baseTurnCount` string). */
export function checkpointFileContent(
  sessionId: string,
  checkpointId: string,
  root: string,
  relPath: string,
  grokBuildBaseDir?: string,
): FileContent {
  if (!isSafePath(relPath)) return { text: null, reason: "missing" };
  const turnIndex = parseTurnCheckpointId(checkpointId);
  if (turnIndex === null) return { text: null, reason: "missing" };

  return withSessionDb<FileContent>(
    sessionId,
    { text: null, reason: "missing" },
    (db) => {
      const realRoot = safeRealpath(root);
      const { byPath } = loadCheckpoints(db, root, realRoot, turnIndex);
      const worktreeCache = new Map<string, string | null>();
      const text = reconstructFile(relPath, turnIndex, byPath, root, realRoot, worktreeCache);
      if (text === null) return { text: null, reason: "missing" };
      const bytes = Buffer.from(text, "utf8");
      if (bytes.byteLength > MAX_TEXT_BYTES) return { text: null, reason: "too-large" };
      if (isBinary(bytes)) return { text: null, reason: "binary" };
      return { text, reason: null };
    },
    grokBuildBaseDir,
  );
}

/** Computes changed files between `startCheckpointId` and either `endCheckpointId` or the live working tree. */
export function diffCheckpointFiles(
  sessionId: string,
  root: string,
  startCheckpointId: string,
  endCheckpointId: string | null,
  statusByPath: ReadonlyMap<string, StatusEntry>,
  grokBuildBaseDir?: string,
): { files: SessionFile[]; truncated: boolean } {
  const startT = parseTurnCheckpointId(startCheckpointId);
  if (startT === null) return { files: [], truncated: false };
  const endT = endCheckpointId === null ? null : parseTurnCheckpointId(endCheckpointId);
  if (endCheckpointId !== null && endT === null) return { files: [], truncated: false };

  return withSessionDb(
    sessionId,
    { files: [], truncated: false },
    (db) => {
      const realRoot = safeRealpath(root);
      const { byPath } = loadCheckpoints(db, root, realRoot, startT);

      const candidates: string[] = [];
      for (const [relPath, entries] of byPath) {
        const touched = entries.some(
          (entry) => entry.baseTurnCount >= startT && (endT === null || entry.baseTurnCount < endT),
        );
        if (touched) candidates.push(relPath);
      }
      candidates.sort();

      const worktreeCache = new Map<string, string | null>();
      const files: SessionFile[] = [];
      let totalChanged = 0;
      const isLive = endT === null;

      for (const rel of candidates) {
        const baseText = reconstructFile(rel, startT, byPath, root, realRoot, worktreeCache);
        const headText =
          endT !== null
            ? reconstructFile(rel, endT, byPath, root, realRoot, worktreeCache)
            : cachedWorktreeText(rel, root, realRoot, worktreeCache);
        if (baseText === headText) continue;
        totalChanged += 1;
        if (files.length >= MAX_FILES) continue;

        let status: FileStatus;
        let additions = 0;
        let deletions = 0;
        if (baseText === null && headText !== null) {
          status = "added";
          additions = headText === "" ? 0 : splitLines(headText).length;
        } else if (baseText !== null && headText === null) {
          status = "removed";
          deletions = baseText === "" ? 0 : splitLines(baseText).length;
        } else if (baseText !== null && headText !== null) {
          status = "modified";
          ({ additions, deletions } = countLineDiff(baseText, headText));
        } else {
          continue;
        }

        const gitEntry = isLive ? statusByPath.get(rel) : undefined;
        const local: LocalChangeKind | null =
          isLive && gitEntry && (isStaged(gitEntry) || isUnstaged(gitEntry)) ? "uncommitted" : null;
        const version = createHash("sha1")
          .update(startCheckpointId)
          .update("\0")
          .update(endCheckpointId ?? "worktree")
          .update("\0")
          .update(rel)
          .update("\0")
          .update(baseText ?? "<missing>")
          .update("\0")
          .update(headText ?? "<missing>")
          .digest("hex")
          .slice(0, 12);

        files.push({
          path: rel,
          previousPath: null,
          status,
          additions,
          deletions,
          patch: null,
          viewed: isLive ? stagedState(gitEntry) : "UNVIEWED",
          staged: isLive && gitEntry ? isStaged(gitEntry) : false,
          version,
          local,
        });
      }

      return { files, truncated: totalChanged > MAX_FILES };
    },
    grokBuildBaseDir,
  );
}
