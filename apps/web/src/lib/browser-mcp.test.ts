import { afterEach, describe, expect, it, vi } from "vitest";

import { browserMcp, browserOAuthDiscover } from "./browser-mcp";

const origin = "https://app.vercel.app";
const endpoint = `${origin}/mcp`;
const init = { protocolVersion: "2025-06-18", capabilities: { tools: {} } };

function reply(id: number, result: unknown) {
  return Response.json({ jsonrpc: "2.0", id, result });
}

describe("MCP browser sign-in", () => {
  afterEach(() => vi.unstubAllGlobals());

  it("does not reconnect from an identity provider or follow redirects", async () => {
    const fetch = vi.fn().mockResolvedValueOnce(new Response(null, { status: 401 }));
    vi.stubGlobal("location", { origin: "https://login.example.com" });
    vi.stubGlobal("fetch", fetch);
    await expect(browserMcp(endpoint, null, true)).rejects.toThrow("Return to the preview");
    expect(fetch).not.toHaveBeenCalled();
    await expect(browserMcp(endpoint)).rejects.toMatchObject({ status: 401 });
    expect(fetch).toHaveBeenCalledWith(endpoint, expect.objectContaining({ credentials: "include", redirect: "error" }));
  });

  it("rediscovers the real path after site sign-in and reads paginated JSON and SSE tools", async () => {
    vi.stubGlobal("location", { origin });
    const fetch = vi.fn(async (url: string, options: RequestInit) => {
      expect(options.credentials).toBe("same-origin");
      if (url !== `${origin}/api/mcp`) return new Response(null, { status: 404 });
      const { id, method, params } = JSON.parse(String(options.body));
      if (method === "initialize") {
        const response = reply(id, init);
        response.headers.set("Mcp-Session-Id", "test-session");
        return response;
      }
      expect(options.headers).toMatchObject({ "Mcp-Session-Id": "test-session", "MCP-Protocol-Version": init.protocolVersion });
      if (method === "notifications/initialized") return new Response(null, { status: 202 });
      expect(method).toBe("tools/list");
      if (!params.cursor) return reply(id, { tools: [{ name: "echo", inputSchema: { type: "object" } }], nextCursor: "next" });
      const result = { tools: [{ name: "lookup" }] };
      return new Response(`: keepalive\r\n\r\ndata: ${JSON.stringify({ jsonrpc: "2.0", id, result })}\r\n\r\n`, {
        headers: { "Content-Type": "text/event-stream" },
      });
    });
    vi.stubGlobal("fetch", fetch);
    const result = await browserMcp(endpoint, null, true, true);
    expect(result).toMatchObject({
      browser: true, endpoint: `${origin}/api/mcp`, tools: [{ name: "echo", schema: '{"type":"object"}' }, { name: "lookup" }],
    });
    expect(JSON.stringify(result)).not.toContain("test-session");
    expect(fetch).toHaveBeenCalledTimes(5);
  });

  it("never replays a tool when sign-in expires mid-call", async () => {
    const fetch = vi.fn()
      .mockResolvedValueOnce(reply(1, init))
      .mockResolvedValueOnce(new Response(null, { status: 202 }))
      .mockResolvedValueOnce(new Response(null, { status: 401 }));
    vi.stubGlobal("fetch", fetch);
    const call = { name: "echo", arguments: { value: "test" } };
    await expect(browserMcp(endpoint, call, false, true)).rejects.toMatchObject({ status: 401 });
    expect(JSON.parse(fetch.mock.calls[2][1].body)).toMatchObject({ method: "tools/call", params: call });
    expect(fetch).toHaveBeenCalledTimes(3);
  });

  it("rejects a sign-in page or an invalid handshake as an MCP response", async () => {
    vi.stubGlobal("fetch", vi.fn().mockResolvedValueOnce(reply(1, {})));
    await expect(browserMcp(endpoint)).rejects.toThrow("Invalid MCP handshake");
  });

  it("discovers OAuth metadata from browser with cookies and records CORS or redirect errors", async () => {
    vi.stubGlobal("location", { origin });
    const okFetch = vi.fn(async (url: string, options: RequestInit) => {
      expect(options.redirect).toBe("manual");
      if (url === endpoint) return new Response(null, { status: 401 });
      if (url === `${origin}/.well-known/oauth-protected-resource`) {
        expect(options.credentials).toBe("same-origin");
        return Response.json({ resource: endpoint, authorization_servers: [origin] });
      }
      if (url === `${origin}/.well-known/oauth-authorization-server`) {
        return Response.json({
          issuer: origin,
          authorization_endpoint: `${origin}/oauth/authorize`,
          token_endpoint: `${origin}/oauth/token`,
        });
      }
      return new Response(null, { status: 404 });
    });
    vi.stubGlobal("fetch", okFetch);
    const found = await browserOAuthDiscover(endpoint, true);
    expect(found.metadata).toMatchObject({
      authorizationEndpoint: `${origin}/oauth/authorize`,
      tokenEndpoint: `${origin}/oauth/token`,
      source: "RFC 9728 (browser)",
    });
    expect(found.attempts.some((a) => a.step === "prm" && a.outcome === "ok")).toBe(true);

    // CORS TypeError is explicitly reported so misconfigurations surface.
    vi.stubGlobal("fetch", vi.fn().mockRejectedValue(new TypeError("Failed to fetch")));
    const corsFail = await browserOAuthDiscover(endpoint, false);
    expect(corsFail.metadata).toBeNull();
    expect(corsFail.attempts.length).toBeGreaterThan(0);
    expect(corsFail.attempts[0].detail).toContain("CORS or network error");
    expect(corsFail.attempts[0].detail).toContain("Access-Control-Allow-Origin");

    // Opaque redirect reports Deployment Protection / SSO wall.
    vi.stubGlobal("fetch", vi.fn().mockResolvedValue({ type: "opaqueredirect", status: 0, headers: new Headers() }));
    const redirectFail = await browserOAuthDiscover(endpoint, true);
    expect(redirectFail.metadata).toBeNull();
    expect(redirectFail.attempts[0].detail).toContain("Deployment Protection");
  });
});
