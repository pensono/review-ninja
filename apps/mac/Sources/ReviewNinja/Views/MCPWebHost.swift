import AppKit
import Foundation
import ReviewCore
import WebKit

/// Serves the bundled `mcp-page.html` application (and its offline Streamdown bundle)
/// for any `mcp://` URL loaded in `WKWebView`.
final class MCPURLSchemeHandler: NSObject, WKURLSchemeHandler {
    private static func loadResourceData(
        name: String,
        ext: String,
        relativeDevPath: String
    ) -> Data? {
        var resourceURL = Bundle.main.url(forResource: name, withExtension: ext)
        #if DEBUG
        if resourceURL == nil {
            resourceURL = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .appendingPathComponent(relativeDevPath)
                .standardizedFileURL
        }
        #endif
        guard let resourceURL else { return nil }
        return try? Data(contentsOf: resourceURL)
    }

    private static func loadPageData() -> Data {
        if let data = loadResourceData(
            name: "mcp-page",
            ext: "html",
            relativeDevPath: "../../../../web/src/lib/mcp-page.html"
        ) {
            return data
        }
        return Data("<!doctype html><meta charset=\"utf-8\"><title>MCP</title><body style=\"font-family:-apple-system,sans-serif;padding:24px\">MCP page resource missing from this build.</body>".utf8)
    }

    private static func loadStreamdownData() -> Data {
        loadResourceData(
            name: "mcp-streamdown.bundle",
            ext: "js",
            relativeDevPath: "../../../../web/src/lib/mcp-streamdown.bundle.js"
        ) ?? Data()
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }
        let isStreamdown = url.path == "/preview/mcp/streamdown.js"
        let data = isStreamdown ? Self.loadStreamdownData() : Self.loadPageData()
        let response = URLResponse(
            url: url,
            mimeType: isStreamdown ? "application/javascript" : "text/html",
            expectedContentLength: data.count,
            textEncodingName: "utf-8"
        )
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(data)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {}
}

/// Bridges the embedded `mcp://` webpage to `FXPreview`, OAuth flows, and Preview tabs.
/// Strictly gated so only main-frame `mcp://` documents can call into native `fx`.
@MainActor
final class MCPPageBridge: NSObject, WKScriptMessageHandlerWithReply {
    static let handlerName = "reviewNinjaMcp"

    private struct StoredAuth {
        let endpoint: String
        let auth: FXPreview.Auth
        let label: String
        let oauthEndpoint: String?
    }

    private enum PendingOAuth {
        case preview(flow: MCPOAuthFlow, endpoint: String, tab: PreviewBrowser?)
        case fx(session: FXPreview.OAuthLoginSession, name: String, tab: PreviewBrowser?)

        var tab: PreviewBrowser? {
            switch self {
            case .preview(_, _, let tab), .fx(_, _, let tab): tab
            }
        }

        func cancel() {
            switch self {
            case .preview(let flow, _, _): flow.cancel()
            case .fx(let session, _, _): session.cancel()
            }
        }
    }

    weak var ownerBrowser: PreviewBrowser?
    weak var tabs: PreviewTabs?

    private var authStore: [String: StoredAuth] = [:]
    private var pendingFlows: [String: PendingOAuth] = [:]
    private var activeTasks: [UUID: Task<Void, Never>] = [:]
    private weak var browserSiteTab: PreviewBrowser?

    func tearDown() {
        for task in activeTasks.values { task.cancel() }
        activeTasks.removeAll()
        for flow in pendingFlows.values {
            flow.cancel()
            if let tab = flow.tab { tabs?.closeBrowser(tab) }
        }
        pendingFlows.removeAll()
        authStore.removeAll()
        browserSiteTab = nil
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage,
        replyHandler: @escaping @MainActor (Any?, String?) -> Void
    ) {
        // Security boundary: never allow external http(s) pages or subframes to invoke fx.
        guard message.frameInfo.isMainFrame,
              message.frameInfo.request.url?.scheme?.lowercased() == "mcp"
        else {
            replyHandler(nil, "Forbidden")
            return
        }
        guard let body = message.body as? [String: Any],
              let action = body["action"] as? String
        else {
            replyHandler(nil, "Invalid MCP bridge request.")
            return
        }

        let taskID = UUID()
        let task = Task { @MainActor [weak self] in
            defer { self?.activeTasks.removeValue(forKey: taskID) }
            guard let self else {
                replyHandler(nil, "Tab closed.")
                return
            }
            do {
                let result = try await self.handle(action: action, body: body)
                replyHandler(result, nil)
            } catch is CancellationError {
                replyHandler(nil, "Cancelled.")
            } catch let failure as FXPreview.Failure where !failure.attempts.isEmpty {
                var payload: [String: Any] = [
                    "__bridgeError": true,
                    "error": failure.message,
                    "attempts": Self.encodeAttempts(failure.attempts),
                ]
                if let title = failure.title { payload["errorTitle"] = title }
                replyHandler(payload, nil)
            } catch {
                replyHandler(nil, error.localizedDescription)
            }
        }
        activeTasks[taskID] = task
    }

    private func handle(action: String, body: [String: Any]) async throws -> Any {
        let folder = tabs?.mcpFolderProvider?()
        let pages = tabs?.mcpPagesProvider?() ?? []

        switch action {
        case "init":
            let previews = FXPreview.Server.previews(pages).map { Self.encodeServer($0) }
            return [
                "url": ownerBrowser?.url?.absoluteString ?? MCPURL.serversURL.absoluteString,
                "hasFolder": folder != nil,
                "previews": previews,
            ] as [String: Any]

        case "list":
            let servers = try await FXPreview(folder: folder).servers()
            return servers.map { Self.encodeServer($0) }

        case "models":
            let catalog = try await FXPreview(folder: folder).models()
            var dict: [String: Any] = [
                "models": catalog.models.map { m in
                    ["id": m.id, "name": m.name, "efforts": m.efforts] as [String: Any]
                },
            ]
            if let defaultModel = catalog.defaultModel { dict["defaultModel"] = defaultModel }
            if let defaultEffort = catalog.defaultEffort { dict["defaultEffort"] = defaultEffort }
            return dict

        case "inspect":
            let server = (body["server"] as? String) ?? ""
            let candidates = (body["candidates"] as? [String]) ?? []
            let authID = body["authId"] as? String
            let stored = authID.flatMap { authStore[$0] }
            let fx = FXPreview(folder: folder)

            func inspectWithPersistedOAuth(
                _ initial: MCPOAuthSession,
                existingAuthID: String?
            ) async throws -> (inspection: FXPreview.Inspection, authID: String, label: String)? {
                guard let endpointURL = URL(string: initial.endpoint) else { return nil }
                let protectionCookies = await MCPBrowser.deploymentProtectionCookies(for: endpointURL)
                let protectionHeaders = await MCPBrowser.deploymentProtectionHeaders(for: endpointURL)
                var active = initial
                var refreshed = false
                if active.isExpiringSoon, active.refreshToken != nil,
                   let nextTokens = await MCPOAuthFlow.refresh(active, publicURL: endpointURL, cookies: protectionCookies) {
                    active = MCPOAuthSessionStore.shared.save(
                        endpoint: active.endpoint, tokens: nextTokens, label: active.label
                    )
                    refreshed = true
                }
                var res = try await fx.inspect(
                    active.endpoint, auth: .bearer(active.accessToken), extraHeaders: protectionHeaders
                )
                if res.needsLogin, !refreshed, active.refreshToken != nil,
                   let nextTokens = await MCPOAuthFlow.refresh(active, publicURL: endpointURL, cookies: protectionCookies) {
                    active = MCPOAuthSessionStore.shared.save(
                        endpoint: active.endpoint, tokens: nextTokens, label: active.label
                    )
                    res = try await fx.inspect(
                        active.endpoint, auth: .bearer(active.accessToken), extraHeaders: protectionHeaders
                    )
                }
                if res.needsLogin {
                    MCPOAuthSessionStore.shared.remove(endpoint: active.endpoint)
                    if let existingAuthID { authStore.removeValue(forKey: existingAuthID) }
                    return nil
                }
                let finalEndpoint = res.endpoint ?? active.endpoint
                let resolvedID = existingAuthID ?? UUID().uuidString
                authStore[resolvedID] = StoredAuth(
                    endpoint: finalEndpoint,
                    auth: .bearer(active.accessToken),
                    label: active.label,
                    oauthEndpoint: active.endpoint
                )
                return (res, resolvedID, active.label)
            }

            if let stored, let oauthEndpoint = stored.oauthEndpoint,
               let persisted = MCPOAuthSessionStore.shared.session(forEndpoint: oauthEndpoint),
               MCPOAuthSessionStore.normalizeEndpoint(stored.endpoint) == MCPOAuthSessionStore.normalizeEndpoint(server) || server.isEmpty {
                if let ok = try await inspectWithPersistedOAuth(persisted, existingAuthID: authID) {
                    return Self.encodeInspection(ok.inspection, authID: ok.authID, authLabel: ok.label)
                }
                let fallback = try await fx.inspect(server, auth: nil)
                return Self.encodeInspection(fallback, authID: nil, authLabel: nil)
            }

            let auth = (stored != nil && (stored?.endpoint == server || server.isEmpty)) ? stored?.auth : nil
            if auth == nil {
                if candidates.count > 1 {
                    for candidate in candidates {
                        guard let candidateURL = URL(string: candidate),
                              let remembered = MCPOAuthSessionStore.shared.find(for: candidateURL)
                        else { continue }
                        if let ok = try? await inspectWithPersistedOAuth(remembered, existingAuthID: nil) {
                            return Self.encodeInspection(ok.inspection, authID: ok.authID, authLabel: ok.label)
                        }
                    }
                } else if server.contains("://"), let serverURL = URL(string: server),
                          let remembered = MCPOAuthSessionStore.shared.find(for: serverURL) {
                    if let ok = try await inspectWithPersistedOAuth(remembered, existingAuthID: nil) {
                        return Self.encodeInspection(ok.inspection, authID: ok.authID, authLabel: ok.label)
                    }
                }
            }

            let inspectHeaders: [(name: String, value: String)] = if server.contains("://"), let url = URL(string: server) {
                await MCPBrowser.deploymentProtectionHeaders(for: url)
            } else {
                []
            }

            let result: FXPreview.Inspection
            if candidates.count > 1, auth == nil {
                let servers = candidates.compactMap { URL(string: $0).flatMap(FXPreview.Server.preview) }
                result = try await fx.findServer(in: servers)
            } else {
                result = try await fx.inspect(server, auth: auth, extraHeaders: inspectHeaders)
            }
            var oauthOverride: FXPreview.OAuthMetadata?
            var oauthAttempts: [FXPreview.OAuthProbeAttempt] = []
            if result.needsLogin, auth == nil, result.oauth == nil,
               let resolvedEndpoint = result.endpoint ?? (server.contains("://") ? server : nil),
               let endpointURL = URL(string: resolvedEndpoint) {
                let report = await detectPreviewOAuth(for: endpointURL)
                oauthOverride = report.metadata
                oauthAttempts = report.attempts
            }
            if result.needsLogin, let authID {
                authStore.removeValue(forKey: authID)
            }
            return Self.encodeInspection(
                result,
                authID: result.needsLogin ? nil : (auth != nil ? authID : nil),
                authLabel: result.needsLogin ? nil : (auth != nil ? stored?.label : nil),
                oauthOverride: oauthOverride,
                oauthAttempts: oauthAttempts
            )

        case "oauth_start":
            let server = (body["server"] as? String) ?? ""
            let isPreview = (body["isPreview"] as? Bool) ?? server.contains("://")
            if !isPreview {
                let session = try await FXPreview(folder: folder).startLogin(server)
                let flowID = UUID().uuidString
                let tab = tabs?.openTemporaryTab(session.authorizeURL)
                pendingFlows[flowID] = .fx(session: session, name: server, tab: tab)
                return ["flowId": flowID, "authorizeUrl": session.authorizeURL.absoluteString]
            }
            guard let endpoint = URL(string: server) else {
                throw MCPBridgeError("Invalid MCP endpoint URL.")
            }
            let clientID = (body["clientId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let scopes = (body["scopes"] as? [String])?.filter { !$0.isEmpty }
            let metadata: FXPreview.OAuthMetadata
            if let oauthDict = body["oauth"] as? [String: Any],
               let authEP = oauthDict["authorizationEndpoint"] as? String, !authEP.isEmpty,
               let tokenEP = oauthDict["tokenEndpoint"] as? String, !tokenEP.isEmpty {
                metadata = FXPreview.OAuthMetadata(
                    issuer: oauthDict["issuer"] as? String,
                    authorizationEndpoint: authEP,
                    tokenEndpoint: tokenEP,
                    registrationEndpoint: oauthDict["registrationEndpoint"] as? String,
                    resource: oauthDict["resource"] as? String,
                    scopes: (oauthDict["scopes"] as? [String]) ?? scopes ?? [],
                    source: (oauthDict["source"] as? String) ?? "Custom OAuth"
                )
            } else {
                let report = await detectPreviewOAuth(for: endpoint)
                if let detected = report.metadata {
                    metadata = detected
                } else {
                    return [
                        "needsClientId": true,
                        "message": report.failureMessage,
                        "attempts": Self.encodeAttempts(report.attempts),
                    ] as [String: Any]
                }
            }
            do {
                let protectionCookies = await MCPBrowser.deploymentProtectionCookies(for: endpoint)
                let flow = try await MCPOAuthFlow.start(
                    publicURL: endpoint,
                    metadata: metadata,
                    clientID: clientID?.isEmpty == false ? clientID : nil,
                    scopes: scopes?.isEmpty == false ? scopes : nil,
                    cookies: protectionCookies
                )
                let flowID = UUID().uuidString
                let tab = tabs?.openTemporaryTab(flow.authorizeURL)
                pendingFlows[flowID] = .preview(flow: flow, endpoint: server, tab: tab)
                return ["flowId": flowID, "authorizeUrl": flow.authorizeURL.absoluteString]
            } catch let missing as FXPreview.OAuthClientIDRequired {
                return [
                    "needsClientId": true,
                    "oauth": Self.encodeOAuth(missing.metadata),
                    "message": missing.localizedDescription,
                ] as [String: Any]
            }

        case "oauth_complete":
            guard let flowID = body["flowId"] as? String,
                  let pending = pendingFlows.removeValue(forKey: flowID)
            else {
                throw MCPBridgeError("OAuth sign-in session expired. Try again.")
            }
            defer {
                if let tab = pending.tab { tabs?.closeBrowser(tab) }
                if let ownerBrowser { tabs?.selectBrowser(ownerBrowser) }
            }
            switch pending {
            case .fx(let session, _, _):
                let result = try await session.waitForCompletion()
                return Self.encodeInspection(result, authID: nil, authLabel: result.needsLogin ? nil : "OAuth (fx)")
            case .preview(let flow, let endpoint, _):
                let tokenSet = try await flow.waitForTokenSet()
                let bearer = FXPreview.Auth.bearer(tokenSet.accessToken)
                let endpointURL = URL(string: endpoint)
                let protectionCookies = if let endpointURL {
                    await MCPBrowser.deploymentProtectionCookies(for: endpointURL)
                } else {
                    [HTTPCookie]()
                }
                let protectionHeaders = if let endpointURL {
                    await MCPBrowser.deploymentProtectionHeaders(for: endpointURL)
                } else {
                    [(name: String, value: String)]()
                }
                let result = try await FXPreview(folder: folder).inspect(
                    endpoint, auth: bearer, extraHeaders: protectionHeaders
                )
                if result.needsLogin {
                    let diagURL = (result.endpoint.flatMap(URL.init(string:))) ?? endpointURL
                    let diag = if let diagURL {
                        await MCPOAuthDiscovery.diagnoseAuthRejection(
                            publicURL: diagURL, auth: bearer, cookies: protectionCookies
                        )
                    } else {
                        (summary: "OAuth completed, but the MCP endpoint still returned HTTP 401.", attempts: [FXPreview.OAuthProbeAttempt]())
                    }
                    return Self.encodeInspection(
                        result, authID: nil, authLabel: nil,
                        oauthAttempts: diag.attempts, authError: diag.summary
                    )
                }
                let finalEndpoint = result.endpoint ?? endpoint
                let saved = MCPOAuthSessionStore.shared.save(endpoint: finalEndpoint, tokens: tokenSet, label: "OAuth")
                let authID = UUID().uuidString
                authStore[authID] = StoredAuth(
                    endpoint: finalEndpoint,
                    auth: bearer,
                    label: "OAuth",
                    oauthEndpoint: saved.endpoint
                )
                return Self.encodeInspection(result, authID: authID, authLabel: "OAuth")
            }

        case "auth":
            guard let endpoint = body["server"] as? String, !endpoint.isEmpty,
                  let method = body["method"] as? String
            else {
                throw MCPBridgeError("Invalid credential request.")
            }
            let candidate: FXPreview.Auth
            let label: String?
            if method == "bearer" {
                let token = (body["token"] as? String) ?? ""
                candidate = .bearer(token)
                label = "Bearer token"
            } else {
                let name = (body["headerName"] as? String) ?? ""
                let value = (body["headerValue"] as? String) ?? ""
                candidate = .header(name: name, value: value)
                label = nil
            }
            let validated = try candidate.validated()
            let endpointURL = URL(string: endpoint)
            let protectionCookies = if let endpointURL {
                await MCPBrowser.deploymentProtectionCookies(for: endpointURL)
            } else {
                [HTTPCookie]()
            }
            let protectionHeaders = if let endpointURL {
                await MCPBrowser.deploymentProtectionHeaders(for: endpointURL)
            } else {
                [(name: String, value: String)]()
            }
            let result = try await FXPreview(folder: folder).inspect(
                endpoint, auth: validated, extraHeaders: protectionHeaders
            )
            if result.needsLogin {
                let diagURL = (result.endpoint.flatMap(URL.init(string:))) ?? endpointURL
                let diag = if let diagURL {
                    await MCPOAuthDiscovery.diagnoseAuthRejection(
                        publicURL: diagURL, auth: validated, cookies: protectionCookies
                    )
                } else {
                    (summary: "The MCP server rejected those credentials (HTTP 401).", attempts: [FXPreview.OAuthProbeAttempt]())
                }
                return Self.encodeInspection(
                    result, authID: nil, authLabel: nil,
                    oauthAttempts: diag.attempts, authError: diag.summary
                )
            }
            let finalEndpoint = result.endpoint ?? endpoint
            let authID = UUID().uuidString
            let finalLabel = label ?? validated.label
            authStore[authID] = StoredAuth(
                endpoint: finalEndpoint, auth: validated, label: finalLabel, oauthEndpoint: nil
            )
            return Self.encodeInspection(result, authID: authID, authLabel: finalLabel)

        case "logout":
            if let authID = body["authId"] as? String {
                if let removed = authStore.removeValue(forKey: authID),
                   let oauthEndpoint = removed.oauthEndpoint {
                    MCPOAuthSessionStore.shared.remove(endpoint: oauthEndpoint)
                }
            }
            if let server = body["server"] as? String, !server.isEmpty {
                MCPOAuthSessionStore.shared.remove(endpoint: server)
            }
            return ["ok": true]

        case "browser_open":
            guard let server = body["server"] as? String,
                  let endpoint = URL(string: server),
                  let origin = URL(string: "/", relativeTo: endpoint)?.absoluteURL
            else {
                throw MCPBridgeError("Invalid preview site URL.")
            }
            if let existing = tabs?.findBrowser(matchingOrigin: origin) {
                browserSiteTab = existing
                tabs?.selectBrowser(existing)
            } else if let opened = tabs?.openTemporaryTab(origin) {
                browserSiteTab = opened
            }
            return ["ok": true]

        case "browser_inspect":
            guard let server = body["server"] as? String, let endpoint = URL(string: server) else {
                throw MCPBridgeError("Invalid preview endpoint URL.")
            }
            let siteTab = try resolveSiteTab(for: endpoint)
            let result = try await MCPBrowser.runInWebView(
                siteTab.browser.webView,
                currentURL: siteTab.browser.url,
                isLoading: siteTab.browser.isLoading,
                hasFailure: siteTab.browser.failure != nil,
                endpoint: endpoint,
                discover: endpoint.path == "/" || endpoint.path.isEmpty
            )
            return Self.encodeInspection(result, authID: nil, authLabel: "Browser session")

        case "browser_call":
            guard let server = body["server"] as? String, let endpoint = URL(string: server),
                  let tool = body["tool"] as? String,
                  let arguments = body["arguments"] as? String
            else {
                throw MCPBridgeError("Invalid browser tool call.")
            }
            let siteTab = try resolveSiteTab(for: endpoint)
            let answer = try await MCPBrowser.callInWebView(
                siteTab.browser.webView,
                currentURL: siteTab.browser.url,
                isLoading: siteTab.browser.isLoading,
                hasFailure: siteTab.browser.failure != nil,
                endpoint: endpoint,
                tool: tool,
                arguments: arguments
            )
            return Self.encodeAnswer(answer)

        case "ask":
            guard let server = body["server"] as? String, !server.isEmpty,
                  let prompt = body["prompt"] as? String
            else {
                throw MCPBridgeError("Enter a prompt to run with fx.")
            }
            let authID = body["authId"] as? String
            let stored = authID.flatMap { authStore[$0] }
            var auth = (stored != nil && MCPOAuthSessionStore.normalizeEndpoint(stored?.endpoint ?? "") == MCPOAuthSessionStore.normalizeEndpoint(server))
                ? stored?.auth
                : nil
            let oauthSession: MCPOAuthSession? = {
                if let oauthEP = stored?.oauthEndpoint {
                    return MCPOAuthSessionStore.shared.session(forEndpoint: oauthEP)
                }
                if auth == nil, server.contains("://"), let url = URL(string: server) {
                    return MCPOAuthSessionStore.shared.find(for: url)
                }
                return nil
            }()
            let askProtectionHeaders: [(name: String, value: String)] = if server.contains("://"), let url = URL(string: server) {
                await MCPBrowser.deploymentProtectionHeaders(for: url)
            } else {
                []
            }
            if let oauthSession {
                var active = oauthSession
                if active.isExpiringSoon, active.refreshToken != nil,
                   let endpointURL = URL(string: active.endpoint) {
                    let cookies = await MCPBrowser.deploymentProtectionCookies(for: endpointURL)
                    if let nextTokens = await MCPOAuthFlow.refresh(active, publicURL: endpointURL, cookies: cookies) {
                        active = MCPOAuthSessionStore.shared.save(
                            endpoint: active.endpoint, tokens: nextTokens, label: active.label
                        )
                        if let authID {
                            authStore[authID] = StoredAuth(
                                endpoint: server,
                                auth: .bearer(active.accessToken),
                                label: active.label,
                                oauthEndpoint: active.endpoint
                            )
                        }
                    }
                }
                auth = .bearer(active.accessToken)
            }
            let rawHistory = (body["history"] as? [[String: Any]]) ?? []
            let history = rawHistory.compactMap { item -> FXPreview.HistoryTurn? in
                guard let role = item["role"] as? String, let text = item["text"] as? String else { return nil }
                return FXPreview.HistoryTurn(role: role, text: text)
            }
            let streamID = body["streamId"] as? String
            let onEvent: (@Sendable (FXPreview.StreamEvent) -> Void)? = streamID.map { id in
                let callback: @Sendable (FXPreview.StreamEvent) -> Void = { [weak self] event in
                    Task { @MainActor [weak self] in
                        self?.emitStreamEvent(event, streamID: id)
                    }
                }
                return callback
            }
            let model = body["model"] as? String
            let effort = body["effort"] as? String
            let systemPrompt = body["systemPrompt"] as? String
            let disabledBuiltInTools = body["disabledBuiltInTools"] as? [String]
            let answer = try await FXPreview(folder: folder).ask(
                server, prompt: prompt, auth: auth, extraHeaders: askProtectionHeaders, history: history,
                model: model, effort: effort, systemPrompt: systemPrompt,
                disabledBuiltInTools: disabledBuiltInTools, onEvent: onEvent
            )
            return Self.encodeAnswer(answer)

        case "cancel":
            for task in activeTasks.values { task.cancel() }
            activeTasks.removeAll()
            for flow in pendingFlows.values {
                flow.cancel()
                if let tab = flow.tab { tabs?.closeBrowser(tab) }
            }
            pendingFlows.removeAll()
            if let ownerBrowser { tabs?.selectBrowser(ownerBrowser) }
            return ["ok": true]

        case "open_external":
            guard let raw = body["url"] as? String,
                  let url = URL(string: raw),
                  let scheme = url.scheme?.lowercased(),
                  scheme == "https" || scheme == "http"
            else {
                throw MCPBridgeError("Invalid external URL.")
            }
            NSWorkspace.shared.open(url)
            return ["ok": true]

        default:
            throw MCPBridgeError("Unknown MCP action: \(action)")
        }
    }

    /// Pings/warms up the preview site in a `WKWebView` (obtaining any Vercel Deployment Protection
    /// `_vercel_jwt` cookie via existing SSO cookies), runs browser-side OAuth discovery, and falls back
    /// to native discovery (seeded with Deployment Protection cookies) to capture exact redirect headers.
    private func detectPreviewOAuth(for endpoint: URL) async -> FXPreview.OAuthDiscoveryReport {
        var combinedAttempts: [FXPreview.OAuthProbeAttempt] = []
        if let origin = URL(string: "/", relativeTo: endpoint)?.absoluteURL {
            let siteTab: PreviewBrowser? = {
                if let site = browserSiteTab, tabs?.browsers.contains(where: { $0 === site }) == true {
                    return site
                }
                return tabs?.findBrowser(matchingOrigin: origin)
            }()
            if let siteTab {
                await MCPBrowser.warmUpPreview(in: siteTab.webView, origin: origin) {
                    siteTab.start()
                }
                do {
                    let browserReport = try await MCPBrowser.detectOAuthInWebView(
                        siteTab.webView,
                        currentURL: siteTab.url,
                        isLoading: siteTab.isLoading,
                        hasFailure: siteTab.failure != nil,
                        endpoint: endpoint
                    )
                    combinedAttempts.append(contentsOf: browserReport.attempts)
                    if let metadata = browserReport.metadata {
                        return FXPreview.OAuthDiscoveryReport(metadata: metadata, attempts: combinedAttempts)
                    }
                } catch {
                    combinedAttempts.append(FXPreview.OAuthProbeAttempt(
                        step: "probe", method: "GET", url: endpoint.absoluteString, source: "browser",
                        outcome: "error", detail: error.localizedDescription
                    ))
                }
            } else {
                let config = WKWebViewConfiguration()
                config.websiteDataStore = .default()
                let probeWebView = WKWebView(frame: .zero, configuration: config)
                await MCPBrowser.warmUpPreview(in: probeWebView, origin: origin) {
                    probeWebView.load(URLRequest(url: origin))
                }
                do {
                    let browserReport = try await MCPBrowser.detectOAuthInWebView(
                        probeWebView,
                        currentURL: origin,
                        isLoading: probeWebView.isLoading,
                        hasFailure: false,
                        endpoint: endpoint
                    )
                    combinedAttempts.append(contentsOf: browserReport.attempts)
                    if let metadata = browserReport.metadata {
                        return FXPreview.OAuthDiscoveryReport(metadata: metadata, attempts: combinedAttempts)
                    }
                } catch {
                    combinedAttempts.append(FXPreview.OAuthProbeAttempt(
                        step: "probe", method: "GET", url: endpoint.absoluteString, source: "browser",
                        outcome: "error", detail: error.localizedDescription
                    ))
                }
            }
        }
        let protectionCookies = await MCPBrowser.deploymentProtectionCookies(for: endpoint)
        let nativeReport = await FXPreview.detectOAuthReport(for: endpoint, cookies: protectionCookies)
        combinedAttempts.append(contentsOf: nativeReport.attempts)
        return FXPreview.OAuthDiscoveryReport(metadata: nativeReport.metadata, attempts: combinedAttempts)
    }

    private func resolveSiteTab(for endpoint: URL) throws -> (browser: PreviewBrowser, origin: URL) {
        guard let origin = URL(string: "/", relativeTo: endpoint)?.absoluteURL else {
            throw MCPBridgeError("Invalid preview endpoint URL.")
        }
        if let site = browserSiteTab, tabs?.browsers.contains(where: { $0 === site }) == true {
            return (site, origin)
        }
        if let existing = tabs?.findBrowser(matchingOrigin: origin) {
            browserSiteTab = existing
            return (existing, origin)
        }
        throw MCPBridgeError("Open the preview site tab and sign in first, then click Reconnect.")
    }

    private struct MCPBridgeError: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    private static func encodeServer(_ server: FXPreview.Server) -> [String: Any] {
        [
            "name": server.name,
            "source": server.source,
            "transport": server.transport,
            "status": server.status,
            "preview": server.isPreview,
        ]
    }

    private static func encodeOAuth(_ oauth: FXPreview.OAuthMetadata) -> [String: Any] {
        var dict: [String: Any] = [
            "authorizationEndpoint": oauth.authorizationEndpoint,
            "tokenEndpoint": oauth.tokenEndpoint,
            "scopes": oauth.scopes,
            "source": oauth.source,
        ]
        if let issuer = oauth.issuer { dict["issuer"] = issuer }
        if let reg = oauth.registrationEndpoint { dict["registrationEndpoint"] = reg }
        if let resource = oauth.resource { dict["resource"] = resource }
        return dict
    }

    private static func encodeAttempts(_ attempts: [FXPreview.OAuthProbeAttempt]) -> [[String: Any]] {
        attempts.map { attempt in
            var dict: [String: Any] = [
                "step": attempt.step,
                "method": attempt.method,
                "url": attempt.url,
                "source": attempt.source,
                "outcome": attempt.outcome,
                "detail": attempt.detail,
            ]
            if let status = attempt.status { dict["status"] = status }
            if let location = attempt.location { dict["location"] = location }
            return dict
        }
    }

    private static func encodeInspection(
        _ inspection: FXPreview.Inspection,
        authID: String?,
        authLabel: String?,
        oauthOverride: FXPreview.OAuthMetadata? = nil,
        oauthAttempts: [FXPreview.OAuthProbeAttempt] = [],
        authError: String? = nil
    ) -> [String: Any] {
        var dict: [String: Any] = [
            "tools": inspection.tools.map { tool -> [String: Any] in
                var item: [String: Any] = [
                    "name": tool.name,
                    "description": tool.description ?? "",
                ]
                if let title = tool.title, !title.isEmpty { item["title"] = title }
                if let schema = tool.schema { item["schema"] = schema }
                if let outputSchema = tool.outputSchema { item["outputSchema"] = outputSchema }
                if let ann = tool.annotations {
                    var annDict: [String: Any] = [:]
                    if let t = ann.title, !t.isEmpty { annDict["title"] = t }
                    if let v = ann.readOnlyHint { annDict["readOnlyHint"] = v }
                    if let v = ann.destructiveHint { annDict["destructiveHint"] = v }
                    if let v = ann.idempotentHint { annDict["idempotentHint"] = v }
                    if let v = ann.openWorldHint { annDict["openWorldHint"] = v }
                    if !annDict.isEmpty { item["annotations"] = annDict }
                }
                return item
            },
        ]
        if let endpoint = inspection.endpoint { dict["endpoint"] = endpoint }
        if let version = inspection.version { dict["version"] = version }
        if inspection.needsLogin {
            dict["signIn"] = inspection.endpoint != nil ? "browser" : "fx"
        }
        if inspection.usesBrowser { dict["browser"] = true }
        if let oauth = oauthOverride ?? inspection.oauth { dict["oauth"] = encodeOAuth(oauth) }
        if !oauthAttempts.isEmpty { dict["oauthAttempts"] = encodeAttempts(oauthAttempts) }
        if let authError, !authError.isEmpty { dict["authError"] = authError }
        if let authID { dict["authId"] = authID }
        if let authLabel { dict["authLabel"] = authLabel }
        return dict
    }

    private func emitStreamEvent(_ event: FXPreview.StreamEvent, streamID: String) {
        guard let webView = ownerBrowser?.webView,
              webView.url?.scheme?.lowercased() == "mcp"
        else { return }
        var payload: [String: Any] = ["streamId": streamID]
        switch event {
        case .textDelta(let text):
            payload["type"] = "text_delta"
            payload["text"] = text
        case .thinkingDelta(let text):
            payload["type"] = "thinking_delta"
            payload["text"] = text
        case .status(let text):
            payload["type"] = "status"
            payload["text"] = text
        case .toolCall(let call):
            payload["type"] = "tool_call"
            payload["call"] = Self.encodeCall(call)
        case .debugEvent(let ev):
            payload["type"] = "event"
            payload["event"] = Self.encodeDebugEvent(ev)
        }
        webView.callAsyncJavaScript(
            "window.__reviewNinjaMcpEvent && window.__reviewNinjaMcpEvent(event)",
            arguments: ["event": payload],
            in: nil,
            in: .page
        ) { _ in }
    }

    private static func encodeCall(_ call: FXPreview.Answer.Call) -> [String: Any] {
        var item: [String: Any] = ["name": call.name, "status": call.status]
        if let id = call.id { item["id"] = id }
        if let kind = call.kind { item["kind"] = kind }
        if let server = call.server { item["server"] = server }
        if let tool = call.tool { item["tool"] = tool }
        if let input = call.input { item["input"] = input }
        if let output = call.output { item["output"] = output }
        if let outputItems = call.outputItems, !outputItems.isEmpty {
            item["outputItems"] = outputItems.map { out -> [String: Any] in
                var d: [String: Any] = ["type": out.type, "text": out.text]
                if let mime = out.mimeType { d["mimeType"] = mime }
                if let uri = out.uri { d["uri"] = uri }
                return d
            }
        }
        if let truncated = call.outputTruncated, truncated { item["outputTruncated"] = true }
        if let error = call.error { item["error"] = error }
        if let durationMs = call.durationMs { item["durationMs"] = durationMs }
        return item
    }

    private static func encodeDebugEvent(_ ev: FXPreview.Answer.DebugEvent) -> [String: Any] {
        var item: [String: Any] = [
            "offsetMs": ev.offsetMs,
            "direction": ev.direction,
            "type": ev.type,
            "summary": ev.summary,
        ]
        if let payload = ev.payload { item["payload"] = payload }
        return item
    }

    private static func encodeAnswer(_ answer: FXPreview.Answer) -> [String: Any] {
        var dict: [String: Any] = [
            "text": answer.text,
            "calls": answer.calls.map { Self.encodeCall($0) },
            "events": answer.debugEvents.map { Self.encodeDebugEvent($0) },
        ]
        if let thinking = answer.thinking { dict["thinking"] = thinking }
        if let stopReason = answer.stopReason { dict["stopReason"] = stopReason }
        if let durationMs = answer.durationMs { dict["durationMs"] = durationMs }
        if let model = answer.model { dict["model"] = model }
        if let systemPrompt = answer.systemPrompt { dict["systemPrompt"] = systemPrompt }
        if let usage = answer.usage {
            var u: [String: Any] = [:]
            if let v = usage.inputTokens { u["inputTokens"] = v }
            if let v = usage.outputTokens { u["outputTokens"] = v }
            if let v = usage.cacheReadTokens { u["cacheReadTokens"] = v }
            if let v = usage.cacheWriteTokens { u["cacheWriteTokens"] = v }
            if !u.isEmpty { dict["usage"] = u }
        }
        return dict
    }
}
