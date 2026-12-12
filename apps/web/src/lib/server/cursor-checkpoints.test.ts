import { execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import { mkdirSync, mkdtempSync, realpathSync, rmSync, unlinkSync, writeFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import { DatabaseSync } from "node:sqlite";

import { afterEach, describe, expect, it, vi } from "vitest";

import { selectedTurnRange, sessionShownFromParams, shownParams, turnRangeLabel, type CursorTurn } from "@/lib/sessions";

import {
  checkpointFileContent,
  cleanTurnHeadline,
  diffCheckpointFiles,
  loadCursorTurns,
  parseCheckpointTurnIndex,
} from "./cursor-checkpoints";
import { sessionChanges } from "./git";

vi.mock("server-only", () => ({}));

const tempDirs: string[] = [];

afterEach(() => {
  for (const dir of tempDirs.splice(0)) {
    rmSync(dir, { recursive: true, force: true });
  }
});

function encodeVarint(value: number): Buffer {
  let v = Math.floor(value);
  const bytes: number[] = [];
  for (;;) {
    let byte = v % 128;
    v = Math.floor(v / 128);
    if (v > 0) byte |= 0x80;
    bytes.push(byte);
    if (v === 0) break;
  }
  return Buffer.from(bytes);
}

function protoBytes(field: number, data: Buffer): Buffer {
  return Buffer.concat([encodeVarint((field << 3) | 2), encodeVarint(data.length), data]);
}

function protoVarint(field: number, value: number): Buffer {
  return Buffer.concat([encodeVarint((field << 3) | 0), encodeVarint(value)]);
}

function storeBlob(db: DatabaseSync, data: Buffer): { id: Buffer; hex: string } {
  const id = createHash("sha256").update(data).digest();
  const hex = id.toString("hex");
  db.prepare("INSERT INTO cursorDiskKV (key, value) VALUES (?, ?);").run(`agentKv:blob:${hex}`, data);
  return { id, hex };
}

function encodeTurn(
  db: DatabaseSync,
  options: { messageId: string; text: string; startedAtMs: number; spillTextToBlob?: boolean },
): { id: Buffer; hex: string } {
  const parts: Buffer[] = [];
  if (options.spillTextToBlob) {
    const textBlob = storeBlob(db, Buffer.from(options.text, "utf8"));
    parts.push(protoBytes(18, textBlob.id));
  } else {
    parts.push(protoBytes(1, Buffer.from(options.text, "utf8")));
  }
  parts.push(protoBytes(2, Buffer.from(options.messageId, "utf8")));
  parts.push(protoVarint(25, options.startedAtMs));
  const userBlob = storeBlob(db, Buffer.concat(parts));
  const agentTurn = protoBytes(1, userBlob.id);
  const turnStructure = protoBytes(1, agentTurn);
  return storeBlob(db, turnStructure);
}

function insertCheckpoint(db: DatabaseSync, turn: number, filePath: string, before?: string): void {
  const hash = createHash("sha256").update(filePath).digest("hex");
  const key = `agentHost:checkpoints:${String(turn).padStart(12, "0")}:${hash}`;
  const value = before === undefined ? { v: 1, path: filePath, origin: "daemon" } : { v: 1, path: filePath, before, origin: "daemon" };
  db.prepare("INSERT INTO ItemTable (key, value) VALUES (?, ?);").run(key, JSON.stringify(value));
}

describe("parseCheckpointTurnIndex", () => {
  it("parses valid 12-digit turn indices and rejects malformed keys", () => {
    expect(parseCheckpointTurnIndex("agentHost:checkpoints:000000000022:abcdef")).toBe(22);
    expect(parseCheckpointTurnIndex("agentHost:checkpoints:000000000000:0123")).toBe(0);
    expect(parseCheckpointTurnIndex("agentHost:checkpoints:bad:0123")).toBeNull();
    expect(parseCheckpointTurnIndex("agentHost:other:000000000001:0123")).toBeNull();
  });
});

describe("cleanTurnHeadline & turnRangeLabel", () => {
  it("strips XML wrappers, trims, and truncates long prompts", () => {
    expect(cleanTurnHeadline("  \n  Fix the bug \nsecond line")).toBe("Fix the bug");
    expect(
      cleanTurnHeadline(
        "<timestamp>now</timestamp><system_reminder>ignore</system_reminder><user_query>\nReal prompt\n</user_query>",
      ),
    ).toBe("Real prompt");
    expect(cleanTurnHeadline("")).toBe("Turn");
    expect(cleanTurnHeadline("   \n\t ")).toBe("Turn");
    const cleaned = cleanTurnHeadline("a".repeat(100));
    expect(cleaned).toHaveLength(80);
    expect(cleaned.endsWith("…")).toBe(true);
  });

  it("resolves and labels fixed ranges and the latest agent turn", () => {
    const turns: CursorTurn[] = [
      {
        id: "t1",
        number: 1,
        headline: "Add parser",
        at: "2026-12-03T10:00:00.000Z",
        startCheckpointId: "0",
        endCheckpointId: "1",
        changedFiles: 2,
      },
      {
        id: "t2",
        number: 2,
        headline: "Refine parser",
        at: "2026-12-03T10:03:00.000Z",
        startCheckpointId: "1",
        endCheckpointId: "2",
        changedFiles: 1,
      },
      {
        id: "t3",
        number: 3,
        headline: "Add tests",
        at: "2026-12-03T10:05:00.000Z",
        startCheckpointId: "2",
        endCheckpointId: null,
        changedFiles: 1,
      },
    ];
    expect(turnRangeLabel(turns, { from: 0, to: 0 })).toBe("Add parser");
    expect(turnRangeLabel(turns, { from: 0, to: 1 })).toBe("2 turns");
    expect(turnRangeLabel(turns, { from: 1, to: 2 })).toBe("Last 2 turns");

    const latest = sessionShownFromParams(new URLSearchParams(shownParams({ preset: "last-agent-turn" })));
    expect(selectedTurnRange(latest, [])).toBeNull();
    expect(selectedTurnRange(latest, turns.slice(0, 2))).toEqual({ from: 1, to: 1 });
    expect(selectedTurnRange(latest, turns)).toEqual({ from: 2, to: 2 });
    expect(selectedTurnRange({ turnFrom: "t2", turnTo: "t2" }, turns)).toEqual({ from: 1, to: 1 });
  });
});

describe("loadCursorTurns, checkpointFileContent, diffCheckpointFiles", () => {
  it("reconstructs files across Grok Build turns, skips no-op turns, and diffs ranges", async () => {
    const tmp = realpathSync(mkdtempSync(path.join(os.tmpdir(), "grok-cp-test-")));
    tempDirs.push(tmp);

    const repoDir = path.join(tmp, "repo");
    const grokDir = path.join(tmp, "grok-build");
    const sessionId = "sess-1";
    const sessionDir = path.join(grokDir, "sessions", sessionId);
    mkdirSync(repoDir, { recursive: true });
    execFileSync("git", ["init", "--quiet", "--initial-branch=main"], { cwd: repoDir });
    mkdirSync(sessionDir, { recursive: true });

    const aPath = path.join(repoDir, "a.txt");
    const bPath = path.join(repoDir, "b.txt");
    const newPath = path.join(repoDir, "new.txt");

    // Live worktree state after Turn 2:
    // - Turn 0: edits a.txt ("beta" -> "BETA") and creates new.txt ("created in turn 0\n")
    // - Turn 1: no-op checkpoint on a.txt (same content as live worktree)
    // - Turn 2 (lastTurn): edits new.txt and deletes b.txt
    writeFileSync(aPath, "alpha\nBETA\ngamma\n");
    writeFileSync(newPath, "created in turn 0\nupdated in turn 2\n");
    writeFileSync(bPath, "keep me\n");
    unlinkSync(bPath);

    // Without checkpoints, the preset must not show unrelated worktree changes.
    const empty = await sessionChanges(repoDir, { preset: "last-agent-turn" }, null, sessionId, grokDir);
    expect(empty.files).toEqual([]);

    const db = new DatabaseSync(path.join(sessionDir, "session.sqlite"));
    db.exec(`
      CREATE TABLE ItemTable (key TEXT UNIQUE ON CONFLICT REPLACE, value BLOB);
      CREATE TABLE cursorDiskKV (key TEXT UNIQUE ON CONFLICT REPLACE, value BLOB);
    `);

    const turn0 = encodeTurn(db, {
      messageId: "m0",
      text: "Update beta and add new.txt",
      startedAtMs: Date.UTC(2026, 11, 3, 10, 0, 0),
    });
    const turn1 = encodeTurn(db, {
      messageId: "m1",
      text: "No-op turn",
      startedAtMs: Date.UTC(2026, 11, 3, 10, 5, 0),
    });
    const turn2 = encodeTurn(db, {
      messageId: "m2",
      text: "Extend new.txt and delete b.txt",
      startedAtMs: Date.UTC(2026, 11, 3, 10, 10, 0),
      spillTextToBlob: true,
    });

    db.prepare("INSERT INTO cursorDiskKV (key, value) VALUES (?, ?);").run("agentHost:turns:000000000000", turn0.id);
    db.prepare("INSERT INTO cursorDiskKV (key, value) VALUES (?, ?);").run("agentHost:turns:000000000001", turn1.id);

    const headerBuf = Buffer.from(JSON.stringify({ version: 1, turns: [0, 2], lastTurn: turn2.hex }), "utf8");
    const lenBuf = Buffer.alloc(4);
    lenBuf.writeUInt32LE(headerBuf.length, 0);
    const rootBlob = storeBlob(db, Buffer.concat([lenBuf, headerBuf]));
    db.prepare("INSERT INTO ItemTable (key, value) VALUES (?, ?);").run(
      "agentHost:sessionManifest",
      JSON.stringify({ manifestVersion: 2, sessionId, latestRootBlobIdHex: rootBlob.hex }),
    );

    insertCheckpoint(db, 0, aPath, "alpha\nbeta\ngamma\n");
    insertCheckpoint(db, 0, newPath, undefined);
    insertCheckpoint(db, 1, aPath, "alpha\nBETA\ngamma\n");
    insertCheckpoint(db, 2, newPath, "created in turn 0\n");
    insertCheckpoint(db, 2, bPath, "keep me\n");
    db.close();

    // 1. Turns list skips 0-change turns and decodes both inline text and spilled text_blob_id
    const turns = loadCursorTurns(sessionId, repoDir, grokDir);
    expect(turns).toHaveLength(2);
    expect(turns[0]).toMatchObject({
      id: "m0",
      number: 1,
      headline: "Update beta and add new.txt",
      at: "2026-12-03T10:00:00.000Z",
      startCheckpointId: "0",
      endCheckpointId: "1",
      changedFiles: 2,
    });
    expect(turns[1]).toMatchObject({
      id: "m2",
      number: 2,
      headline: "Extend new.txt and delete b.txt",
      at: "2026-12-03T10:10:00.000Z",
      startCheckpointId: "2",
      endCheckpointId: null,
      changedFiles: 2,
    });

    // 2. Single historical turn (0 -> 1)
    const turn0Diff = diffCheckpointFiles(sessionId, repoDir, "0", "1", new Map(), grokDir);
    expect(turn0Diff.files.map((f) => [f.path, f.status])).toEqual([
      ["a.txt", "modified"],
      ["new.txt", "added"],
    ]);

    expect(checkpointFileContent(sessionId, "0", repoDir, "a.txt", grokDir).text).toBe("alpha\nbeta\ngamma\n");
    expect(checkpointFileContent(sessionId, "1", repoDir, "a.txt", grokDir).text).toBe("alpha\nBETA\ngamma\n");
    expect(checkpointFileContent(sessionId, "0", repoDir, "new.txt", grokDir).text).toBeNull();
    expect(checkpointFileContent(sessionId, "1", repoDir, "new.txt", grokDir).text).toBe("created in turn 0\n");

    // 3. Latest turn (2 -> live worktree)
    const turn2Diff = diffCheckpointFiles(sessionId, repoDir, "2", null, new Map(), grokDir);
    expect(turn2Diff.files.map((f) => [f.path, f.status])).toEqual([
      ["b.txt", "removed"],
      ["new.txt", "modified"],
    ]);
    const latest = await sessionChanges(repoDir, { preset: "last-agent-turn" }, null, sessionId, grokDir);
    expect(latest.base).toEqual({ checkpoint: "2" });
    expect(latest.head).toBe("worktree");
    expect(latest.files.map((file) => file.path)).toEqual(["b.txt", "new.txt"]);

    // 4. Multi-turn range (0 -> live worktree)
    const rangeDiff = diffCheckpointFiles(sessionId, repoDir, "0", null, new Map(), grokDir);
    expect(rangeDiff.files.map((f) => [f.path, f.status])).toEqual([
      ["a.txt", "modified"],
      ["b.txt", "removed"],
      ["new.txt", "added"],
    ]);
  });
});
