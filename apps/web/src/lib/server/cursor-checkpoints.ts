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
const MAX_BUBBLES_TO_SCAN = 80;
const MAX_TEXT_BYTES = 2 * 1024 * 1024;
const MAX_FILES = 3000;
const SQL_BATCH_SIZE = 150;

export interface CursorDiffHunk {
  original: {
    startLineNumber: number;
    endLineNumberExclusive: number;
  };
  modified: string[];
}

interface ComposerData {
  headerLog?: { chunkCount?: number };
  fullConversationHeadersOnly?: Array<{
    bubbleId?: string;
    type?: number;
    grouping?: { isSimulatedMsg?: boolean };
  }>;
  originalFileStates?: Record<
    string,
    {
      isNewlyCreated?: boolean;
      content?: string;
      contentKey?: string;
    }
  >;
}

interface UserBubble {
  type?: number;
  text?: string;
  createdAt?: string;
  checkpointId?: string;
}

interface CheckpointRecord {
  files?: Array<{
    uri?: { path?: string; external?: string };
    originalModelDiffWrtV0?: CursorDiffHunk[];
  }>;
  nonExistentFiles?: Array<{
    uri?: { path?: string; external?: string };
  }>;
}

interface ParsedCheckpoint {
  files: Map<string, CursorDiffHunk[]>;
  nonExistent: Set<string>;
}

interface TrackedFile {
  isNewlyCreated: boolean;
  inlineContent?: string;
  contentKey?: string;
}

/** Reconstructs a file's text at a checkpoint by applying Cursor's `originalModelDiffWrtV0` hunks onto `v0`. */
export function applyCheckpointDiff(v0: string, hunks: readonly CursorDiffHunk[]): string {
  if (hunks.length === 0) return v0;
  const lines = v0.split("\n");
  const sorted = [...hunks].sort((a, b) => a.original.startLineNumber - b.original.startLineNumber);
  const out: string[] = [];
  let pos = 1;
  for (const hunk of sorted) {
    const start = Math.max(pos, Math.min(hunk.original.startLineNumber, lines.length + 1));
    const endExclusive = Math.max(start, Math.min(hunk.original.endLineNumberExclusive, lines.length + 1));
    if (pos < start) {
      out.push(...lines.slice(pos - 1, start - 1));
    }
    out.push(...hunk.modified);
    pos = endExclusive;
  }
  if (pos <= lines.length) {
    out.push(...lines.slice(pos - 1));
  }
  return out.join("\n");
}

/** Cleans a user bubble's text into a single-line prompt headline. */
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

function userDir(override?: string): string {
  if (override) return override;
  if (process.env.CURSOR_USER_DIR) return process.env.CURSOR_USER_DIR;
  const home = os.homedir();
  if (process.platform === "darwin") return path.join(home, "Library", "Application Support", "Cursor", "User");
  if (process.platform === "win32") {
    return path.join(process.env.APPDATA ?? path.join(home, "AppData", "Roaming"), "Cursor", "User");
  }
  return path.join(process.env.XDG_CONFIG_HOME ?? path.join(home, ".config"), "Cursor", "User");
}

function withGlobalDb<T>(fallback: T, read: (db: DatabaseSync) => T, cursorDir?: string): T {
  const file = path.join(userDir(cursorDir), "globalStorage", "state.vscdb");
  if (!existsSync(file)) return fallback;
  const db = new DatabaseSync(file, { readOnly: true });
  try {
    return read(db);
  } finally {
    db.close();
  }
}

function decodeValue(value: unknown): string | null {
  if (value == null) return null;
  return typeof value === "string" ? value : Buffer.from(value as Uint8Array).toString("utf8");
}

function readItem(db: DatabaseSync, key: string): string | null {
  const row = db.prepare("SELECT value FROM cursorDiskKV WHERE key = ?").get(key) as { value: unknown } | undefined;
  return decodeValue(row?.value);
}

function batchItems(db: DatabaseSync, keys: readonly string[]): Map<string, string> {
  const unique = [...new Set(keys)];
  const out = new Map<string, string>();
  for (let start = 0; start < unique.length; start += SQL_BATCH_SIZE) {
    const chunk = unique.slice(start, start + SQL_BATCH_SIZE);
    const placeholders = chunk.map(() => "?").join(", ");
    const rows = db
      .prepare(`SELECT key, value FROM cursorDiskKV WHERE key IN (${placeholders})`)
      .all(...chunk) as { key: string; value: unknown }[];
    for (const row of rows) {
      const value = decodeValue(row.value);
      if (value !== null) out.set(row.key, value);
    }
  }
  return out;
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

function loadComposer(db: DatabaseSync, sessionId: string): ComposerData | null {
  const raw = readItem(db, `composerData:${sessionId}`);
  if (!raw) return null;
  try {
    return JSON.parse(raw) as ComposerData;
  } catch {
    return null;
  }
}

function trackedFilesOf(composer: ComposerData, root: string, realRoot: string | null): Map<string, TrackedFile> {
  const out = new Map<string, TrackedFile>();
  for (const [uri, state] of Object.entries(composer.originalFileStates ?? {})) {
    const rel = relativeCheckpointPath(uri, root, realRoot);
    if (!rel) continue;
    out.set(rel, {
      isNewlyCreated: state.isNewlyCreated === true,
      inlineContent: state.content,
      contentKey: state.contentKey,
    });
  }
  return out;
}

function recentUserBubbleIds(db: DatabaseSync, sessionId: string, composer: ComposerData): string[] {
  const chunkCount = composer.headerLog?.chunkCount ?? 0;
  if (chunkCount > 0) {
    const collected: string[] = [];
    for (let idx = chunkCount - 1; idx >= 0; idx -= 1) {
      const key = `composerConvHeaders:${sessionId}:${String(idx).padStart(6, "0")}`;
      const raw = readItem(db, key);
      if (!raw) continue;
      let entries: NonNullable<ComposerData["fullConversationHeadersOnly"]>;
      try {
        entries = JSON.parse(raw) as NonNullable<ComposerData["fullConversationHeadersOnly"]>;
      } catch {
        continue;
      }
      if (!Array.isArray(entries)) continue;
      for (let j = entries.length - 1; j >= 0; j -= 1) {
        const entry = entries[j];
        if (entry?.type === 1 && entry.bubbleId && !entry.grouping?.isSimulatedMsg) {
          collected.push(entry.bubbleId);
          if (collected.length >= MAX_BUBBLES_TO_SCAN) break;
        }
      }
      if (collected.length >= MAX_BUBBLES_TO_SCAN) break;
    }
    return collected.reverse();
  }

  const ids = (composer.fullConversationHeadersOnly ?? [])
    .filter((entry) => entry?.type === 1 && entry.bubbleId && !entry.grouping?.isSimulatedMsg)
    .map((entry) => entry.bubbleId!);
  return ids.length > MAX_BUBBLES_TO_SCAN ? ids.slice(-MAX_BUBBLES_TO_SCAN) : ids;
}

function parseCheckpoint(raw: string, root: string, realRoot: string | null): ParsedCheckpoint | null {
  let record: CheckpointRecord;
  try {
    record = JSON.parse(raw) as CheckpointRecord;
  } catch {
    return null;
  }
  const files = new Map<string, CursorDiffHunk[]>();
  for (const ref of record.files ?? []) {
    const candidate = ref.uri?.path ?? ref.uri?.external;
    if (!candidate) continue;
    const rel = relativeCheckpointPath(candidate, root, realRoot);
    if (!rel) continue;
    files.set(rel, ref.originalModelDiffWrtV0 ?? []);
  }
  const nonExistent = new Set<string>();
  for (const ref of record.nonExistentFiles ?? []) {
    const candidate = ref.uri?.path ?? ref.uri?.external;
    if (!candidate) continue;
    const rel = relativeCheckpointPath(candidate, root, realRoot);
    if (rel) nonExistent.add(rel);
  }
  return { files, nonExistent };
}

function hunksEqual(a: readonly CursorDiffHunk[], b: readonly CursorDiffHunk[]): boolean {
  if (a.length !== b.length) return false;
  for (let i = 0; i < a.length; i += 1) {
    const ha = a[i];
    const hb = b[i];
    if (
      ha.original.startLineNumber !== hb.original.startLineNumber ||
      ha.original.endLineNumberExclusive !== hb.original.endLineNumberExclusive ||
      ha.modified.length !== hb.modified.length
    ) {
      return false;
    }
    for (let j = 0; j < ha.modified.length; j += 1) {
      if (ha.modified[j] !== hb.modified[j]) return false;
    }
  }
  return true;
}

function fileDiffersBetweenCheckpoints(
  relPath: string,
  start: ParsedCheckpoint,
  end: ParsedCheckpoint,
  tracked: Map<string, TrackedFile>,
): boolean {
  const startGone = start.nonExistent.has(relPath);
  const endGone = end.nonExistent.has(relPath);
  const info = tracked.get(relPath);
  const isNew = info?.isNewlyCreated === true;
  const startExists = !startGone && (start.files.has(relPath) || (!isNew && info !== undefined));
  const endExists = !endGone && (end.files.has(relPath) || (!isNew && info !== undefined));
  if (startExists !== endExists) return true;
  if (!startExists) return false;
  return !hunksEqual(start.files.get(relPath) ?? [], end.files.get(relPath) ?? []);
}

function loadV0(db: DatabaseSync, info: TrackedFile, ofsCache: Map<string, string> | null): string | null {
  if (info.inlineContent !== undefined) return info.inlineContent;
  if (!info.contentKey) return null;
  if (ofsCache) return ofsCache.get(info.contentKey) ?? null;
  return readItem(db, info.contentKey);
}

function reconstructFile(
  db: DatabaseSync,
  relPath: string,
  checkpoint: ParsedCheckpoint,
  tracked: Map<string, TrackedFile>,
  ofsCache: Map<string, string> | null,
): string | null {
  if (checkpoint.nonExistent.has(relPath)) return null;
  const info = tracked.get(relPath);
  const hunks = checkpoint.files.get(relPath);
  if (hunks !== undefined) {
    const v0 = info && !info.isNewlyCreated ? (loadV0(db, info, ofsCache) ?? "") : "";
    return applyCheckpointDiff(v0, hunks);
  }
  if (!info || info.isNewlyCreated) return null;
  return loadV0(db, info, ofsCache) ?? "";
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

function countChangesBetweenCheckpoints(
  start: ParsedCheckpoint,
  end: ParsedCheckpoint,
  tracked: Map<string, TrackedFile>,
): number {
  const paths = new Set<string>([...start.files.keys(), ...end.files.keys(), ...start.nonExistent, ...end.nonExistent]);
  let count = 0;
  for (const rel of paths) {
    if (fileDiffersBetweenCheckpoints(rel, start, end, tracked)) count += 1;
  }
  return count;
}

function countChangesToWorktree(
  db: DatabaseSync,
  root: string,
  realRoot: string | null,
  start: ParsedCheckpoint,
  tracked: Map<string, TrackedFile>,
): number {
  const paths = new Set<string>([...tracked.keys(), ...start.files.keys(), ...start.nonExistent]);
  const neededKeys: string[] = [];
  for (const rel of paths) {
    const info = tracked.get(rel);
    if (info && !info.isNewlyCreated && info.inlineContent === undefined && info.contentKey) {
      neededKeys.push(info.contentKey);
    }
  }
  const ofsCache = batchItems(db, neededKeys);
  let count = 0;
  for (const rel of paths) {
    const baseText = reconstructFile(db, rel, start, tracked, ofsCache);
    const headText = readWorktreeText(root, realRoot, rel);
    if (baseText !== headText) count += 1;
  }
  return count;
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
export function loadCursorTurns(sessionId: string, root: string, cursorDir?: string): CursorTurn[] {
  if (!sessionId || sessionId.startsWith("bc-")) return [];
  return withGlobalDb(
    [],
    (db) => {
      const composer = loadComposer(db, sessionId);
      if (!composer) return [];
      const realRoot = safeRealpath(root);
      const tracked = trackedFilesOf(composer, root, realRoot);
      if (tracked.size === 0) return [];

      const bubbleIds = recentUserBubbleIds(db, sessionId, composer);
      if (bubbleIds.length === 0) return [];
      const bubbleMap = batchItems(
        db,
        bubbleIds.map((bid) => `bubbleId:${sessionId}:${bid}`),
      );

      const rawTurns: Array<{ id: string; headline: string; at: string; checkpointId: string }> = [];
      for (const bid of bubbleIds) {
        const raw = bubbleMap.get(`bubbleId:${sessionId}:${bid}`);
        if (!raw) continue;
        let bubble: UserBubble;
        try {
          bubble = JSON.parse(raw) as UserBubble;
        } catch {
          continue;
        }
        if (bubble.type !== 1 || !bubble.checkpointId) continue;
        rawTurns.push({
          id: bid,
          headline: cleanTurnHeadline(bubble.text),
          at: bubble.createdAt ?? "",
          checkpointId: bubble.checkpointId,
        });
      }
      if (rawTurns.length === 0) return [];

      const uniqueCpIds = [...new Set(rawTurns.map((t) => t.checkpointId))];
      const cpRawMap = batchItems(
        db,
        uniqueCpIds.map((cpId) => `checkpointId:${sessionId}:${cpId}`),
      );
      const parsedCps = new Map<string, ParsedCheckpoint>();
      for (const cpId of uniqueCpIds) {
        const raw = cpRawMap.get(`checkpointId:${sessionId}:${cpId}`);
        if (!raw) continue;
        const parsed = parseCheckpoint(raw, root, realRoot);
        if (parsed) parsedCps.set(cpId, parsed);
      }

      const turns: CursorTurn[] = [];
      for (let i = 0; i < rawTurns.length; i += 1) {
        const current = rawTurns[i];
        const startCp = parsedCps.get(current.checkpointId);
        if (!startCp) continue;
        const endCpId = i + 1 < rawTurns.length ? rawTurns[i + 1].checkpointId : null;
        let changed = 0;
        if (endCpId) {
          const endCp = parsedCps.get(endCpId);
          if (!endCp) continue;
          changed = countChangesBetweenCheckpoints(startCp, endCp, tracked);
        } else {
          changed = countChangesToWorktree(db, root, realRoot, startCp, tracked);
        }
        if (changed === 0) continue;
        turns.push({
          id: current.id,
          number: 0,
          headline: current.headline,
          at: current.at,
          startCheckpointId: current.checkpointId,
          endCheckpointId: endCpId,
          changedFiles: changed,
        });
      }

      const trimmed = turns.length > MAX_TURNS ? turns.slice(-MAX_TURNS) : turns;
      return trimmed.map((turn, index) => ({ ...turn, number: index + 1 }));
    },
    cursorDir,
  );
}

/** Reconstructs a single file's content at `checkpointId`. */
export function checkpointFileContent(
  sessionId: string,
  checkpointId: string,
  root: string,
  relPath: string,
  cursorDir?: string,
): FileContent {
  if (!isSafePath(relPath)) return { text: null, reason: "missing" };
  return withGlobalDb<FileContent>(
    { text: null, reason: "missing" },
    (db) => {
      const composer = loadComposer(db, sessionId);
      const rawCp = readItem(db, `checkpointId:${sessionId}:${checkpointId}`);
      if (!composer || !rawCp) return { text: null, reason: "missing" };
      const realRoot = safeRealpath(root);
      const tracked = trackedFilesOf(composer, root, realRoot);
      const cp = parseCheckpoint(rawCp, root, realRoot);
      if (!cp) return { text: null, reason: "missing" };
      const text = reconstructFile(db, relPath, cp, tracked, null);
      if (text === null) return { text: null, reason: "missing" };
      const bytes = Buffer.from(text, "utf8");
      if (bytes.byteLength > MAX_TEXT_BYTES) return { text: null, reason: "too-large" };
      if (isBinary(bytes)) return { text: null, reason: "binary" };
      return { text, reason: null };
    },
    cursorDir,
  );
}

/** Computes changed files between `startCheckpointId` and either `endCheckpointId` or the live working tree. */
export function diffCheckpointFiles(
  sessionId: string,
  root: string,
  startCheckpointId: string,
  endCheckpointId: string | null,
  statusByPath: ReadonlyMap<string, StatusEntry>,
  cursorDir?: string,
): { files: SessionFile[]; truncated: boolean } {
  return withGlobalDb(
    { files: [], truncated: false },
    (db) => {
      const composer = loadComposer(db, sessionId);
      const rawStart = readItem(db, `checkpointId:${sessionId}:${startCheckpointId}`);
      if (!composer || !rawStart) return { files: [], truncated: false };
      const realRoot = safeRealpath(root);
      const tracked = trackedFilesOf(composer, root, realRoot);
      const startCp = parseCheckpoint(rawStart, root, realRoot);
      if (!startCp) return { files: [], truncated: false };

      let endCp: ParsedCheckpoint | null = null;
      if (endCheckpointId) {
        const rawEnd = readItem(db, `checkpointId:${sessionId}:${endCheckpointId}`);
        if (!rawEnd) return { files: [], truncated: false };
        endCp = parseCheckpoint(rawEnd, root, realRoot);
        if (!endCp) return { files: [], truncated: false };
      }

      let candidates: string[];
      if (endCp) {
        const all = new Set<string>([
          ...startCp.files.keys(),
          ...endCp.files.keys(),
          ...startCp.nonExistent,
          ...endCp.nonExistent,
        ]);
        candidates = [...all].filter((rel) => fileDiffersBetweenCheckpoints(rel, startCp, endCp, tracked)).sort();
      } else {
        candidates = [...new Set<string>([...tracked.keys(), ...startCp.files.keys(), ...startCp.nonExistent])].sort();
      }

      const neededKeys: string[] = [];
      for (const rel of candidates) {
        const info = tracked.get(rel);
        if (info && !info.isNewlyCreated && info.inlineContent === undefined && info.contentKey) {
          neededKeys.push(info.contentKey);
        }
      }
      const ofsCache = batchItems(db, neededKeys);

      const files: SessionFile[] = [];
      let totalChanged = 0;
      const isLive = endCp === null;

      for (const rel of candidates) {
        const baseText = reconstructFile(db, rel, startCp, tracked, ofsCache);
        const headText = endCp ? reconstructFile(db, rel, endCp, tracked, ofsCache) : readWorktreeText(root, realRoot, rel);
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
    cursorDir,
  );
}
