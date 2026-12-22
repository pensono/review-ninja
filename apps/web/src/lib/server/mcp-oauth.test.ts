import { mkdtempSync, rmSync, statSync } from "node:fs";
import { createServer, type IncomingMessage, type ServerResponse } from "node:http";
import { tmpdir } from "node:os";
import path from "node:path";

import { describe, expect, it, vi } from "vitest";

vi.mock("server-only", () => ({}));

import {
  completeOAuthFlow,
  deleteMcpAuth,
  detectOAuth,
  detectOAuthReport,
  diagnoseAuthRejection,
  extractAuthorizeUrl,
  findPersistedOAuthSession,
  getMcpAuth,
  isOAuthSessionExpiring,
  isSafeOAuthUrl,
  parseWwwAuthenticate,
  refreshOAuthSession,
  savePersistedOAuthSession,
  startOAuthFlow,
  validateAuth,
} from "./mcp-oauth";

async function withServer(
  handler: (req: IncomingMessage, res: ServerResponse, baseUrl: string) => void | Promise<void>,
  run: (baseUrl: string) => Promise<void>,
) {
  let baseUrl = "";
  const server = createServer((req, res) => {
    void handler(req, res, baseUrl);
  });
  await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
  const address = server.address();
  if (!address || typeof address === "string") throw new Error("No port");
  baseUrl = `http://127.0.0.1:${address.port}`;
  try {
    await run(baseUrl);
  } finally {
    server.close();
  }
}

describe("MCP OAuth autodetection and auth mechanisms", () => {
  it("validates OAuth URLs and WWW-Authenticate parameters safely", () => {
    expect(isSafeOAuthUrl("https://auth.example.com/authorize", false)).not.toBeNull();
    expect(isSafeOAuthUrl("http://auth.example.com/authorize", false)).toBeNull();
    expect(isSafeOAuthUrl("https://user:pass@auth.example.com/authorize", false)).toBeNull();
    expect(isSafeOAuthUrl("https://169.254.169.254/latest", false)).toBeNull();
    expect(isSafeOAuthUrl("https://127.0.0.1/authorize", false)).toBeNull();
    expect(isSafeOAuthUrl("http://127.0.0.1:4621/authorize", true)).not.toBeNull();
    expect(isSafeOAuthUrl("http://branch.app.localhost/authorize", true)).not.toBeNull();
    expect(isSafeOAuthUrl("http://169.254.169.254/authorize", true)).toBeNull();

    expect(
      parseWwwAuthenticate(
        'Bearer realm="mcp", resource_metadata="https://app.vercel.app/.well-known/oauth-protected-resource", scope="mcp:read mcp:write"',
      ),
    ).toEqual({
      realm: "mcp",
      resource_metadata: "https://app.vercel.app/.well-known/oauth-protected-resource",
      scope: "mcp:read mcp:write",
    });
  });

  it("validates Bearer tokens and custom headers", () => {
    expect(validateAuth({ type: "bearer", token: "  tok-1  " })).toEqual({
      auth: { type: "bearer", token: "tok-1" },
      label: "Bearer token",
    });
    expect(validateAuth({ type: "header", name: "Authorization", value: "Bearer tok-2" })).toEqual({
      auth: { type: "bearer", token: "tok-2" },
      label: "Bearer token",
    });
    expect(validateAuth({ type: "header", name: "X-API-Key", value: "secret-key" })).toEqual({
      auth: { type: "header", name: "X-API-Key", value: "secret-key" },
      label: "X-API-Key",
    });
    expect(() => validateAuth({ type: "header", name: "Authorization", value: "Basic abc" })).toThrow("Bearer");
    expect(() => validateAuth({ type: "header", name: "Bad Header", value: "x" })).toThrow("valid HTTP header name");
    expect(() => validateAuth({ type: "bearer", token: "a\r\nb" })).toThrow("valid Bearer token");
  });

  it("autodetects RFC 9728 Protected Resource Metadata + RFC 8414 Authorization Server Metadata", async () => {
    await withServer(
      (req, res, base) => {
        if (req.url === "/api/mcp") {
          res.writeHead(401, {
            "www-authenticate": `Bearer resource_metadata="${base}/.well-known/oauth-protected-resource/api/mcp", scope="read"`,
          });
          res.end();
          return;
        }
        if (req.url === "/.well-known/oauth-protected-resource/api/mcp") {
          res.writeHead(200, { "content-type": "application/json" }).end(
            JSON.stringify({ resource: "http://app.localhost/api/mcp", authorization_servers: [base] }),
          );
          return;
        }
        if (req.url === "/.well-known/oauth-authorization-server") {
          res.writeHead(200, { "content-type": "application/json" }).end(
            JSON.stringify({
              issuer: base,
              authorization_endpoint: `${base}/authorize`,
              token_endpoint: `${base}/token`,
              registration_endpoint: `${base}/register`,
            }),
          );
          return;
        }
        res.writeHead(404).end();
      },
      async (base) => {
        const meta = await detectOAuth(new URL("http://app.localhost/api/mcp"), base, new AbortController().signal);
        expect(meta).toMatchObject({
          source: "RFC 9728",
          authorizationEndpoint: "http://app.localhost/authorize",
          tokenEndpoint: "http://app.localhost/token",
          registrationEndpoint: "http://app.localhost/register",
          resource: "http://app.localhost/api/mcp",
          scopes: ["read"],
        });
      },
    );
  });

  it("autodetects OIDC discovery and direct OAuth fallback, ignoring SPA HTML catch-alls", async () => {
    await withServer(
      (req, res, base) => {
        if (req.url === "/api/auth/.well-known/openid-configuration") {
          res.writeHead(200, { "content-type": "application/json" }).end(
            JSON.stringify({
              issuer: base,
              authorization_endpoint: `${base}/api/auth/oauth2/authorize`,
              token_endpoint: `${base}/api/auth/oauth2/token`,
            }),
          );
          return;
        }
        res.writeHead(404).end();
      },
      async (base) => {
        const meta = await detectOAuth(new URL("http://app.localhost/mcp"), base, new AbortController().signal);
        expect(meta).toMatchObject({
          source: "OpenID Connect",
          authorizationEndpoint: "http://app.localhost/api/auth/oauth2/authorize",
          tokenEndpoint: "http://app.localhost/api/auth/oauth2/token",
        });
      },
    );

    await withServer(
      (req, res) => {
        if (req.url === "/oauth/token" && req.method === "POST") {
          res.writeHead(400, { "content-type": "application/json" }).end(JSON.stringify({ error: "invalid_request" }));
          return;
        }
        res.writeHead(404).end();
      },
      async (base) => {
        const meta = await detectOAuth(new URL("http://app.localhost/mcp"), base, new AbortController().signal);
        expect(meta).toMatchObject({
          source: "Direct endpoint",
          authorizationEndpoint: "http://app.localhost/oauth/authorize",
          tokenEndpoint: "http://app.localhost/oauth/token",
        });
      },
    );

    await withServer(
      (_req, res) => {
        res.writeHead(200, { "content-type": "text/html" }).end("<html><body>App shell</body></html>");
      },
      async (base) => {
        const meta = await detectOAuth(new URL("http://app.localhost/mcp"), base, new AbortController().signal);
        expect(meta).toBeUndefined();
      },
    );
  });

  it("runs PKCE + DCR + loopback callback and prompts for Client ID when DCR is unavailable", async () => {
    let seenTokenBody = "";
    await withServer(
      async (req, res, base) => {
        if (req.url === "/.well-known/oauth-authorization-server") {
          res.writeHead(200, { "content-type": "application/json" }).end(
            JSON.stringify({
              issuer: base,
              authorization_endpoint: `${base}/authorize`,
              token_endpoint: `${base}/token`,
              registration_endpoint: `${base}/register`,
            }),
          );
          return;
        }
        if (req.url === "/register" && req.method === "POST") {
          res.writeHead(201, { "content-type": "application/json" }).end(JSON.stringify({ client_id: "web-dcr-1" }));
          return;
        }
        if (req.url === "/token" && req.method === "POST") {
          for await (const chunk of req) seenTokenBody += chunk;
          res.writeHead(200, { "content-type": "application/json" }).end(
            JSON.stringify({ access_token: "web-oauth-token", token_type: "Bearer" }),
          );
          return;
        }
        res.writeHead(404).end();
      },
      async (base) => {
        const signal = new AbortController().signal;
        const publicUrl = new URL("http://app.localhost/mcp");
        const started = await startOAuthFlow(publicUrl, base, {}, signal);
        expect("flowId" in started).toBe(true);
        if (!("flowId" in started)) return;

        const authUrl = new URL(started.authorizeUrl);
        expect(authUrl.searchParams.get("client_id")).toBe("web-dcr-1");
        expect(authUrl.searchParams.get("code_challenge_method")).toBe("S256");
        const redirectUri = new URL(authUrl.searchParams.get("redirect_uri")!);
        redirectUri.searchParams.set("code", "code-abc");
        redirectUri.searchParams.set("state", authUrl.searchParams.get("state")!);

        const tokenPromise = completeOAuthFlow(started.flowId, publicUrl.href, signal);
        const cb = await fetch(redirectUri.href);
        expect(cb.status).toBe(200);
        const token = await tokenPromise;
        expect(token).toBe("web-oauth-token");
        expect(seenTokenBody).toContain("code=code-abc");
        expect(seenTokenBody).toContain("code_verifier=");

        // Without DCR or clientId, returns needsClientId with metadata prefilled.
        const noDcr = await startOAuthFlow(
          publicUrl,
          base,
          { oauth: { authorizationEndpoint: `${base}/authorize`, tokenEndpoint: `${base}/token` } },
          signal,
        );
        expect(noDcr).toMatchObject({ needsClientId: true });
      },
    );
  });

  it("extracts safe authorize URLs from fx mcp login --no-browser output", () => {
    const out = [
      "Open this address in a browser and approve:",
      "  http://127.0.0.1:54321/auth/v1/oauth/authorize?response_type=code&scope=offline_access",
      "Then paste the address the browser ends on here, or wait if it comes back on its own.",
    ].join("\n");
    expect(extractAuthorizeUrl(out)).toBe(
      "http://127.0.0.1:54321/auth/v1/oauth/authorize?response_type=code&scope=offline_access",
    );
    expect(extractAuthorizeUrl("file:///etc/passwd javascript:alert(1)")).toBeNull();
  });

  it("persists OAuth sessions with 0600 permissions, resolves root URLs, refreshes tokens, and clears on logout", async () => {
    const dir = mkdtempSync(path.join(tmpdir(), "review-ninja-oauth-store-"));
    const storePath = path.join(dir, "mcp-oauth.json");
    vi.stubEnv("REVIEW_NINJA_MCP_OAUTH_PATH", storePath);
    try {
      await withServer(
        async (req, res) => {
          if (req.url === "/token" && req.method === "POST") {
            let body = "";
            for await (const chunk of req) body += chunk;
            expect(body).toContain("grant_type=refresh_token");
            expect(body).toContain("refresh_token=rt-1");
            res.writeHead(200, { "content-type": "application/json" }).end(
              JSON.stringify({ access_token: "at-2", refresh_token: "rt-2", expires_in: 3600 }),
            );
            return;
          }
          res.writeHead(404).end();
        },
        async (base) => {
          const saved = savePersistedOAuthSession("http://app.localhost/api/mcp/", {
            accessToken: "at-1",
            refreshToken: "rt-1",
            expiresAt: Date.now() - 1000,
            tokenEndpoint: "http://app.localhost/token",
            clientId: "cid-1",
          });
          expect(statSync(storePath).mode & 0o777).toBe(0o600);
          expect(isOAuthSessionExpiring(saved.session)).toBe(true);

          // Root URL finds saved /api/mcp session on the same origin.
          const found = findPersistedOAuthSession(new URL("http://app.localhost/"), ["/mcp", "/api/mcp", "/"]);
          expect(found?.session.endpoint).toBe("http://app.localhost/api/mcp");
          expect(found?.session.accessToken).toBe("at-1");

          const refreshed = await refreshOAuthSession(
            found!.session,
            new URL("http://app.localhost/api/mcp"),
            base,
            new AbortController().signal,
          );
          expect(refreshed?.session.accessToken).toBe("at-2");
          expect(refreshed?.session.refreshToken).toBe("rt-2");
          expect(isOAuthSessionExpiring(refreshed!.session)).toBe(false);
          expect(getMcpAuth(refreshed!.authId, "http://app.localhost/api/mcp")?.auth).toEqual({
            type: "bearer",
            token: "at-2",
          });

          deleteMcpAuth(refreshed!.authId);
          expect(findPersistedOAuthSession(new URL("http://app.localhost/"), ["/mcp", "/api/mcp", "/"])).toBeUndefined();
        },
      );
    } finally {
      vi.unstubAllEnvs();
      rmSync(dir, { recursive: true, force: true });
    }
  });

  it("reports exact redirect targets and non-JSON responses when OAuth discovery fails", async () => {
    const signal = new AbortController().signal;

    // 1. Vercel Deployment Protection 302 redirect.
    await withServer(
      (_req, res) => {
        res.writeHead(302, { Location: "https://vercel.com/sso-api?url=https://preview.vercel.app/" }).end();
      },
      async (base) => {
        const publicUrl = new URL("http://preview.localhost/api/mcp");
        const report = await detectOAuthReport(publicUrl, base, signal);
        expect(report.metadata).toBeUndefined();
        expect(report.attempts.some((a) => a.url.endsWith("/.well-known/oauth-protected-resource") && a.status === 302)).toBe(true);
        expect(report.attempts.some((a) => a.location?.includes("vercel.com/sso-api"))).toBe(true);
        expect(report.message).toContain("blocked by a login redirect");
        expect(report.message).toContain("vercel.com/sso-api");

        const started = await startOAuthFlow(publicUrl, base, {}, signal);
        expect(started).toMatchObject({ needsClientId: true });
        if ("needsClientId" in started) {
          expect(started.message).toContain("vercel.com/sso-api");
          expect(started.attempts?.length).toBeGreaterThan(0);
        }
      },
    );

    // 2. HTML 200 SPA fallback.
    await withServer(
      (_req, res) => {
        res.writeHead(200, { "content-type": "text/html; charset=utf-8" }).end("<html><body>App</body></html>");
      },
      async (base) => {
        const publicUrl = new URL("http://spa.localhost/mcp");
        const report = await detectOAuthReport(publicUrl, base, signal);
        expect(report.metadata).toBeUndefined();
        expect(report.attempts.some((a) => a.detail.includes("text/html — not valid JSON"))).toBe(true);
        expect(report.message).toContain("text/html — not valid JSON");
      },
    );

    // 3. Deployment Protection returning HTTP 401 across all .well-known paths.
    await withServer(
      (_req, res) => {
        res.writeHead(401).end("Unauthorized");
      },
      async (base) => {
        const publicUrl = new URL("http://protected.localhost/mcp");
        const report = await detectOAuthReport(publicUrl, base, signal);
        expect(report.metadata).toBeUndefined();
        expect(report.message).toContain("Deployment Protection");
      },
    );

    // 4. Auth rejection surfaces WWW-Authenticate error and response body snippet.
    await withServer(
      (_req, res) => {
        res
          .writeHead(401, {
            "content-type": "application/json",
            "www-authenticate": 'Bearer error="invalid_token", error_description="Audience mismatch"',
          })
          .end(JSON.stringify({ error: "invalid_token" }));
      },
      async (base) => {
        const diag = await diagnoseAuthRejection(
          new URL("http://mcp.localhost/mcp"),
          base,
          { type: "bearer", token: "tok-1" },
          signal,
        );
        expect(diag.summary).toContain("invalid_token");
        expect(diag.summary).toContain("Audience mismatch");
        expect(diag.attempts).toHaveLength(1);
        expect(diag.attempts[0].detail).toContain("WWW-Authenticate");
      },
    );
  });
});
