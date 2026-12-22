import Foundation

extension FXPreview.Server {
    public var isPreview: Bool { name.contains("://") }

    /// Ignore unrelated navigation, credentials, search parameters and fragments.
    public static func preview(_ url: URL) -> Self? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
            let host = parts.host?.lowercased(), let scheme = parts.scheme?.lowercased(),
            scheme == "https" || scheme == "http", parts.user == nil, parts.password == nil
        else { return nil }
        let local = host.wholeMatch(of: /([a-z0-9-]+\.)+(localhost|local)/) != nil
        let deployment = scheme == "https" && (parts.port == nil || parts.port == 443)
            && host.wholeMatch(of: /[a-z0-9-]+\.vercel\.app/) != nil
        guard local || deployment else { return nil }
        parts.host = host
        parts.scheme = scheme
        if parts.port == (scheme == "https" ? 443 : 80) { parts.port = nil }
        parts.query = nil
        parts.fragment = nil
        if parts.percentEncodedPath.lowercased().wholeMatch(of: #/(?:/[a-z0-9_-]+)*/mcp/?/#) == nil {
            parts.path = "/"
        }
        guard let name = parts.string else { return nil }
        return Self(name: name, source: local ? "Portless" : "Deployment", transport: "http", status: "not_started")
    }

    private var rank: Int {
        let priority = URL(string: name)?.path != "/" ? 0 : name.contains(/mcp[.-]/) ? 2 : 4
        return priority + (source == "Portless" ? 0 : 1)
    }

    /// Explicit links replace the guessed paths for their origin.
    public static func previews(_ pages: [PreviewPage]) -> [Self] {
        var targets: [Self] = []
        for page in pages where page.deploymentReady != false {
            guard let target = preview(page.url), !targets.contains(where: { $0.name == target.name }),
                let root = URL(string: "/", relativeTo: page.url)?.absoluteURL, let base = preview(root)
            else { continue }
            if target.name == base.name {
                if targets.contains(where: { $0.name.hasPrefix(base.name) }) { continue }
            } else {
                targets.removeAll { $0.name == base.name }
            }
            targets.append(target)
        }
        return targets.sorted { $0.rank < $1.rank }
    }

    public static func browserTarget(_ url: URL?, pages: [PreviewPage]) -> Self? {
        guard let url, let target = preview(url) else { return nil }
        guard URL(string: target.name)?.path == "/" else { return target }
        return previews(pages).first { $0.name.hasPrefix(target.name) } ?? target
    }
}

extension FXPreview {
    /// Only search the preview URLs supplied by this branch. Try one host at a time
    /// and stop at the first successful handshake, without starting configured servers.
    public func findServer(in candidates: [Server]) async throws -> Inspection {
        let previews = candidates.filter(\.isPreview)
        var challenge: Inspection?
        var attempts: [OAuthProbeAttempt] = []
        for preview in previews {
            try Task.checkCancellation()
            do {
                let inspection = try await inspect(preview.name)
                if !inspection.needsLogin { return inspection }
                if challenge == nil { challenge = inspection }
            } catch let failure as Failure {
                if !failure.attempts.isEmpty {
                    attempts.append(contentsOf: failure.attempts)
                } else {
                    attempts.append(OAuthProbeAttempt(
                        step: "fx", method: "MCP", url: preview.name, source: "fx",
                        outcome: "error", detail: failure.message
                    ))
                }
            } catch {
                attempts.append(OAuthProbeAttempt(
                    step: "fx", method: "MCP", url: preview.name, source: "fx",
                    outcome: "error", detail: error.localizedDescription
                ))
            }
        }
        try Task.checkCancellation()
        if let challenge { return challenge }
        throw Failure(
            "No MCP server answered on \(previews.count) previews. Select a preview to inspect it individually.",
            title: "No MCP server answered",
            attempts: attempts
        )
    }

    /// Match the current Portless registration, not a cached port that may have been reassigned.
    static func transport(_ url: URL, routes: () -> [PortlessSession] = { PortlessStore.activeSessions() }) throws -> URL {
        guard let server = Server.preview(url), server.name == url.absoluteString else {
            throw Failure("Invalid preview endpoint.")
        }
        if server.source == "Deployment" { return url }
        guard let route = routes().first(where: {
            $0.url.host == url.host && $0.url.scheme == url.scheme && $0.url.port == url.port
        }), (1...65535).contains(route.port),
            let endpoint = URL(string: "http://127.0.0.1:\(route.port)" + url.path(percentEncoded: true))
        else { throw Failure("This Portless route is no longer running. Refresh the preview.") }
        return endpoint
    }

    public static func detectOAuth(
        for url: URL,
        routes: () -> [PortlessSession] = { PortlessStore.activeSessions() }
    ) async -> OAuthMetadata? {
        await detectOAuthReport(for: url, routes: routes).metadata
    }

    public static func detectOAuthReport(
        for url: URL,
        routes: () -> [PortlessSession] = { PortlessStore.activeSessions() },
        cookies: [HTTPCookie] = []
    ) async -> OAuthDiscoveryReport {
        guard let transport = try? Self.transport(url, routes: routes) else {
            return OAuthDiscoveryReport(metadata: nil, attempts: [
                OAuthProbeAttempt(
                    step: "probe", method: "GET", url: url.absoluteString, source: "native",
                    outcome: "error", detail: "Could not resolve preview transport URL"
                )
            ])
        }
        return await MCPOAuthDiscovery.detectReport(publicURL: url, transportURL: transport, cookies: cookies)
    }

    func discover(
        _ url: URL,
        auth: Auth? = nil,
        extraHeaders: [(name: String, value: String)] = []
    ) async throws -> Inspection {
        let transport = try Self.transport(url)
        let paths = url.path == "/" ? ["/mcp", "/api/mcp", "/"] : [url.path(percentEncoded: true)]
        enum PathOutcome: Sendable {
            case ready(Inspection)
            case failed(path: String, detail: String)
        }
        var fxErrors: [String: String] = [:]
        let found: Inspection? = await withTaskGroup(of: PathOutcome.self) { group in
            for path in paths {
                group.addTask {
                    guard let endpoint = URL(string: path, relativeTo: transport)?.absoluteURL else {
                        return .failed(path: path, detail: "Invalid transport URL for \(path)")
                    }
                    do {
                        var result = try await inspectEndpoint(endpoint, auth: auth, extraHeaders: extraHeaders)
                        result.endpoint = URL(string: path, relativeTo: url)?.absoluteString
                        return .ready(result)
                    } catch {
                        return .failed(path: path, detail: error.localizedDescription)
                    }
                }
            }
            var protectedPaths: [String: Inspection] = [:]
            for await outcome in group {
                switch outcome {
                case .ready(let result):
                    if result.needsLogin, let endpoint = result.endpoint, let path = URL(string: endpoint)?.path(percentEncoded: true) {
                        protectedPaths[path] = result
                        continue
                    }
                    group.cancelAll()
                    return result
                case .failed(let path, let detail):
                    fxErrors[path] = detail
                }
            }
            return paths.compactMap { protectedPaths[$0] }.first
        }
        try Task.checkCancellation()
        guard var resolved = found else {
            var diagnosticAttempts: [OAuthProbeAttempt] = []
            var firstProbeSummary: String?
            for path in paths {
                let publicEndpoint = URL(string: path, relativeTo: url)?.absoluteURL ?? url
                let transportEndpoint = URL(string: path, relativeTo: transport)?.absoluteURL ?? transport
                if let fxDetail = fxErrors[path], !fxDetail.isEmpty {
                    diagnosticAttempts.append(OAuthProbeAttempt(
                        step: "fx",
                        method: "MCP",
                        url: publicEndpoint.absoluteString,
                        source: "fx",
                        outcome: "error",
                        detail: fxDetail
                    ))
                }
                let probe = await MCPOAuthDiscovery.diagnoseHandshakeFailure(
                    publicURL: publicEndpoint,
                    transportURL: transportEndpoint,
                    auth: auth,
                    extraHeaders: extraHeaders
                )
                diagnosticAttempts.append(probe.attempt)
                if firstProbeSummary == nil { firstProbeSummary = probe.summary }
            }
            let base = "No MCP handshake from \(url.host ?? "") at \(paths.joined(separator: ", "))."
            let summary = if let firstProbeSummary, !firstProbeSummary.isEmpty {
                "\(base) \(firstProbeSummary)"
            } else {
                "\(base) Check the server, deployment access and route."
            }
            throw Failure(summary, title: "MCP handshake failed", attempts: diagnosticAttempts)
        }
        if resolved.needsLogin, auth == nil,
           let address = resolved.endpoint, let publicEndpoint = URL(string: address),
           let transportEndpoint = URL(string: publicEndpoint.path(percentEncoded: true), relativeTo: transport)?.absoluteURL {
            resolved.oauth = await detectOAuthHandler(publicEndpoint, transportEndpoint)
        } else if !resolved.needsLogin, !resolved.tools.isEmpty,
                  let address = resolved.endpoint, let publicEndpoint = URL(string: address),
                  let transportEndpoint = URL(string: publicEndpoint.path(percentEncoded: true), relativeTo: transport)?.absoluteURL {
            let enriched = await MCPOAuthDiscovery.fetchToolDetails(
                transportURL: transportEndpoint,
                auth: auth,
                extraHeaders: extraHeaders
            )
            if !enriched.isEmpty {
                resolved.tools = resolved.tools.map { tool in
                    guard let rich = enriched[tool.name] else { return tool }
                    return Inspection.Tool(
                        name: tool.name,
                        title: tool.title ?? rich.title,
                        description: (tool.description?.isEmpty == false ? tool.description : nil) ?? rich.description,
                        schema: tool.schema ?? rich.schema,
                        outputSchema: tool.outputSchema ?? rich.outputSchema,
                        annotations: tool.annotations ?? rich.annotations
                    )
                }
            }
        }
        return resolved
    }
}
