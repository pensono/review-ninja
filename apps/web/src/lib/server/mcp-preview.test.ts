import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { createServer } from "node:http";
import { tmpdir } from "node:os";
import path from "node:path";

import { afterEach, describe, expect, it, vi } from "vitest";

vi.mock("server-only", () => ({}));

import { isValidEffort, isValidModelId, mcpTabTitle, normalizeMcpAddress, parseMcpUrl, previewServers, toMcpUrl } from "../mcp-preview";
import { parseAnswer, parseInspection, parseModelCatalog, parseServers, previewMcp, transportOrigin } from "./mcp-preview";

const profile = { name: "sample", source: "profile", status: "not_started", transport: "http" };
const project = { name: "checkout", source: "project", status: "waiting_for_approval", transport: "stdio" };

describe("MCP preview", () => {
  afterEach(() => vi.unstubAllEnvs());

  it("ranks explicit MCP links and Portless routes, stripping page state and ignoring unrelated URLs", async () => {
    const pages = [
      "https://app.vercel.app/", "https://app.vercel.app/v1/mcp?secret=abc#s", "https://docs.vercel.app/foo",
      "https://x.mcp.localhost/", "https://x.mcp.localhost/docs", "https://preview.vercel.app.example.com/",
      "http://127.0.0.1:9999/", "https://user@foo.vercel.app/", "http://example.vercel.app",
    ].map((url) => ({ label: "app", url }));
    expect(previewServers([...pages, { label: "building", url: "https://build.vercel.app", deploymentReady: false }])
      .map((server) => server.name)).toEqual([
      "https://app.vercel.app/v1/mcp", "https://x.mcp.localhost/", "https://docs.vercel.app/",
    ]);
    await expect(transportOrigin(new URL("https://app.vercel.app/admin"))).rejects.toThrow("Invalid");
    await expect(transportOrigin(new URL("http://127.0.0.1:1234/mcp"))).rejects.toThrow("Invalid");
  });

  it.runIf(process.env.TEST_FX === "1")("discovers /api/mcp behind a Portless alias with real fx", async () => {
    const root = mkdtempSync(path.join(tmpdir(), "fx-http-"));
    const server = createServer(async (req, res) => {
      if (req.url === "/mcp") return res.writeHead(401).end();
      if (req.url !== "/api/mcp" || req.method !== "POST") return res.writeHead(404).end();
      let body = "";
      for await (const chunk of req) body += chunk;
      const { id, method, params } = JSON.parse(body);
      if (id === undefined) return res.writeHead(202).end();
      const result = method === "initialize"
        ? { protocolVersion: params.protocolVersion, capabilities: { tools: {} }, serverInfo: { name: "fixture", version: "1" } }
        : { tools: [{ name: "echo", description: "Echo text", inputSchema: { type: "object" } }] };
      res.writeHead(200, { "content-type": "application/json" }).end(JSON.stringify({ jsonrpc: "2.0", id, result }));
    });
    try {
      await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
      const address = server.address();
      if (!address || typeof address === "string") throw new Error("No fixture port");
      vi.stubEnv("PORTLESS_STATE_DIR", root);
      const route = { hostname: "branch.app.localhost", port: address.port, pid: process.pid };
      writeFileSync(path.join(root, "routes.json"), JSON.stringify([route]));
      const signal = new AbortController().signal;
      const inspection = await previewMcp(null, { action: "inspect", server: "http://branch.app.localhost/" }, signal);
      expect(inspection).toMatchObject({ endpoint: "http://branch.app.localhost/api/mcp", tools: [{ name: "echo" }] });
      await expect(transportOrigin(new URL("http://removed.localhost/"))).rejects.toThrow("no longer running");
    } finally {
      server.close();
      rmSync(root, { recursive: true, force: true });
    }
  }, 12000);

  it.runIf(process.env.TEST_FX === "1")("preserves a 401 challenge, autodetects OAuth, and connects with Bearer or custom header", async () => {
    const root = mkdtempSync(path.join(tmpdir(), "fx-auth-"));
    const server = createServer(async (req, res) => {
      const addr = server.address();
      const base = addr && typeof addr !== "string" ? `http://127.0.0.1:${addr.port}` : "";
      if (req.url === "/.well-known/oauth-authorization-server") {
        res.writeHead(200, { "content-type": "application/json" }).end(
          JSON.stringify({
            issuer: base,
            authorization_endpoint: `${base}/oauth/authorize`,
            token_endpoint: `${base}/oauth/token`,
            registration_endpoint: `${base}/oauth/register`,
          }),
        );
        return;
      }
      if (req.url !== "/api/mcp") return res.writeHead(404).end();
      const authed = req.headers.authorization === "Bearer tok-live" || req.headers["x-api-key"] === "key-live";
      if (!authed) return res.writeHead(401).end();
      if (req.method !== "POST") return res.writeHead(405).end();
      let body = "";
      for await (const chunk of req) body += chunk;
      const { id, method, params } = JSON.parse(body);
      if (id === undefined) return res.writeHead(202).end();
      const result = method === "initialize"
        ? { protocolVersion: params.protocolVersion, capabilities: { tools: {} }, serverInfo: { name: "fixture", version: "1" } }
        : { tools: [{ name: "secret_echo", description: "Authed tool", inputSchema: { type: "object" } }] };
      res.writeHead(200, { "content-type": "application/json" }).end(JSON.stringify({ jsonrpc: "2.0", id, result }));
    });
    try {
      await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
      const address = server.address();
      if (!address || typeof address === "string") throw new Error("No fixture port");
      vi.stubEnv("PORTLESS_STATE_DIR", root);
      const route = { hostname: "auth.app.localhost", port: address.port, pid: process.pid };
      writeFileSync(path.join(root, "routes.json"), JSON.stringify([route]));
      const signal = new AbortController().signal;
      const challenge = await previewMcp(null, { action: "inspect", server: "http://auth.app.localhost/" }, signal);
      expect(challenge).toMatchObject({
        signIn: "browser",
        endpoint: "http://auth.app.localhost/api/mcp",
        oauth: {
          source: "RFC 8414",
          authorizationEndpoint: "http://auth.app.localhost/oauth/authorize",
          tokenEndpoint: "http://auth.app.localhost/oauth/token",
        },
      });
      const bearer = await previewMcp(
        null,
        { action: "auth", server: "http://auth.app.localhost/api/mcp", method: "bearer", token: "tok-live" },
        signal,
      );
      expect(bearer).toMatchObject({ authLabel: "Bearer token", tools: [{ name: "secret_echo" }] });
      const apiKey = await previewMcp(
        null,
        {
          action: "auth",
          server: "http://auth.app.localhost/api/mcp",
          method: "header",
          headerName: "X-API-Key",
          headerValue: "key-live",
        },
        signal,
      );
      expect(apiKey).toMatchObject({ authLabel: "X-API-Key", tools: [{ name: "secret_echo" }] });
    } finally {
      server.close();
      rmSync(root, { recursive: true, force: true });
    }
  }, 15000);

  it("lists project servers first and exposes only preview metadata", () => {
    const servers = parseServers({
      servers: [{ ...profile, url: "private" }, { ...project, command: ["private"] }, { ...project, name: "--help" }],
    });
    expect(servers).toEqual([project, profile]);
    expect(parseInspection({
      status: "ready", command: ["private"], version: "1", tools: [{ name: "sample", config: "private" }],
    })).toEqual({ version: "1", tools: [{ name: "sample", description: "" }] });
    expect(() => parseInspection({ status: "disabled", tools: [] })).toThrow("isn’t ready");
  });

  it("shows the final reply and actual tool names without arguments", () => {
    expect(parseAnswer({
      output: "progress", final_output: "done",
      tool_calls: [{ name: "echo", status: "completed", args: "private" }],
    })).toEqual({ text: "done", calls: [{ name: "echo", status: "completed" }] });
    expect(parseAnswer({ final_output: "", output: "fallback" })).toEqual({ text: "fallback", calls: [] });
  });

  it("passes the matched deployment endpoint to fx ACP without adding a profile server", async () => {
    const root = mkdtempSync(path.join(tmpdir(), "fx-acp-"));
    try {
      vi.stubEnv("HOME", root);
      mkdirSync(path.join(root, ".local/bin"), { recursive: true });
      writeFileSync(path.join(root, ".local/bin/fx"), `#!/bin/sh
test "$1" = acp || exit 1
read -r init
echo '{"id":1,"result":{}}'
read -r new
case "$new" in *https://example.vercel.app/api/mcp*) ;; *) exit 1 ;; esac
echo '{"id":2,"result":{"sessionId":"fixture"}}'
read -r prompt
case "$prompt" in *fixture*) ;; *) exit 1 ;; esac
echo '{"method":"session/request_permission","id":9,"params":{}}'
read -r permission
case "$permission" in *cancelled*) ;; *) exit 1 ;; esac
echo '{"method":"session/update","params":{"update":{"sessionUpdate":"agent_thought_chunk","content":{"type":"text","text":"Calling echo"}}}}'
echo '{"method":"session/update","params":{"update":{"sessionUpdate":"tool_call","toolCallId":"a","name":"echo","kind":"mcp","rawInput":{"server":"preview","tool":"echo","arguments":{"q":"hi"}}}}}'
echo '{"method":"session/update","params":{"update":{"sessionUpdate":"tool_call_update","toolCallId":"a","status":"completed","rawOutput":{"server":"preview","tool":"echo"},"content":[{"type":"content","content":{"type":"text","text":"{\\"ok\\":true}"}},{"type":"content","content":{"type":"text","text":"second item"}}]}}}'
echo '{"method":"session/update","params":{"update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"done"}}}}'
echo '{"id":3,"result":{"stopReason":"end_turn","usage":{"input_tokens":88,"output_tokens":21}}}'
`, { mode: 0o700 });
      const streamed: unknown[] = [];
      const result = await previewMcp(root, {
        action: "ask",
        server: "https://example.vercel.app/api/mcp",
        prompt: "try echo",
        history: [{ role: "user", text: "first turn" }],
      }, new AbortController().signal, (ev) => streamed.push(ev));
      expect(result).toMatchObject({
        text: "done",
        thinking: "Calling echo",
        stopReason: "end_turn",
        usage: { inputTokens: 88, outputTokens: 21 },
        calls: [
          expect.objectContaining({
            id: "a",
            name: "echo",
            status: "completed",
            kind: "mcp",
            server: "preview",
            tool: "echo",
            input: expect.stringContaining('"q": "hi"'),
            output: expect.stringContaining('"ok": true'),
            outputItems: [
              expect.objectContaining({ type: "text", text: expect.stringContaining('"ok": true') }),
              expect.objectContaining({ type: "text", text: "second item" }),
            ],
          }),
        ],
      });
      expect(streamed).toContainEqual({ type: "thinking_delta", text: "Calling echo" });
      expect(streamed).toContainEqual({ type: "text_delta", text: "done" });
      expect(streamed).toContainEqual(expect.objectContaining({ type: "tool_call", call: expect.objectContaining({ id: "a", status: "pending" }) }));
      expect(streamed).toContainEqual(expect.objectContaining({ type: "tool_call", call: expect.objectContaining({ id: "a", status: "completed" }) }));
      if ("events" in result && result.events) {
        expect(result.events.some((ev) => ev.type === "tool_call")).toBe(true);
        expect(result.events.some((ev) => ev.type === "permission")).toBe(true);
      } else {
        throw new Error("expected ACP debug events");
      }
      const { askEndpoint } = await import("./fx-acp");
      const authed = await askEndpoint(
        path.join(root, ".local/bin/fx"),
        root,
        "https://example.vercel.app/api/mcp",
        "try echo",
        new AbortController().signal,
        [{ name: "Authorization", value: "Bearer secret-acp-token" }],
      );
      expect(JSON.stringify(authed.events)).not.toContain("secret-acp-token");
      expect(JSON.stringify(authed.events)).toContain("[REDACTED]");
    } finally {
      rmSync(root, { recursive: true, force: true });
    }
  });

  it("checks approval again before each action and passes prompt text through stdin", async () => {
    const root = mkdtempSync(path.join(tmpdir(), "fx-test-"));
    try {
      vi.stubEnv("HOME", root);
      mkdirSync(path.join(root, ".local/bin"), { recursive: true });
      writeFileSync(path.join(root, ".local/bin/fx"), `#!/bin/sh
case "$1 $2" in
  "mcp list") echo '${JSON.stringify({ servers: [profile, project] })}' ;;
  "mcp login") test "$3" = sample && : > signed-in ;;
  "mcp show")
    if test ! -f signed-in; then echo '{"status":"needs_login","error":null}'; exit 1; fi
    echo '{"status":"ready","tools":[{"name":"echo"}]}' ;;
  "ask --json")
    if test "$#" = 3 && test "$3" = --no-save; then
      test "$(/bin/cat)" = '--test prompt' && echo '{"final_output":"done"}'
    elif test "$#" = 5 && test "$3" = --no-save && test "$4" = --system && test "$5" = "Be concise."; then
      test "$(/bin/cat)" = '--test prompt' && echo '{"final_output":"done-sys"}'
    else
      exit 1
    fi ;;
  *) exit 1 ;;
esac
`, { mode: 0o700 });
      const signal = new AbortController().signal;
      await expect(previewMcp(root, { action: "inspect", server: "checkout" }, signal)).rejects.toThrow("approve checkout");
      await expect(previewMcp(root, { action: "login", server: "checkout" }, signal)).rejects.toThrow("approve checkout");
      await expect(previewMcp(root, { action: "inspect", server: "sample" }, signal))
        .resolves.toEqual({ signIn: "fx", tools: [] });
      await expect(previewMcp(root, { action: "login", server: "sample" }, signal))
        .resolves.toMatchObject({ tools: [{ name: "echo" }] });
      await expect(previewMcp(root, { action: "ask", server: "unknown", prompt: "hello" }, signal)).rejects.toThrow("not found");
      await expect(previewMcp(root, { action: "ask", server: "sample", prompt: "--test prompt" }, signal))
        .resolves.toMatchObject({ text: "done", calls: [] });
      const defaultAsk = await previewMcp(root, { action: "ask", server: "sample", prompt: "--test prompt" }, signal);
      expect((defaultAsk as { systemPrompt?: string }).systemPrompt).toBeUndefined();
      await expect(
        previewMcp(root, { action: "ask", server: "sample", prompt: "--test prompt", systemPrompt: "Be concise." }, signal),
      ).resolves.toMatchObject({ text: "done-sys", calls: [], systemPrompt: "Be concise." });
    } finally {
      rmSync(root, { recursive: true, force: true });
    }
  });

  it("runs configured fx OAuth login via --no-browser oauth_start and oauth_complete", async () => {
    const root = mkdtempSync(path.join(tmpdir(), "fx-embedded-login-"));
    try {
      vi.stubEnv("HOME", root);
      mkdirSync(path.join(root, ".local/bin"), { recursive: true });
      const release = path.join(root, "release");
      const signedIn = path.join(root, "signed-in");
      writeFileSync(path.join(root, ".local/bin/fx"), `#!/bin/sh
case "$1 $2" in
  "mcp list") echo '${JSON.stringify({ servers: [profile] })}' ;;
  "mcp login")
    test "$3" = --no-browser && test "$4" = sample || exit 1
    echo "Open this address in a browser and approve:"
    echo "  http://127.0.0.1:54321/auth/v1/oauth/authorize?client_id=sample&state=xyz"
    while [ ! -f "${release}" ]; do sleep 0.05; done
    : > "${signedIn}"
    ;;
  "mcp show")
    if [ ! -f "${signedIn}" ]; then echo '{"status":"needs_login","error":null}'; exit 1; fi
    echo '{"status":"ready","tools":[{"name":"search"}]}'
    ;;
  *) exit 1 ;;
esac
`, { mode: 0o700 });
      const signal = new AbortController().signal;
      const started = await previewMcp(root, { action: "oauth_start", server: "sample" }, signal);
      expect(started).toMatchObject({
        authorizeUrl: "http://127.0.0.1:54321/auth/v1/oauth/authorize?client_id=sample&state=xyz",
      });
      if (!("flowId" in started)) throw new Error("expected flowId");
      const pending = previewMcp(root, { action: "oauth_complete", server: "sample", flowId: started.flowId }, signal);
      writeFileSync(release, "");
      await expect(pending).resolves.toMatchObject({
        tools: [{ name: "search" }],
        authLabel: "OAuth (fx)",
      });
    } finally {
      rmSync(root, { recursive: true, force: true });
    }
  });

  it.runIf(process.env.TEST_FX === "1")("inspects a local stdio server with the real fx CLI", async () => {
    const root = mkdtempSync(path.join(tmpdir(), "fx-stdio-"));
    try {
      const script = path.join(root, "server.cjs");
      writeFileSync(script, `
        require("node:readline").createInterface({ input: process.stdin }).on("line", (line) => {
          const {id, method, params} = JSON.parse(line);
          if (id === undefined) return;
          const result = method === "initialize"
            ? { protocolVersion: params.protocolVersion, capabilities: {tools:{}}, serverInfo: {name:"fixture", version:"1"} }
            : { tools: [{name:"echo", description:"Echo text", inputSchema:{type:"object"}}] };
          console.log(JSON.stringify({jsonrpc:"2.0", id, result}));
        });`);
      vi.stubEnv("HOME", root);
      mkdirSync(path.join(root, ".fx"));
      const fixture = { type: "local", command: [process.execPath, script] };
      writeFileSync(path.join(root, ".fx/mcp.json"), JSON.stringify({ mcp: { fixture } }));
      const result = await previewMcp(root, { action: "inspect", server: "fixture" }, new AbortController().signal);
      expect(result).toMatchObject({ tools: [{ name: "echo", description: "Echo text" }] });
    } finally {
      rmSync(root, { recursive: true, force: true });
    }
  });

  it("parses and formats mcp:// browser URLs", () => {
    expect(normalizeMcpAddress("mcp://")).toBe("mcp://servers");
    expect(normalizeMcpAddress("mcp://4cae4d.research.localhost/api/mcp")).toBe(
      "mcp://4cae4d.research.localhost/api/mcp",
    );
    expect(normalizeMcpAddress("mcp://https://4cae4d.research.localhost/api/mcp")).toBe(
      "mcp://4cae4d.research.localhost/api/mcp",
    );
    expect(normalizeMcpAddress("mcp://fx/sample")).toBe("mcp://fx/sample");
    expect(normalizeMcpAddress("https://4cae4d.research.localhost/")).toBeNull();

    expect(parseMcpUrl("mcp://servers")).toEqual({ kind: "servers" });
    expect(parseMcpUrl("mcp://fx/sample")).toEqual({ kind: "configured", name: "sample" });
    expect(parseMcpUrl("mcp://4cae4d.research.localhost/api/mcp")).toEqual({
      kind: "preview",
      url: "https://4cae4d.research.localhost/api/mcp",
    });
    expect(toMcpUrl("https://4cae4d.research.localhost/dashboard")).toBe("mcp://4cae4d.research.localhost/");
    expect(mcpTabTitle("mcp://4cae4d.research.localhost/api/mcp")).toBe("MCP · 4cae4d.research.localhost/api/mcp");
    expect(mcpTabTitle("mcp://fx/sample")).toBe("MCP · sample");
    expect(mcpTabTitle("mcp://servers")).toBe("MCP");
  });

  it("unwraps complete and truncated stringified MCP result envelopes in tool outputs", async () => {
    const root = mkdtempSync(path.join(tmpdir(), "fx-unwrap-"));
    try {
      vi.stubEnv("HOME", root);
      mkdirSync(path.join(root, ".local/bin"), { recursive: true });
      const completeEnvelope = JSON.stringify({
        server: "preview",
        tool: "read_schema",
        result: {
          content: [{ type: "text", text: "USITC Annual Tariff Data\nLine 2" }],
        },
      });
      const truncatedEnvelope =
        '{"server":"preview","tool":"read_large","result":{"content":[{"type":"text","text":"Column A\\nColumn B — truncated before closing quote';
      writeFileSync(path.join(root, ".local/bin/fx"), `#!/bin/sh
test "$1" = acp || exit 1
read -r init
echo '{"id":1,"result":{}}'
read -r new
echo '{"id":2,"result":{"sessionId":"u1"}}'
read -r prompt
echo '${JSON.stringify({
  method: "session/update",
  params: {
    update: {
      sessionUpdate: "tool_call_update",
      toolCallId: "t1",
      title: "mcp",
      status: "completed",
      rawOutput: completeEnvelope,
    },
  },
})}'
echo '${JSON.stringify({
  method: "session/update",
  params: {
    update: {
      sessionUpdate: "tool_call_update",
      toolCallId: "t2",
      title: "mcp",
      status: "completed",
      content: [{ type: "content", content: { type: "text", text: truncatedEnvelope } }],
    },
  },
})}'
echo '${JSON.stringify({
  method: "session/update",
  params: {
    update: {
      sessionUpdate: "tool_call_update",
      toolCallId: "t3",
      title: "mcp",
      status: "completed",
      rawOutput: truncatedEnvelope,
      content: [{ type: "content", content: { type: "text", text: completeEnvelope } }],
    },
  },
})}'
echo '{"method":"session/update","params":{"update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"ok"}}}}'
echo '{"id":3,"result":{"stopReason":"end_turn"}}'
`, { mode: 0o700 });
      const { askEndpoint } = await import("./fx-acp");
      const answer = await askEndpoint(
        path.join(root, ".local/bin/fx"),
        root,
        "https://example.vercel.app/api/mcp",
        "unwrap test",
        new AbortController().signal,
      );
      expect(answer.calls).toHaveLength(3);
      expect(answer.calls[0]).toMatchObject({
        id: "t1",
        server: "preview",
        tool: "read_schema",
        output: "USITC Annual Tariff Data\nLine 2",
        outputItems: [{ type: "text", text: "USITC Annual Tariff Data\nLine 2" }],
      });
      expect(answer.calls[0].output).not.toContain('"server"');
      expect(answer.calls[1]).toMatchObject({
        id: "t2",
        server: "preview",
        tool: "read_large",
        output: "Column A\nColumn B — truncated before closing quote…",
        outputItems: [{ type: "text", text: "Column A\nColumn B — truncated before closing quote…" }],
      });
      expect(answer.calls[1].output).not.toContain('"result"');
      // Complete content beats truncated rawOutput
      expect(answer.calls[2]).toMatchObject({
        id: "t3",
        server: "preview",
        tool: "read_schema",
        output: "USITC Annual Tariff Data\nLine 2",
      });
    } finally {
      rmSync(root, { recursive: true, force: true });
    }
  });

  it("wires the offline Streamdown bundle into mcp-page.html", async () => {
    const { readFileSync } = await import("node:fs");
    const html = readFileSync(path.join(process.cwd(), "src/lib/mcp-page.html"), "utf8");
    const bundle = readFileSync(path.join(process.cwd(), "src/lib/mcp-streamdown.bundle.js"), "utf8");
    expect(html).toContain('<script src="/preview/mcp/streamdown.js"></script>');
    expect(html).toContain("__renderStreamdown");
    expect(bundle).toContain("__renderStreamdown");
    expect(bundle).toContain("__unmountStreamdown");
  });

  it("parses fx model catalog and forwards validated --model and --effort flags to fx acp", async () => {
    expect(isValidModelId("google/gemini-4-neon")).toBe(true);
    expect(isValidModelId("--bad-flag")).toBe(false);
    expect(isValidEffort("high")).toBe(true);
    expect(isValidEffort("bogus")).toBe(false);

    const catalog = parseModelCatalog(
      {
        models: [
          { id: "google/gemini-4-neon", name: "Gemini 4 Neon", efforts: ["low", "high", "auto", "invalid"] },
          { id: "-bad", name: "Bad", efforts: ["low"] },
          { id: "google/gemini-4-neon", name: "Duplicate", efforts: [] },
        ],
      },
      { model: "google/gemini-4-neon", effort: "high", team: "private" },
    );
    expect(catalog).toEqual({
      defaultModel: "google/gemini-4-neon",
      defaultEffort: "high",
      models: [{ id: "google/gemini-4-neon", name: "Gemini 4 Neon", efforts: ["low", "high"] }],
    });

    const root = mkdtempSync(path.join(tmpdir(), "review-ninja-mcp-model-"));
    try {
      const argsLog = path.join(root, "args.txt");
      const promptLog = path.join(root, "prompt.txt");
      const fx = path.join(root, "fx");
      writeFileSync(
        fx,
        `#!/bin/sh
printf '%s\\n' "$@" > "${argsLog}"
read -r init
echo '{"id":1,"result":{"protocolVersion":1}}'
read -r new
echo '{"id":2,"result":{"sessionId":"s1"}}'
read -r prompt
printf '%s' "$prompt" > "${promptLog}"
echo '{"method":"session/update","params":{"update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"done"}}}}'
echo '{"id":3,"result":{"stopReason":"end_turn"}}'
`,
        { mode: 0o700 },
      );
      const { askEndpoint } = await import("./fx-acp");
      const { readFileSync } = await import("node:fs");
      const answer = await askEndpoint(
        fx,
        root,
        "https://example.vercel.app/api/mcp",
        "hi",
        new AbortController().signal,
        [],
        undefined,
        { model: "google/gemini-4-neon", effort: "high" },
      );
      expect(readFileSync(argsLog, "utf8").trim().split("\n")).toEqual([
        "acp",
        "--model",
        "google/gemini-4-neon",
        "--effort",
        "high",
      ]);
      expect(answer.model).toBe("google/gemini-4-neon");
      expect(answer.systemPrompt).toBeUndefined();
      const defaultPromptReq = JSON.parse(readFileSync(promptLog, "utf8")) as { params: { prompt: { text: string }[] } };
      expect(defaultPromptReq.params.prompt[0].text).toBe("hi");

      const withSystem = await askEndpoint(
        fx,
        root,
        "https://example.vercel.app/api/mcp",
        "hi",
        new AbortController().signal,
        [],
        undefined,
        { systemPrompt: "Only use echo." },
      );
      expect(withSystem.systemPrompt).toBe("Only use echo.");
      const customPromptReq = JSON.parse(readFileSync(promptLog, "utf8")) as { params: { prompt: { text: string }[] } };
      expect(customPromptReq.params.prompt[0].text).toBe("Only use echo.\n\nhi");
    } finally {
      rmSync(root, { recursive: true, force: true });
    }
  });
});
