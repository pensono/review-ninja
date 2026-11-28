import fs from "node:fs";
import http from "node:http";
import path from "node:path";

import { describe, expect, it, vi } from "vitest";

import { formatCursorMessage } from "./cursor-chat";
import {
  CursorBridgeError,
  discoverDesktopBridges,
  sendViaDesktopBridge,
} from "./server/cursor-bridge";
import { CursorApiError, sendToCloudAgent } from "./server/cursor-cloud";

describe("cursor-chat formatting", () => {
  it("formats line ranges, removed lines, whole files, and pull request context", () => {
    const ranged = formatCursorMessage({
      path: "src/foo.ts",
      target: { type: "lines", start: 10, end: 12, side: "RIGHT", lines: ["const a = 1;", "const b = 2;"] },
      reply: "  Rename these variables.  ",
      pull: { owner: "acme", repo: "app", number: 42 },
    });
    expect(ranged).toBe(
      "In `src/foo.ts:10-12` on acme/app#42:\n```\nconst a = 1;\nconst b = 2;\n```\n\nRename these variables.",
    );

    const removed = formatCursorMessage({
      path: "src/foo.ts",
      target: { type: "lines", start: 5, end: 5, side: "LEFT", lines: ["oldCall()"] },
      reply: "Why was this removed?",
    });
    expect(removed).toBe("In `src/foo.ts:5` (removed):\n```\noldCall()\n```\n\nWhy was this removed?");

    const fileOnly = formatCursorMessage({
      path: "README.md",
      target: { type: "file" },
      reply: "Tighten the intro.",
    });
    expect(fileOnly).toBe("In `README.md`:\n\nTighten the intro.");
  });

  it("uses a longer backtick fence when the code snippet contains triple backticks", () => {
    const message = formatCursorMessage({
      path: "docs.md",
      target: { type: "lines", start: 1, end: 3, side: "RIGHT", lines: ["```ts", "x()", "```"] },
      reply: "Fix the example.",
    });
    expect(message).toContain("````\n```ts\nx()\n```\n````");
  });
});

describe("sendToCloudAgent", () => {
  it("starts a run on 201 and automatically steers on 409 agent_busy", async () => {
    const fetchOk = vi.fn<typeof fetch>().mockResolvedValueOnce(
      new Response(JSON.stringify({ run: { id: "run-1", status: "CREATING" } }), { status: 201 }),
    );
    const started = await sendToCloudAgent({
      id: "bc-00000000-0000-0000-0000-000000000001",
      text: "Add a unit test",
      apiKey: "secret-key",
      baseUrl: "https://api.example.test",
      fetchImpl: fetchOk,
    });
    expect(started).toBe("started");
    expect(fetchOk).toHaveBeenCalledTimes(1);
    expect(fetchOk.mock.calls[0][0]).toBe(
      "https://api.example.test/v1/agents/bc-00000000-0000-0000-0000-000000000001/runs",
    );

    const fetchBusy = vi
      .fn<typeof fetch>()
      .mockResolvedValueOnce(
        new Response(JSON.stringify({ error: { code: "agent_busy", message: "Busy" } }), { status: 409 }),
      )
      .mockResolvedValueOnce(
        new Response(JSON.stringify({ delivery: "steered", runId: "run-2" }), { status: 202 }),
      );
    const steered = await sendToCloudAgent({
      id: "bc-00000000-0000-0000-0000-000000000002",
      text: "Also handle nil",
      apiKey: "secret-key",
      baseUrl: "https://api.example.test",
      fetchImpl: fetchBusy,
    });
    expect(steered).toBe("steered");
    expect(fetchBusy).toHaveBeenCalledTimes(2);
    expect(JSON.parse(String(fetchBusy.mock.calls[1][1]?.body))).toEqual({
      prompt: { text: "Also handle nil" },
      delivery: "steer",
    });
  });

  it("rejects non-cloud IDs and surfaces flat 401 authentication errors", async () => {
    await expect(
      sendToCloudAgent({ id: "local-uuid", text: "hi", apiKey: "k", fetchImpl: vi.fn() }),
    ).rejects.toBeInstanceOf(CursorApiError);

    const fetch401 = vi.fn<typeof fetch>().mockResolvedValueOnce(
      new Response(JSON.stringify({ code: "error", message: "Invalid User API Key" }), { status: 401 }),
    );
    await expect(
      sendToCloudAgent({
        id: "bc-00000000-0000-0000-0000-000000000003",
        text: "hi",
        apiKey: "bad",
        fetchImpl: fetch401,
      }),
    ).rejects.toMatchObject({ status: 401, code: "error", message: "Invalid User API Key" });
  });
});

async function listenUnix(
  socketPath: string,
  handler: (req: http.IncomingMessage, body: Record<string, unknown>, res: http.ServerResponse) => void,
): Promise<http.Server> {
  const server = http.createServer((req, res) => {
    const chunks: Buffer[] = [];
    req.on("data", (chunk: Buffer) => chunks.push(chunk));
    req.on("end", () => {
      const parsed = JSON.parse(Buffer.concat(chunks).toString("utf8") || "{}") as Record<string, unknown>;
      handler(req, parsed, res);
    });
  });
  await new Promise<void>((resolve, reject) => {
    server.once("error", reject);
    server.listen(socketPath, () => resolve());
  });
  return server;
}

describe("Cursor Desktop Bridge", () => {
  it("discovers live endpoints newest-first, skips stale PIDs, falls back on unknown-thread, and surfaces errors", async () => {
    // Keep path short so Unix sun_path stays well under macOS's 104-byte limit.
    const dir = fs.mkdtempSync("/tmp/rn-bridge-");
    const sock1 = path.join(dir, "newer.sock");
    const sock2 = path.join(dir, "older.sock");
    const received: Array<{ auth?: string; body: Record<string, unknown>; server: string }> = [];

    const server1 = await listenUnix(sock1, (req, body, res) => {
      received.push({ auth: req.headers.authorization, body, server: "newer" });
      res.writeHead(200, { "content-type": "application/json" });
      res.end(JSON.stringify({ status: "unknown-thread" }));
    });
    const server2 = await listenUnix(sock2, (req, body, res) => {
      received.push({ auth: req.headers.authorization, body, server: "older" });
      res.writeHead(200, { "content-type": "application/json" });
      if (body.threadId === "chat-locked") {
        res.end(JSON.stringify({ status: "not-sendable", reason: "Thread is archived" }));
      } else {
        res.end(JSON.stringify({ status: "submitted", threadId: body.threadId }));
      }
    });

    try {
      fs.writeFileSync(
        path.join(dir, "a-older.json"),
        JSON.stringify({ protocolVersion: 1, pid: process.pid, socketPath: sock2, token: "tok-older", createdAt: 1000 }),
      );
      fs.writeFileSync(
        path.join(dir, "b-newer.json"),
        JSON.stringify({ protocolVersion: 1, pid: process.pid, socketPath: sock1, token: "tok-newer", createdAt: 2000 }),
      );
      fs.writeFileSync(
        path.join(dir, "c-stale.json"),
        JSON.stringify({ protocolVersion: 1, pid: 999_999, socketPath: sock1, token: "tok-stale", createdAt: 3000 }),
      );

      const isAlive = (pid: number) => pid === process.pid;
      const found = discoverDesktopBridges(dir, isAlive);
      expect(found.map((e) => e.token)).toEqual(["tok-newer", "tok-older"]);

      const delivery = await sendViaDesktopBridge({
        threadId: "chat-1",
        text: "  Please fix this  ",
        dir,
        isProcessAlive: isAlive,
      });
      expect(delivery).toBe("started");
      expect(received).toEqual([
        { auth: "Bearer tok-newer", body: { type: "sendMessage", threadId: "chat-1", text: "Please fix this" }, server: "newer" },
        { auth: "Bearer tok-older", body: { type: "sendMessage", threadId: "chat-1", text: "Please fix this" }, server: "older" },
      ]);

      await expect(
        sendViaDesktopBridge({
          threadId: "chat-locked",
          text: "Hello",
          dir,
          isProcessAlive: isAlive,
        }),
      ).rejects.toMatchObject({ status: 409, code: "not_sendable", message: "Thread is archived" });

      await expect(
        sendViaDesktopBridge({
          threadId: "chat-1",
          text: "Hello",
          dir: path.join(dir, "missing"),
        }),
      ).rejects.toBeInstanceOf(CursorBridgeError);
    } finally {
      await Promise.all([
        new Promise<void>((resolve) => server1.close(() => resolve())),
        new Promise<void>((resolve) => server2.close(() => resolve())),
      ]);
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });
});
