// This self-contained function also runs in WebKit's isolated client world on Mac.
// Authentication stays in the browser. Only MCP results leave this function.
/**
 * @param {string} endpoint
 * @param {{name:string, arguments:Record<string,unknown>} | null} call
 * @param {boolean} sameOrigin
 * @param {boolean} discover
 * @param {AbortSignal | undefined} signal
 * @returns {Promise<import("./mcp-preview").McpInspection | import("./mcp-preview").FxAnswer>}
 */
export async function browserMcp(endpoint, call = null, sameOrigin = false, discover = false, signal = undefined) {
  const url = new URL(endpoint);
  if (sameOrigin && location.origin !== url.origin) throw new Error("Return to the preview site to reconnect.");
  if (url.username || url.password || url.search || url.hash || !/^https?:$/.test(url.protocol)) {
    throw new Error("Invalid MCP endpoint.");
  }
  const paths = discover && !call ? [...new Set([url.pathname, "/mcp", "/api/mcp", "/"])] : [url.pathname];
  let unauthorized = false;
  let failure;
  for (const path of paths) {
    const target = url.origin + path;
    const headers = { "Content-Type": "application/json", Accept: "application/json, text/event-stream" };
    let id = 0;
    async function request(method, params, notify = false) {
      const message = { jsonrpc: "2.0", method, params, ...(notify ? {} : { id: ++id }) };
      const timeout = AbortSignal.timeout(call ? 30000 : 6000);
      const response = await fetch(target, {
        method: "POST", headers, body: JSON.stringify(message), redirect: "error", cache: "no-store",
        credentials: sameOrigin ? "same-origin" : "include", signal: signal ? AbortSignal.any([signal, timeout]) : timeout,
      });
      if (!response.ok || notify) {
        await response.body?.cancel();
        if (response.status === 401) unauthorized = true;
        if (!response.ok) throw new Error(`MCP returned HTTP ${response.status}.`);
        return;
      }
      if (method === "initialize") {
        const session = response.headers.get("Mcp-Session-Id");
        if (session) headers["Mcp-Session-Id"] = session;
      }
      const stream = response.headers.get("Content-Type")?.includes("text/event-stream");
      const reader = response.body?.getReader();
      if (!reader) throw new Error("Empty MCP response.");
      let body = "", bytes = 0;
      const decoder = new TextDecoder();
      try {
        for (;;) {
          const { value, done } = await reader.read();
          bytes += value?.length ?? 0;
          if (bytes > 2097152) throw new Error("MCP response exceeds 2 MB.");
          body += decoder.decode(value, { stream: !done });
          if (stream || done) {
            const events = stream ? body.split(/\r?\n\r?\n/) : [body];
            body = done ? "" : events.pop();
            for (const event of events) {
              const data = stream ? event.split(/\r?\n/).filter((line) => line.startsWith("data:"))
                .map((line) => line.slice(5).trimStart()).join("\n") : event;
              if (!data) continue;
              const reply = JSON.parse(data);
              if (reply.id !== message.id || reply.jsonrpc !== "2.0") continue;
              if (reply.error) throw new Error(`MCP ${method} failed (${reply.error.code}).`);
              if (!reply.result || typeof reply.result !== "object") throw new Error(`Invalid MCP ${method} response.`);
              return reply.result;
            }
          }
          if (done) throw new Error("No matching MCP response.");
        }
      } finally {
        await reader.cancel().catch(() => {});
      }
    }
    try {
      const init = await request("initialize", {
        protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "review-ninja", version: "1" },
      });
      if (typeof init?.protocolVersion !== "string" || !init.capabilities) throw new Error("Invalid MCP handshake.");
      headers["MCP-Protocol-Version"] = init.protocolVersion;
      await request("notifications/initialized", {}, true);
      if (call) {
        const result = await request("tools/call", call);
        return { text: JSON.stringify(result, null, 2), calls: [{ name: call.name, status: result?.isError ? "failed" : "completed" }] };
      }
      const tools = [];
      let cursor;
      for (let page = 0; init.capabilities.tools && page < 10; page++) {
        const list = await request("tools/list", cursor ? { cursor } : {});
        if (!Array.isArray(list?.tools)) throw new Error("Invalid tool list.");
        for (const tool of list.tools) {
          if (typeof tool?.name !== "string") continue;
          tools.push({
            name: tool.name, description: typeof tool.description === "string" ? tool.description : "",
            schema: JSON.stringify(tool.inputSchema ?? {}),
          });
        }
        cursor = list.nextCursor;
        if (!cursor) break;
      }
      return { status: "browser", browser: true, endpoint: target, version: init.protocolVersion, tools };
    } catch (error) {
      failure = error;
      // Never replay a tool call, including after an authentication failure.
      if (call || signal?.aborted) break;
    }
  }
  if (unauthorized) throw Object.assign(
    new Error("Still signed out (HTTP 401). Sign in to the site or use an OAuth server configured in fx."),
    { status: 401 },
  );
  throw failure;
}
