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

  it("passes the matched deployment endpoint to fx ask via isolated FX_HOME without modifying ~/.fx/mcp.json", async () => {
    const root = mkdtempSync(path.join(tmpdir(), "fx-ask-"));
    try {
      vi.stubEnv("HOME", root);
      mkdirSync(path.join(root, ".local/bin"), { recursive: true });
      mkdirSync(path.join(root, ".fx"), { recursive: true });
      writeFileSync(path.join(root, ".fx/settings.json"), '{"default_model":"openai/gpt-5"}');
      writeFileSync(path.join(root, ".local/bin/fx"), `#!/bin/sh
test "$1" = ask && test "$2" = --stream-events && test "$3" = --auto || exit 1
test -n "$FX_HOME" && test -f "$FX_HOME/mcp.json" && test -f "$FX_HOME/settings.json" || exit 1
test ! -L "$FX_HOME/settings.json" || exit 1
case "$(/bin/cat "$FX_HOME/settings.json")" in *default_model*) ;; *) exit 1 ;; esac
case "$(/bin/cat "$FX_HOME/settings.json")" in *exa_search*deny*) ;; *) exit 1 ;; esac
case "$(/bin/cat "$FX_HOME/settings.json")" in *web_fetch*) exit 1 ;; *) ;; esac
case "$(/bin/cat "$FX_HOME/mcp.json")" in *https://example.vercel.app/api/mcp*) ;; *) exit 1 ;; esac
prompt="$(/bin/cat)"
case "$prompt" in *try\\ echo*) ;; *) exit 1 ;; esac
sdir="$FX_HOME/sessions/v2/sess_1"
mkdir -p "$sdir/blobs"
hash="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
printf '%s' '{"server":"preview","tool":"mcp_preview_echo","result":{"content":[{"type":"text","text":"{\\"ok\\":true}"}]}}' > "$sdir/blobs/$hash"
echo '{"type":"turn_start","session_id":"sess_1","model":"openai/gpt-5","provider":"openai"}'
echo '1797905463114 [sse] event type=reasoning-start bytes=35' >&2
echo '1797905463116 [sse] event type=reasoning-delta bytes=206' >&2
echo '1797905463119 [sse] event type=tool-input-start bytes=40' >&2
printf '%s\\n' '{"kind":"item","type":"tool_running","data":{"call_id":"a","tool_name":"mcp_preview_echo","arguments_json":"{\\"q\\":\\"hi\\"}"}}' >> "$sdir/log.jsonl"
echo '{"type":"tool_start","call_id":"a","name":"mcp_preview_echo","target":""}'
printf '%s\\n' '{"kind":"item","type":"assistant","data":{"text":"","provider_replay":{"parts_json":"[{\\"type\\":\\"reasoning\\",\\"text\\":\\"Calling echo\\"}]"}}}' >> "$sdir/log.jsonl"
printf '%s\\n' "{\\"kind\\":\\"item\\",\\"type\\":\\"tool_result\\",\\"data\\":{\\"call_id\\":\\"a\\",\\"tool_name\\":\\"mcp_preview_echo\\",\\"status\\":\\"success\\",\\"artifact_ref\\":\\"result-$hash.txt\\"}}" >> "$sdir/log.jsonl"
echo '{"type":"tool_end","call_id":"a","name":"mcp_preview_echo","status":"completed"}'
echo '1797905463121 [sse] event type=text-start bytes=30' >&2
echo '{"type":"text_delta","text":"done"}'
echo '1797905463141 [sse] event type=finish bytes=100' >&2
echo '{"type":"result","session_id":"sess_1","final_output":"done","exit_code":0,"model":"openai/gpt-5","usage":{"input_tokens":88,"output_tokens":21}}'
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
        model: "openai/gpt-5",
        usage: { inputTokens: 88, outputTokens: 21 },
        calls: [
          expect.objectContaining({
            id: "a",
            name: "mcp_preview_echo",
            status: "completed",
            server: "preview",
            tool: "echo",
            input: expect.stringContaining('"q": "hi"'),
            output: expect.stringContaining("mcp_preview_echo"),
          }),
        ],
      });
      expect(streamed).toContainEqual({ type: "thinking_delta", text: "Calling echo" });
      expect(streamed).toContainEqual({ type: "text_delta", text: "done" });
      expect(streamed.filter((ev) => (ev as { type?: string }).type === "status")).toEqual([
        { type: "status", text: "Thinking…" },
        { type: "status", text: "Preparing tool call…" },
        { type: "status", text: "Generating…" },
      ]);
      expect(streamed).toContainEqual(expect.objectContaining({ type: "tool_call", call: expect.objectContaining({ id: "a", status: "running" }) }));
      expect(streamed).toContainEqual(expect.objectContaining({ type: "tool_call", call: expect.objectContaining({ id: "a", status: "completed" }) }));
      if ("events" in result && result.events) {
        expect(result.events.some((ev) => ev.type === "tool_start")).toBe(true);
        expect(result.events.some((ev) => ev.type === "result")).toBe(true);
      } else {
        throw new Error("expected fx debug events");
      }
      const { askEndpoint } = await import("./fx-ask");
      const authed = await askEndpoint(
        path.join(root, ".local/bin/fx"),
        root,
        "https://example.vercel.app/api/mcp",
        "try echo",
        new AbortController().signal,
        [{ name: "Authorization", value: "Bearer secret-ask-token" }],
      );
      expect(JSON.stringify(authed.events)).not.toContain("secret-ask-token");
    } finally {
      rmSync(root, { recursive: true, force: true });
    }
  });

  it("checks approval again before each action and passes prompt text through stdin", async () => {
    const root = mkdtempSync(path.join(tmpdir(), "fx-test-"));
    try {
      vi.stubEnv("HOME", root);
      mkdirSync(path.join(root, ".local/bin"), { recursive: true });
      mkdirSync(path.join(root, ".fx"), { recursive: true });
      writeFileSync(
        path.join(root, ".fx/mcp.json"),
        JSON.stringify({
          mcpServers: {
            sample: { type: "http", url: "https://sample.example/mcp" },
            unrelated: { type: "http", url: "https://unrelated.example/mcp" },
          },
        }),
      );
      writeFileSync(path.join(root, ".local/bin/fx"), `#!/bin/sh
case "$1 $2" in
  "mcp list") echo '${JSON.stringify({ servers: [profile, project] })}' ;;
  "mcp login") test "$3" = sample && : > signed-in ;;
  "mcp show")
    if test ! -f signed-in; then echo '{"status":"needs_login","error":null}'; exit 1; fi
    echo '{"status":"ready","tools":[{"name":"echo"}]}' ;;
  "ask --stream-events")
    test -n "$FX_HOME" && test -f "$FX_HOME/mcp.json" && test -f "$FX_HOME/settings.json" || exit 1
    case "$(/bin/cat "$FX_HOME/mcp.json")" in *sample*) ;; *) exit 1 ;; esac
    case "$(/bin/cat "$FX_HOME/mcp.json")" in *unrelated*) exit 1 ;; *) ;; esac
    case "$(/bin/cat "$FX_HOME/settings.json")" in *exa_search*deny*) ;; *) exit 1 ;; esac
    if test "$#" = 3 && test "$3" = --auto; then
      test "$(/bin/cat)" = '--test prompt' && echo '{"type":"result","final_output":"done","exit_code":0}'
    elif test "$#" = 5 && test "$3" = --auto && test "$4" = --system && test "$5" = "Be concise."; then
      test "$(/bin/cat)" = '--test prompt' && echo '{"type":"result","final_output":"done-sys","exit_code":0}'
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

  it("parses fx ask stream tool events and redacts bearer tokens in errors", async () => {
    const root = mkdtempSync(path.join(tmpdir(), "fx-stream-"));
    try {
      vi.stubEnv("HOME", root);
      mkdirSync(path.join(root, ".local/bin"), { recursive: true });
      writeFileSync(path.join(root, ".local/bin/fx"), `#!/bin/sh
test "$1" = ask && test "$2" = --stream-events || exit 1
/bin/cat >/dev/null
echo '{"type":"tool_start","call_id":"t1","name":"mcp_preview_read_schema","target":"usitc"}'
printf '%s\\n' '{"type":"tool_end","call_id":"t1","name":"mcp_preview_read_schema","status":"completed","output":"USITC Annual Tariff Data\\nLine 2"}'
echo '{"type":"tool_start","call_id":"t2","name":"mcp_preview_read_large"}'
echo '{"type":"tool_end","call_id":"t2","name":"mcp_preview_read_large","status":"failed","error":"401 Bearer secret-token-999"}'
echo '{"type":"result","final_output":"ok","exit_code":0}'
`, { mode: 0o700 });
      const { askEndpoint } = await import("./fx-ask");
      const answer = await askEndpoint(
        path.join(root, ".local/bin/fx"),
        root,
        "https://example.vercel.app/api/mcp",
        "inspect test",
        new AbortController().signal,
      );
      expect(answer.calls).toHaveLength(2);
      expect(answer.calls[0]).toMatchObject({
        id: "t1",
        server: "preview",
        tool: "read_schema",
        input: "usitc",
        output: "USITC Annual Tariff Data\nLine 2",
      });
      expect(answer.calls[1]).toMatchObject({
        id: "t2",
        server: "preview",
        tool: "read_large",
        status: "failed",
      });
      expect(answer.calls[1].error).not.toContain("secret-token-999");
      expect(answer.calls[1].error).toContain("[REDACTED]");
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

  it("includes valid inline script with per-preview chat storage and switching in mcp-page.html", async () => {
    const { readFileSync } = await import("node:fs");
    const html = readFileSync(path.join(process.cwd(), "src/lib/mcp-page.html"), "utf8");
    const scriptMatches = [...html.matchAll(/<script>([\s\S]*?)<\/script>/g)];
    expect(scriptMatches.length).toBe(1);
    const script = scriptMatches[0][1];
    // Syntax-check the entire embedded page script.
    expect(() => new Function(script)).not.toThrow();
    expect(script).toContain("review-ninja:mcp-chats:v1:");
    expect(script).toContain("function selectChat(");
    expect(script).toContain("function startNewChat(");
    expect(script).toContain("function deleteChat(");
    expect(script).toContain("function renderChatSwitcher(");
  });

  it("parses fx model catalog and forwards validated --model, --effort, and --system flags to fx ask", async () => {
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
      const settingsLog = path.join(root, "settings.txt");
      const fx = path.join(root, "fx");
      writeFileSync(
        fx,
        `#!/bin/sh
printf '%s\\n' "$@" > "${argsLog}"
/bin/cat "$FX_HOME/settings.json" > "${settingsLog}"
/bin/cat > "${promptLog}"
echo '{"type":"result","final_output":"done","exit_code":0,"model":"google/gemini-4-neon"}'
`,
        { mode: 0o700 },
      );
      const { askEndpoint } = await import("./fx-ask");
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
        "ask",
        "--stream-events",
        "--auto",
        "--model",
        "google/gemini-4-neon",
        "--effort",
        "high",
      ]);
      expect(answer.model).toBe("google/gemini-4-neon");
      expect(answer.systemPrompt).toBeUndefined();
      expect(readFileSync(promptLog, "utf8")).toBe("hi");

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
      expect(readFileSync(argsLog, "utf8").trim().split("\n")).toEqual([
        "ask",
        "--stream-events",
        "--auto",
        "--system",
        "Only use echo.",
      ]);
      expect(readFileSync(promptLog, "utf8")).toBe("hi");

      // Configurable built-in tools: allow-all (empty list) and custom deny list.
      await askEndpoint(
        fx,
        root,
        "https://example.vercel.app/api/mcp",
        "hi",
        new AbortController().signal,
        [],
        undefined,
        { disabledBuiltInTools: [] },
      );
      expect(readFileSync(settingsLog, "utf8")).not.toContain("exa_search");

      await askEndpoint(
        fx,
        root,
        "https://example.vercel.app/api/mcp",
        "hi",
        new AbortController().signal,
        [],
        undefined,
        { disabledBuiltInTools: ["web_fetch", "shell"] },
      );
      const customSettings = JSON.parse(readFileSync(settingsLog, "utf8")) as {
        permission?: Record<string, string>;
      };
      expect(customSettings.permission).toEqual({
        web_fetch: "deny",
        shell: "deny",
        bash: "deny",
      });

      await expect(
        askEndpoint(
          fx,
          root,
          "https://example.vercel.app/api/mcp",
          "hi",
          new AbortController().signal,
          [],
          undefined,
          { disabledBuiltInTools: ["bogus_tool"] },
        ),
      ).rejects.toThrow("Unsupported built-in tool");
    } finally {
      rmSync(root, { recursive: true, force: true });
    }
  });
});
