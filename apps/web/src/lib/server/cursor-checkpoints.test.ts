import { mkdirSync, mkdtempSync, rmSync, unlinkSync, writeFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import { DatabaseSync } from "node:sqlite";
import { pathToFileURL } from "node:url";

import { afterEach, describe, expect, it } from "vitest";

import { turnRangeLabel, type CursorTurn } from "@/lib/sessions";

import {
  applyCheckpointDiff,
  checkpointFileContent,
  cleanTurnHeadline,
  diffCheckpointFiles,
  loadCursorTurns,
} from "./cursor-checkpoints";

const tempDirs: string[] = [];

afterEach(() => {
  for (const dir of tempDirs.splice(0)) {
    rmSync(dir, { recursive: true, force: true });
  }
});

describe("applyCheckpointDiff", () => {
  it("applies multiple hunks even when provided out of order", () => {
    const v0 = "line 1\nline 2\nline 3\nline 4\n";
    const result = applyCheckpointDiff(v0, [
      { original: { startLineNumber: 4, endLineNumberExclusive: 4 }, modified: ["inserted"] },
      { original: { startLineNumber: 2, endLineNumberExclusive: 3 }, modified: ["LINE TWO", "EXTRA"] },
    ]);
    expect(result).toBe("line 1\nLINE TWO\nEXTRA\nline 3\ninserted\nline 4\n");
  });

  it("applies hunks onto a newly created empty baseline", () => {
    const result = applyCheckpointDiff("", [
      { original: { startLineNumber: 1, endLineNumberExclusive: 2 }, modified: ["hello", "world"] },
    ]);
    expect(result).toBe("hello\nworld");
  });

  it("deletes lines when modified is empty", () => {
    const result = applyCheckpointDiff("a\nb\nc\nd", [
      { original: { startLineNumber: 2, endLineNumberExclusive: 4 }, modified: [] },
    ]);
    expect(result).toBe("a\nd");
  });
});

describe("cleanTurnHeadline & turnRangeLabel", () => {
  it("strips Cursor XML wrappers, trims, and truncates long prompts", () => {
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

  it("formats single turns and multi-turn ranges", () => {
    const turns: CursorTurn[] = [
      {
        id: "t1",
        number: 1,
        headline: "Add parser",
        at: "2026-12-03T10:00:00.000Z",
        startCheckpointId: "cp1",
        endCheckpointId: "cp2",
        changedFiles: 2,
      },
      {
        id: "t2",
        number: 2,
        headline: "Refine parser",
        at: "2026-12-03T10:03:00.000Z",
        startCheckpointId: "cp2",
        endCheckpointId: "cp3",
        changedFiles: 1,
      },
      {
        id: "t3",
        number: 3,
        headline: "Add tests",
        at: "2026-12-03T10:05:00.000Z",
        startCheckpointId: "cp3",
        endCheckpointId: null,
        changedFiles: 1,
      },
    ];
    expect(turnRangeLabel(turns, { from: 0, to: 0 })).toBe("Add parser");
    expect(turnRangeLabel(turns, { from: 0, to: 1 })).toBe("2 turns");
    expect(turnRangeLabel(turns, { from: 1, to: 2 })).toBe("Last 2 turns");
  });
});

describe("loadCursorTurns, checkpointFileContent, diffCheckpointFiles", () => {
  it("reconstructs files across turns, skips empty/simulated turns, and diffs ranges", () => {
    const tmp = mkdtempSync(path.join(os.tmpdir(), "cursor-cp-test-"));
    tempDirs.push(tmp);

    const repoDir = path.join(tmp, "repo");
    const cursorDir = path.join(tmp, "cursor-user");
    const globalStorage = path.join(cursorDir, "globalStorage");
    mkdirSync(repoDir, { recursive: true });
    mkdirSync(globalStorage, { recursive: true });

    const aPath = path.join(repoDir, "a.txt");
    const bPath = path.join(repoDir, "b.txt");
    const newPath = path.join(repoDir, "new.txt");

    // Live worktree state after Turn 3:
    // - a.txt modified ("beta" -> "BETA") in Turn 1
    // - new.txt created in Turn 1, modified in Turn 3
    // - b.txt deleted in Turn 3
    writeFileSync(aPath, "alpha\nBETA\ngamma\n");
    writeFileSync(newPath, "created in turn 1\nupdated in turn 3\n");
    writeFileSync(bPath, "keep me\n");
    unlinkSync(bPath);

    const uriA = pathToFileURL(aPath).href;
    const uriB = pathToFileURL(bPath).href;
    const uriNew = pathToFileURL(newPath).href;

    const sessionId = "sess-1";
    const db = new DatabaseSync(path.join(globalStorage, "state.vscdb"));
    db.exec("CREATE TABLE cursorDiskKV (key TEXT PRIMARY KEY, value TEXT);");
    const put = db.prepare("INSERT INTO cursorDiskKV (key, value) VALUES (?, ?);");
    const putJson = (key: string, value: unknown) => put.run(key, JSON.stringify(value));

    putJson(`composerData:${sessionId}`, {
      headerLog: { chunkCount: 1 },
      originalFileStates: {
        [uriA]: { contentKey: "ofsContent:a", isNewlyCreated: false },
        [uriB]: { content: "keep me\n", isNewlyCreated: false },
        [uriNew]: { isNewlyCreated: true },
      },
    });
    putJson(`composerConvHeaders:${sessionId}:000000`, [
      { bubbleId: "b1", type: 1 },
      { bubbleId: "a1", type: 2 },
      { bubbleId: "b-sim", type: 1, grouping: { isSimulatedMsg: true } },
      { bubbleId: "b2", type: 1 },
      { bubbleId: "b3", type: 1 },
    ]);
    put.run("ofsContent:a", "alpha\nbeta\ngamma\n");
    putJson(`bubbleId:${sessionId}:b1`, {
      type: 1,
      text: "Update beta and add new.txt",
      createdAt: "2026-12-03T10:00:00.000Z",
      checkpointId: "cp1",
    });
    putJson(`bubbleId:${sessionId}:b2`, {
      type: 1,
      text: "Explain what you did",
      createdAt: "2026-12-03T10:05:00.000Z",
      checkpointId: "cp2",
    });
    putJson(`bubbleId:${sessionId}:b3`, {
      type: 1,
      text: "Extend new.txt and delete b.txt",
      createdAt: "2026-12-03T10:10:00.000Z",
      checkpointId: "cp3",
    });

    const cp1 = {
      files: [],
      nonExistentFiles: [{ uri: { path: newPath, external: uriNew } }],
    };
    const cp2 = {
      files: [
        {
          uri: { path: aPath, external: uriA },
          originalModelDiffWrtV0: [
            { original: { startLineNumber: 2, endLineNumberExclusive: 3 }, modified: ["BETA"] },
          ],
        },
        {
          uri: { path: newPath, external: uriNew },
          originalModelDiffWrtV0: [
            { original: { startLineNumber: 1, endLineNumberExclusive: 2 }, modified: ["created in turn 1", ""] },
          ],
        },
      ],
      nonExistentFiles: [],
    };
    putJson(`checkpointId:${sessionId}:cp1`, cp1);
    putJson(`checkpointId:${sessionId}:cp2`, cp2);
    putJson(`checkpointId:${sessionId}:cp3`, cp2);
    db.close();

    // 1. Turns list skips simulated messages and 0-change turns
    const turns = loadCursorTurns(sessionId, repoDir, cursorDir);
    expect(turns).toHaveLength(2);
    expect(turns[0]).toMatchObject({
      id: "b1",
      number: 1,
      headline: "Update beta and add new.txt",
      startCheckpointId: "cp1",
      endCheckpointId: "cp2",
      changedFiles: 2,
    });
    expect(turns[1]).toMatchObject({
      id: "b3",
      number: 2,
      headline: "Extend new.txt and delete b.txt",
      startCheckpointId: "cp3",
      endCheckpointId: null,
      changedFiles: 2,
    });

    // 2. Single historical turn (cp1 -> cp2)
    const turn1 = diffCheckpointFiles(sessionId, repoDir, "cp1", "cp2", new Map(), cursorDir);
    expect(turn1.files.map((f) => [f.path, f.status])).toEqual([
      ["a.txt", "modified"],
      ["new.txt", "added"],
    ]);

    expect(checkpointFileContent(sessionId, "cp1", repoDir, "a.txt", cursorDir).text).toBe("alpha\nbeta\ngamma\n");
    expect(checkpointFileContent(sessionId, "cp2", repoDir, "a.txt", cursorDir).text).toBe("alpha\nBETA\ngamma\n");
    expect(checkpointFileContent(sessionId, "cp1", repoDir, "new.txt", cursorDir).text).toBeNull();
    expect(checkpointFileContent(sessionId, "cp2", repoDir, "new.txt", cursorDir).text).toBe("created in turn 1\n");

    // 3. Latest turn (cp3 -> live worktree)
    const turn2 = diffCheckpointFiles(sessionId, repoDir, "cp3", null, new Map(), cursorDir);
    expect(turn2.files.map((f) => [f.path, f.status])).toEqual([
      ["b.txt", "removed"],
      ["new.txt", "modified"],
    ]);

    // 4. Multi-turn range (cp1 -> live worktree)
    const range = diffCheckpointFiles(sessionId, repoDir, "cp1", null, new Map(), cursorDir);
    expect(range.files.map((f) => [f.path, f.status])).toEqual([
      ["a.txt", "modified"],
      ["b.txt", "removed"],
      ["new.txt", "added"],
    ]);
  });
});
