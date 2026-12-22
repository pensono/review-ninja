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
          const rawAnn = tool.annotations && typeof tool.annotations === "object" ? tool.annotations : null;
          const annotations = rawAnn
            ? {
                ...(typeof rawAnn.title === "string" && rawAnn.title ? { title: rawAnn.title } : {}),
                ...(typeof rawAnn.readOnlyHint === "boolean" ? { readOnlyHint: rawAnn.readOnlyHint } : {}),
                ...(typeof rawAnn.destructiveHint === "boolean" ? { destructiveHint: rawAnn.destructiveHint } : {}),
                ...(typeof rawAnn.idempotentHint === "boolean" ? { idempotentHint: rawAnn.idempotentHint } : {}),
                ...(typeof rawAnn.openWorldHint === "boolean" ? { openWorldHint: rawAnn.openWorldHint } : {}),
              }
            : undefined;
          const hasAnn = annotations && Object.keys(annotations).length > 0;
          const title = (typeof tool.title === "string" && tool.title) || annotations?.title || undefined;
          tools.push({
            name: tool.name,
            ...(title ? { title } : {}),
            description: typeof tool.description === "string" ? tool.description : "",
            schema: JSON.stringify(tool.inputSchema ?? {}),
            ...(tool.outputSchema ? { outputSchema: JSON.stringify(tool.outputSchema) } : {}),
            ...(hasAnn ? { annotations } : {}),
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

/**
 * Discovers MCP OAuth endpoints from inside the browser so same-origin preview cookies
 * (such as Vercel Deployment Protection `_vercel_jwt`) are sent automatically, and any
 * cross-origin CORS misconfigurations are surfaced directly in `attempts`.
 *
 * @param {string} endpoint
 * @param {boolean} sameOrigin
 * @param {AbortSignal | undefined} signal
 * @returns {Promise<{ metadata: import("./mcp-preview").McpOAuthMetadata | null; attempts: import("./mcp-preview").McpOAuthProbeAttempt[] }>}
 */
export async function browserOAuthDiscover(endpoint, sameOrigin = false, signal = undefined) {
  const publicUrl = new URL(endpoint);
  const publicOrigin = publicUrl.origin;
  if (sameOrigin && location.origin !== publicOrigin) {
    return {
      metadata: null,
      attempts: [{
        step: "probe",
        method: "GET",
        url: endpoint,
        source: "browser",
        outcome: "error",
        detail: `Preview browser tab is on ${location.origin}, not ${publicOrigin}. Return to the preview site first.`,
      }],
    };
  }
  const allowLoopback = publicUrl.protocol === "http:";
  const attempts = [];

  function isSafeUrl(raw) {
    try {
      const u = new URL(raw);
      if (u.username || u.password || u.hash) return false;
      const host = u.hostname.toLowerCase();
      const loopback = host === "127.0.0.1" || host === "localhost" || host === "::1" || host.endsWith(".localhost");
      if (u.protocol === "https:") return !host.startsWith("169.254.") && !host.startsWith("fe80:");
      return u.protocol === "http:" && allowLoopback && loopback;
    } catch {
      return false;
    }
  }

  function parseWwwAuthenticate(header) {
    const out = {};
    const re = /([a-zA-Z0-9_-]+)\s*=\s*(?:"([^"]*)"|([^\s,]+))/g;
    let match;
    while ((match = re.exec(header))) {
      const key = match[1].toLowerCase();
      if (!(key in out)) out[key] = match[2] ?? match[3] ?? "";
    }
    return out;
  }

  async function probe(step, method, targetUrl, opts = {}) {
    const targetOrigin = new URL(targetUrl).origin;
    const isSame = targetOrigin === publicOrigin;
    const timeout = AbortSignal.timeout(3000);
    const mergedSignal = signal ? AbortSignal.any([signal, timeout]) : timeout;
    try {
      const response = await fetch(targetUrl, {
        method,
        headers: { Accept: "application/json", ...(opts.headers || {}) },
        body: opts.body,
        redirect: "manual",
        cache: "no-store",
        mode: isSame && sameOrigin ? "same-origin" : "cors",
        credentials: isSame ? (sameOrigin ? "same-origin" : "include") : "omit",
        signal: mergedSignal,
      });
      if (response.type === "opaqueredirect" || (response.status >= 300 && response.status < 400)) {
        const loc = response.headers.get("location") || undefined;
        const detail = loc
          ? `HTTP ${response.status} redirect → ${loc}`
          : "Redirected (browser opaque redirect — likely SSO / Deployment Protection login)";
        attempts.push({ step, method, url: targetUrl, source: "browser", status: response.status || 302, location: loc, outcome: "error", detail });
        return { redirected: true, status: response.status || 302, headers: response.headers, text: "" };
      }
      const text = await response.text();
      return { redirected: false, status: response.status, headers: response.headers, text };
    } catch (err) {
      const msg = err && err.message ? err.message : String(err);
      const hint = isSame && sameOrigin ? msg : `CORS or network error (${msg}) — check Access-Control-Allow-Origin headers`;
      attempts.push({ step, method, url: targetUrl, source: "browser", outcome: "error", detail: hint });
      return null;
    }
  }

  async function fetchJson(step, targetUrl) {
    const res = await probe(step, "GET", targetUrl);
    if (!res || res.redirected) return null;
    if (res.status !== 200) {
      attempts.push({ step, method: "GET", url: targetUrl, source: "browser", status: res.status, outcome: "miss", detail: `HTTP ${res.status}` });
      return null;
    }
    const contentType = res.headers.get("content-type") || "";
    try {
      return { data: JSON.parse(res.text), status: res.status };
    } catch {
      const kind = contentType.split(";")[0].trim() || "non-JSON";
      attempts.push({ step, method: "GET", url: targetUrl, source: "browser", status: res.status, outcome: "miss", detail: `HTTP 200 (${kind} — not JSON)` });
      return null;
    }
  }

  // 1. Probe MCP endpoint for WWW-Authenticate header hints.
  let wwwParams = {};
  const initProbe = await probe("probe", "POST", publicUrl.href, { headers: { "Content-Type": "application/json" } });
  if (initProbe && !initProbe.redirected) {
    const www = initProbe.headers.get("www-authenticate");
    if (www) wwwParams = parseWwwAuthenticate(www);
    attempts.push({
      step: "probe",
      method: "POST",
      url: publicUrl.href,
      source: "browser",
      status: initProbe.status,
      outcome: www ? "ok" : "miss",
      detail: www ? `HTTP ${initProbe.status} with WWW-Authenticate header` : `HTTP ${initProbe.status} (no WWW-Authenticate header)`,
    });
  }
  const headerScopes = (wwwParams.scope || "").split(/\s+/).filter(Boolean);

  // 2. RFC 9728 Protected Resource Metadata.
  const trimmedPath = publicUrl.pathname === "/" ? "" : publicUrl.pathname.replace(/\/+$/, "");
  const prmCandidates = [];
  if (wwwParams.resource_metadata && isSafeUrl(wwwParams.resource_metadata)) prmCandidates.push(wwwParams.resource_metadata);
  if (trimmedPath) prmCandidates.push(`${publicOrigin}/.well-known/oauth-protected-resource${trimmedPath}`);
  prmCandidates.push(`${publicOrigin}/.well-known/oauth-protected-resource`);
  prmCandidates.push(`${publicOrigin}/api/auth/.well-known/oauth-protected-resource`);

  let prm;
  for (const candidate of new Set(prmCandidates)) {
    const found = await fetchJson("prm", candidate);
    if (!found || !found.data || typeof found.data !== "object") continue;
    const servers = Array.isArray(found.data.authorization_servers)
      ? found.data.authorization_servers.filter((s) => typeof s === "string")
      : [];
    const resource = typeof found.data.resource === "string" ? found.data.resource : undefined;
    const scopesSupported = Array.isArray(found.data.scopes_supported)
      ? found.data.scopes_supported.filter((s) => typeof s === "string")
      : [];
    if (servers.length > 0 || resource) {
      prm = { resource, authorization_servers: servers, scopes_supported: scopesSupported };
      attempts.push({
        step: "prm",
        method: "GET",
        url: candidate,
        source: "browser",
        status: found.status,
        outcome: "ok",
        detail: `Found PRM (${servers.length} authorization server${servers.length === 1 ? "" : "s"})`,
      });
      break;
    }
    attempts.push({
      step: "prm",
      method: "GET",
      url: candidate,
      source: "browser",
      status: found.status,
      outcome: "miss",
      detail: "HTTP 200, JSON missing authorization_servers and resource",
    });
  }

  // 3. RFC 8414 Authorization Server Metadata & OpenID Connect Discovery.
  const issuers = [];
  for (const raw of prm?.authorization_servers || []) {
    if (isSafeUrl(raw)) issuers.push(new URL(raw));
  }
  issuers.push(new URL(publicOrigin));

  const seenIssuers = new Set();
  for (const issuerUrl of issuers) {
    if (seenIssuers.has(issuerUrl.href)) continue;
    seenIssuers.add(issuerUrl.href);
    const issuerOrigin = issuerUrl.origin;
    const issuerPath = issuerUrl.pathname === "/" ? "" : issuerUrl.pathname.replace(/\/+$/, "");
    const candidates = [];
    if (issuerPath) {
      candidates.push({ url: `${issuerOrigin}/.well-known/oauth-authorization-server${issuerPath}`, source: prm ? "RFC 9728" : "RFC 8414" });
      candidates.push({ url: `${issuerOrigin}/.well-known/openid-configuration${issuerPath}`, source: prm ? "RFC 9728" : "OpenID Connect" });
      candidates.push({ url: `${issuerOrigin}${issuerPath}/.well-known/openid-configuration`, source: prm ? "RFC 9728" : "OpenID Connect" });
    }
    candidates.push({ url: `${issuerOrigin}/.well-known/oauth-authorization-server`, source: prm ? "RFC 9728" : "RFC 8414" });
    candidates.push({ url: `${issuerOrigin}/.well-known/openid-configuration`, source: prm ? "RFC 9728" : "OpenID Connect" });
    if (issuerOrigin === publicOrigin) {
      candidates.push({ url: `${issuerOrigin}/api/auth/.well-known/oauth-authorization-server`, source: prm ? "RFC 9728" : "RFC 8414" });
      candidates.push({ url: `${issuerOrigin}/api/auth/.well-known/openid-configuration`, source: prm ? "RFC 9728" : "OpenID Connect" });
    }
    for (const candidate of candidates) {
      const found = await fetchJson("as", candidate.url);
      if (!found || !found.data || typeof found.data !== "object") continue;
      const authEp = typeof found.data.authorization_endpoint === "string" ? found.data.authorization_endpoint : "";
      const tokenEp = typeof found.data.token_endpoint === "string" ? found.data.token_endpoint : "";
      if (!authEp || !tokenEp || !isSafeUrl(authEp) || !isSafeUrl(tokenEp)) {
        attempts.push({
          step: "as",
          method: "GET",
          url: candidate.url,
          source: "browser",
          status: found.status,
          outcome: "miss",
          detail: "HTTP 200, missing valid authorization_endpoint or token_endpoint",
        });
        continue;
      }
      const regEp = typeof found.data.registration_endpoint === "string" && isSafeUrl(found.data.registration_endpoint)
        ? found.data.registration_endpoint
        : undefined;
      const prmScopes = prm?.scopes_supported || [];
      const asScopes = Array.isArray(found.data.scopes_supported)
        ? found.data.scopes_supported.filter((s) => typeof s === "string")
        : [];
      const scopes = headerScopes.length > 0
        ? headerScopes
        : prmScopes.length > 0
          ? prmScopes
          : asScopes.includes("offline_access")
            ? ["offline_access"]
            : [];
      attempts.push({
        step: "as",
        method: "GET",
        url: candidate.url,
        source: "browser",
        status: found.status,
        outcome: "ok",
        detail: `Found ${candidate.source} metadata`,
      });
      return {
        metadata: {
          issuer: typeof found.data.issuer === "string" ? found.data.issuer : undefined,
          authorizationEndpoint: authEp,
          tokenEndpoint: tokenEp,
          registrationEndpoint: regEp,
          resource: prm?.resource,
          scopes,
          source: `${candidate.source} (browser)`,
        },
        attempts,
      };
    }
  }

  // 4. Direct OAuth endpoint fallback.
  const directPairs = [
    ["/authorize", "/token", "/register"],
    ["/oauth/authorize", "/oauth/token", "/oauth/register"],
    ["/oauth2/authorize", "/oauth2/token", "/oauth2/register"],
    ["/api/oauth/authorize", "/api/oauth/token", "/api/oauth/register"],
    ["/api/auth/oauth2/authorize", "/api/auth/oauth2/token", "/api/auth/oauth2/register"],
  ];
  const rfc6749Errors = new Set([
    "invalid_request", "invalid_client", "invalid_grant", "unauthorized_client", "unsupported_grant_type",
  ]);
  for (const [authPath, tokenPath, regPath] of directPairs) {
    const tokenUrl = `${publicOrigin}${tokenPath}`;
    const res = await probe("direct", "POST", tokenUrl, {
      headers: { "Content-Type": "application/x-www-form-urlencoded" },
      body: "",
    });
    if (!res || res.redirected) continue;
    if (res.status !== 400 && res.status !== 401) {
      attempts.push({ step: "direct", method: "POST", url: tokenUrl, source: "browser", status: res.status, outcome: "miss", detail: `HTTP ${res.status}` });
      continue;
    }
    try {
      const parsed = JSON.parse(res.text);
      if (parsed && typeof parsed.error === "string" && rfc6749Errors.has(parsed.error)) {
        attempts.push({ step: "direct", method: "POST", url: tokenUrl, source: "browser", status: res.status, outcome: "ok", detail: `Direct token endpoint (${parsed.error})` });
        return {
          metadata: {
            issuer: publicOrigin,
            authorizationEndpoint: `${publicOrigin}${authPath}`,
            tokenEndpoint: tokenUrl,
            registrationEndpoint: `${publicOrigin}${regPath}`,
            resource: prm?.resource,
            scopes: headerScopes,
            source: "Direct endpoint (browser)",
          },
          attempts,
        };
      }
    } catch {}
    attempts.push({ step: "direct", method: "POST", url: tokenUrl, source: "browser", status: res.status, outcome: "miss", detail: `HTTP ${res.status} (not an RFC 6749 JSON error)` });
  }

  return { metadata: null, attempts };
}
