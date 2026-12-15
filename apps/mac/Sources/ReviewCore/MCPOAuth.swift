import CryptoKit
import Foundation
import Network
import Security

extension FXPreview {
    public enum Auth: Equatable, Sendable {
        case bearer(String)
        case header(name: String, value: String)

        public var label: String {
            switch self {
            case .bearer: "Bearer token"
            case .header(let name, _): name
            }
        }

        public func validated() throws -> Auth {
            switch self {
            case .bearer(let raw):
                let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !token.isEmpty, !token.contains(where: { $0 == "\r" || $0 == "\n" }) else {
                    throw Failure("Enter a valid Bearer token.")
                }
                return .bearer(token)
            case .header(let rawName, let rawValue):
                let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
                let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
                guard name.wholeMatch(of: /[!#$%&'*+\-.^_`|~0-9A-Za-z]+/) != nil else {
                    throw Failure("Enter a valid HTTP header name.")
                }
                guard !value.isEmpty, !value.contains(where: { $0 == "\r" || $0 == "\n" }) else {
                    throw Failure("Enter a valid header value.")
                }
                if name.lowercased() == "authorization" {
                    let prefix = "bearer "
                    if value.lowercased().hasPrefix(prefix) {
                        return try Auth.bearer(String(value.dropFirst(prefix.count))).validated()
                    }
                    throw Failure("fx only supports Bearer tokens in the Authorization header. Use Bearer token or another header name such as X-API-Key.")
                }
                return .header(name: name, value: value)
            }
        }

        var acpHeaders: [[String: String]] {
            switch self {
            case .bearer(let token):
                [["name": "Authorization", "value": "Bearer \(token)"]]
            case .header(let name, let value):
                [["name": name, "value": value]]
            }
        }
    }

    public struct OAuthMetadata: Codable, Equatable, Sendable {
        public let issuer: String?
        public let authorizationEndpoint: String
        public let tokenEndpoint: String
        public let registrationEndpoint: String?
        public let resource: String?
        public let scopes: [String]
        public let source: String

        public init(
            issuer: String? = nil,
            authorizationEndpoint: String,
            tokenEndpoint: String,
            registrationEndpoint: String? = nil,
            resource: String? = nil,
            scopes: [String] = [],
            source: String
        ) {
            self.issuer = issuer
            self.authorizationEndpoint = authorizationEndpoint
            self.tokenEndpoint = tokenEndpoint
            self.registrationEndpoint = registrationEndpoint
            self.resource = resource
            self.scopes = scopes
            self.source = source
        }
    }

    public struct OAuthClientIDRequired: LocalizedError, Sendable {
        public let metadata: OAuthMetadata
        public var errorDescription: String? {
            "This OAuth server does not advertise dynamic client registration. Enter a Client ID to continue."
        }
    }
}

public struct MCPOAuthTokenSet: Codable, Equatable, Sendable {
    public let accessToken: String
    public let refreshToken: String?
    public let expiresAt: Double?
    public let tokenEndpoint: String
    public let clientId: String
    public let clientSecret: String?
    public let resource: String?

    public init(
        accessToken: String,
        refreshToken: String? = nil,
        expiresAt: Double? = nil,
        tokenEndpoint: String,
        clientId: String,
        clientSecret: String? = nil,
        resource: String? = nil
    ) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.tokenEndpoint = tokenEndpoint
        self.clientId = clientId
        self.clientSecret = clientSecret
        self.resource = resource
    }
}

public struct MCPOAuthSession: Codable, Equatable, Sendable {
    public let endpoint: String
    public let accessToken: String
    public let refreshToken: String?
    public let expiresAt: Double?
    public let tokenEndpoint: String
    public let clientId: String
    public let clientSecret: String?
    public let resource: String?
    public let label: String
    public let updatedAt: Double

    public init(
        endpoint: String,
        accessToken: String,
        refreshToken: String? = nil,
        expiresAt: Double? = nil,
        tokenEndpoint: String,
        clientId: String,
        clientSecret: String? = nil,
        resource: String? = nil,
        label: String = "OAuth",
        updatedAt: Double = Date().timeIntervalSince1970 * 1000
    ) {
        self.endpoint = endpoint
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.tokenEndpoint = tokenEndpoint
        self.clientId = clientId
        self.clientSecret = clientSecret
        self.resource = resource
        self.label = label
        self.updatedAt = updatedAt
    }

    public var isExpiringSoon: Bool {
        guard let expiresAt else { return false }
        return expiresAt <= (Date().timeIntervalSince1970 * 1000) + 60_000
    }
}

/// Persists MCP OAuth sessions in `~/.review-ninja/mcp-oauth.json` (mode `0600`),
/// shared seamlessly between Review Ninja Mac and Web across tabs and app restarts.
public final class MCPOAuthSessionStore: @unchecked Sendable {
    public static let shared = MCPOAuthSessionStore()

    private struct StoreFile: Codable {
        let version: Int
        let sessions: [String: MCPOAuthSession]
    }

    private let lock = NSLock()
    private let explicitFileURL: URL?

    public init(fileURL: URL? = nil) {
        self.explicitFileURL = fileURL
    }

    private var fileURL: URL {
        if let explicitFileURL { return explicitFileURL }
        if let override = ProcessInfo.processInfo.environment["REVIEW_NINJA_MCP_OAUTH_PATH"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty {
            return URL(fileURLWithPath: override)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".review-ninja", isDirectory: true)
            .appendingPathComponent("mcp-oauth.json")
    }

    public static func normalizeEndpoint(_ raw: String) -> String {
        guard let url = URL(string: raw),
              let origin = MCPOAuthDiscovery.origin(of: url)
        else { return raw.trimmingCharacters(in: .whitespacesAndNewlines) }
        var path = url.path(percentEncoded: true)
        if path.isEmpty { path = "/" }
        if path != "/" {
            while path.hasSuffix("/") { path.removeLast() }
            if path.isEmpty { path = "/" }
        }
        return "\(origin)\(path)"
    }

    @discardableResult
    public func save(endpoint: String, tokens: MCPOAuthTokenSet, label: String = "OAuth") -> MCPOAuthSession {
        let key = Self.normalizeEndpoint(endpoint)
        let session = MCPOAuthSession(
            endpoint: key,
            accessToken: tokens.accessToken,
            refreshToken: tokens.refreshToken,
            expiresAt: tokens.expiresAt,
            tokenEndpoint: tokens.tokenEndpoint,
            clientId: tokens.clientId,
            clientSecret: tokens.clientSecret,
            resource: tokens.resource,
            label: label,
            updatedAt: Date().timeIntervalSince1970 * 1000
        )
        lock.lock()
        defer { lock.unlock() }
        var sessions = readUnlocked()
        sessions[key] = session
        writeUnlocked(sessions)
        return session
    }

    public func session(forEndpoint endpoint: String) -> MCPOAuthSession? {
        let key = Self.normalizeEndpoint(endpoint)
        lock.lock()
        defer { lock.unlock() }
        return readUnlocked()[key]
    }

    public func find(for url: URL) -> MCPOAuthSession? {
        lock.lock()
        let sessions = readUnlocked()
        lock.unlock()

        let exactKey = Self.normalizeEndpoint(url.absoluteString)
        if let hit = sessions[exactKey] { return hit }
        if (url.path.isEmpty || url.path == "/"), let origin = MCPOAuthDiscovery.origin(of: url) {
            for candidate in ["/mcp", "/api/mcp", "/"] {
                let key = Self.normalizeEndpoint("\(origin)\(candidate)")
                if let hit = sessions[key] { return hit }
            }
        }
        return nil
    }

    public func remove(endpoint: String) {
        let key = Self.normalizeEndpoint(endpoint)
        lock.lock()
        defer { lock.unlock() }
        var sessions = readUnlocked()
        guard sessions.removeValue(forKey: key) != nil else { return }
        writeUnlocked(sessions)
    }

    private func readUnlocked() -> [String: MCPOAuthSession] {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode(StoreFile.self, from: data)
        else { return [:] }
        var out: [String: MCPOAuthSession] = [:]
        for (_, session) in decoded.sessions {
            guard !session.endpoint.isEmpty, !session.accessToken.isEmpty,
                  !session.tokenEndpoint.isEmpty, !session.clientId.isEmpty
            else { continue }
            out[Self.normalizeEndpoint(session.endpoint)] = session
        }
        return out
    }

    private func writeUnlocked(_ sessions: [String: MCPOAuthSession]) {
        let target = fileURL
        let dir = target.deletingLastPathComponent()
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(StoreFile(version: 1, sessions: sessions))
            let tmp = dir.appendingPathComponent(".\(target.lastPathComponent).\(UUID().uuidString).tmp")
            try data.write(to: tmp, options: .atomic)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tmp.path)
            _ = try fm.replaceItemAt(target, withItemAt: tmp)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
        } catch {
            // Non-fatal: in-memory session remains active.
        }
    }
}

private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }
}

/// Autodetects standard and common MCP OAuth endpoints (RFC 9728, RFC 8414, OIDC, and direct fallback).
public enum MCPOAuthDiscovery {
    private static let noRedirect = NoRedirectDelegate()
    private static let maxBodyBytes = 64 * 1024

    static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 2.5
        config.timeoutIntervalForResource = 4.0
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        return URLSession(configuration: config, delegate: noRedirect, delegateQueue: nil)
    }

    public static func isSafeOAuthURL(_ url: URL, allowLoopback: Bool) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased(),
              url.user == nil, url.password == nil, url.fragment == nil
        else { return false }
        let isLoopbackHost = host == "127.0.0.1" || host == "localhost" || host == "::1"
            || host.wholeMatch(of: /([a-z0-9-]+\.)+localhost/) != nil
        if scheme == "https" {
            if !allowLoopback && (isLoopbackHost || isPrivateHost(host)) { return false }
            return !isLinkLocal(host)
        }
        if scheme == "http" && allowLoopback && isLoopbackHost {
            return true
        }
        return false
    }

    private static func isLinkLocal(_ host: String) -> Bool {
        host.hasPrefix("169.254.") || host.hasPrefix("fe80:")
    }

    private static func isPrivateHost(_ host: String) -> Bool {
        if isLinkLocal(host) || host == "0.0.0.0" || host.hasSuffix(".local") { return true }
        if host.hasPrefix("10.") || host.hasPrefix("192.168.") || host.hasPrefix("127.") { return true }
        if host.hasPrefix("172.") {
            let parts = host.split(separator: ".")
            if parts.count >= 2, let second = Int(parts[1]), (16...31).contains(second) { return true }
        }
        if host.hasPrefix("fc") || host.hasPrefix("fd") { return host.contains(":") }
        return false
    }

    static func origin(of url: URL) -> String? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = parts.scheme?.lowercased(),
              let host = parts.host?.lowercased()
        else { return nil }
        parts.scheme = scheme
        parts.host = host
        if parts.port == (scheme == "https" ? 443 : 80) { parts.port = nil }
        parts.path = ""
        parts.query = nil
        parts.fragment = nil
        return parts.string
    }

    static func mapOrigin(_ url: URL, from sourceOrigin: String, to targetOrigin: String) -> URL {
        guard sourceOrigin != targetOrigin,
              let urlOrigin = origin(of: url), urlOrigin == sourceOrigin,
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let target = URLComponents(string: targetOrigin)
        else { return url }
        parts.scheme = target.scheme
        parts.host = target.host
        parts.port = target.port
        return parts.url ?? url
    }

    static func parseWWWAuthenticate(_ header: String) -> [String: String] {
        var result: [String: String] = [:]
        for match in header.matches(of: /([a-zA-Z0-9_-]+)\s*=\s*(?:"([^"]*)"|([^\s,]+))/) {
            let key = String(match.output.1).lowercased()
            let value = match.output.2.map(String.init) ?? match.output.3.map(String.init) ?? ""
            if result[key] == nil { result[key] = value }
        }
        return result
    }

    public static func detect(
        publicURL: URL,
        transportURL: URL,
        session: URLSession? = nil
    ) async -> FXPreview.OAuthMetadata? {
        let client = session ?? makeSession()
        defer { if session == nil { client.invalidateAndCancel() } }
        guard let publicOrigin = origin(of: publicURL),
              let transportOrigin = origin(of: transportURL)
        else { return nil }
        let allowLoopback = transportURL.scheme?.lowercased() == "http"

        // 1. Probe the MCP endpoint to read WWW-Authenticate hints on HTTP 401.
        var wwwParams: [String: String] = [:]
        if let response = await probe(method: "POST", url: transportURL, body: nil, contentType: "application/json", session: client) {
            if let www = response.http.value(forHTTPHeaderField: "WWW-Authenticate") {
                wwwParams = parseWWWAuthenticate(www)
            }
        }
        let headerScopes = (wwwParams["scope"] ?? "").split(separator: " ").map(String.init)

        // 2. RFC 9728 Protected Resource Metadata.
        let path = publicURL.path == "/" ? "" : publicURL.path.replacingOccurrences(of: "/+$", with: "", options: .regularExpression)
        var prmCandidates: [URL] = []
        if let rawMeta = wwwParams["resource_metadata"], let metaURL = URL(string: rawMeta),
           isSafeOAuthURL(metaURL, allowLoopback: allowLoopback) {
            prmCandidates.append(metaURL)
        }
        if !path.isEmpty, let url = URL(string: "\(publicOrigin)/.well-known/oauth-protected-resource\(path)") {
            prmCandidates.append(url)
        }
        if let url = URL(string: "\(publicOrigin)/.well-known/oauth-protected-resource") {
            prmCandidates.append(url)
        }
        if let url = URL(string: "\(publicOrigin)/api/auth/.well-known/oauth-protected-resource") {
            prmCandidates.append(url)
        }

        struct PRM: Decodable {
            let resource: String?
            let authorization_servers: [String]?
            let scopes_supported: [String]?
        }

        var prm: PRM?
        for candidate in deduplicated(prmCandidates) {
            let fetchURL = mapOrigin(candidate, from: publicOrigin, to: transportOrigin)
            if let decoded: PRM = await fetchJSON(url: fetchURL, session: client),
               decoded.authorization_servers?.isEmpty == false || decoded.resource != nil {
                prm = decoded
                break
            }
        }

        // 3. RFC 8414 Authorization Server Metadata & OpenID Connect Discovery.
        var issuers: [URL] = []
        for raw in prm?.authorization_servers ?? [] {
            if let url = URL(string: raw), isSafeOAuthURL(url, allowLoopback: allowLoopback) {
                issuers.append(url)
            }
        }
        if let originURL = URL(string: publicOrigin) {
            issuers.append(originURL)
        }

        struct ASMetadata: Decodable {
            let issuer: String?
            let authorization_endpoint: String?
            let token_endpoint: String?
            let registration_endpoint: String?
            let scopes_supported: [String]?
        }

        for issuerURL in deduplicated(issuers) {
            guard let issuerOrigin = origin(of: issuerURL) else { continue }
            let issuerPath = issuerURL.path == "/" ? "" : issuerURL.path.replacingOccurrences(of: "/+$", with: "", options: .regularExpression)
            var candidates: [(url: URL, source: String)] = []
            if !issuerPath.isEmpty {
                if let u = URL(string: "\(issuerOrigin)/.well-known/oauth-authorization-server\(issuerPath)") {
                    candidates.append((u, prm != nil ? "RFC 9728" : "RFC 8414"))
                }
                if let u = URL(string: "\(issuerOrigin)/.well-known/openid-configuration\(issuerPath)") {
                    candidates.append((u, prm != nil ? "RFC 9728" : "OpenID Connect"))
                }
                if let u = URL(string: "\(issuerOrigin)\(issuerPath)/.well-known/openid-configuration") {
                    candidates.append((u, prm != nil ? "RFC 9728" : "OpenID Connect"))
                }
            }
            if let u = URL(string: "\(issuerOrigin)/.well-known/oauth-authorization-server") {
                candidates.append((u, prm != nil ? "RFC 9728" : "RFC 8414"))
            }
            if let u = URL(string: "\(issuerOrigin)/.well-known/openid-configuration") {
                candidates.append((u, prm != nil ? "RFC 9728" : "OpenID Connect"))
            }
            if issuerOrigin == publicOrigin {
                if let u = URL(string: "\(issuerOrigin)/api/auth/.well-known/oauth-authorization-server") {
                    candidates.append((u, prm != nil ? "RFC 9728" : "RFC 8414"))
                }
                if let u = URL(string: "\(issuerOrigin)/api/auth/.well-known/openid-configuration") {
                    candidates.append((u, prm != nil ? "RFC 9728" : "OpenID Connect"))
                }
            }

            for (candidate, source) in candidates {
                let fetchURL = mapOrigin(candidate, from: publicOrigin, to: transportOrigin)
                guard let meta: ASMetadata = await fetchJSON(url: fetchURL, session: client),
                      let rawAuth = meta.authorization_endpoint,
                      let rawToken = meta.token_endpoint,
                      let authURL = URL(string: rawAuth),
                      let tokenURL = URL(string: rawToken),
                      isSafeOAuthURL(authURL, allowLoopback: allowLoopback),
                      isSafeOAuthURL(tokenURL, allowLoopback: allowLoopback)
                else { continue }
                let regURL = meta.registration_endpoint
                    .flatMap(URL.init(string:))
                    .flatMap { isSafeOAuthURL($0, allowLoopback: allowLoopback) ? $0 : nil }
                    .map { mapOrigin($0, from: transportOrigin, to: publicOrigin).absoluteString }
                let prmScopes = prm?.scopes_supported ?? []
                let asScopes = meta.scopes_supported ?? []
                let scopes: [String]
                if !headerScopes.isEmpty {
                    scopes = headerScopes
                } else if !prmScopes.isEmpty {
                    scopes = prmScopes
                } else if asScopes.contains("offline_access") {
                    scopes = ["offline_access"]
                } else {
                    scopes = []
                }
                return FXPreview.OAuthMetadata(
                    issuer: meta.issuer,
                    authorizationEndpoint: mapOrigin(authURL, from: transportOrigin, to: publicOrigin).absoluteString,
                    tokenEndpoint: mapOrigin(tokenURL, from: transportOrigin, to: publicOrigin).absoluteString,
                    registrationEndpoint: regURL,
                    resource: prm?.resource,
                    scopes: scopes,
                    source: source
                )
            }
        }

        // 4. Common direct OAuth endpoint pairs (MCP 2025-03-26 fallback & common framework mounts).
        // Verify the token endpoint responds with an RFC 6749 JSON error so SPA catch-all routes never false-positive.
        let directPairs: [(auth: String, token: String, register: String)] = [
            ("/authorize", "/token", "/register"),
            ("/oauth/authorize", "/oauth/token", "/oauth/register"),
            ("/oauth2/authorize", "/oauth2/token", "/oauth2/register"),
            ("/api/oauth/authorize", "/api/oauth/token", "/api/oauth/register"),
            ("/api/auth/oauth2/authorize", "/api/auth/oauth2/token", "/api/auth/oauth2/register"),
        ]
        let rfc6749Errors: Set<String> = [
            "invalid_request", "invalid_client", "invalid_grant", "unauthorized_client", "unsupported_grant_type",
        ]
        struct OAuthErrorReply: Decodable { let error: String }
        for pair in directPairs {
            guard let tokenURL = URL(string: "\(transportOrigin)\(pair.token)") else { continue }
            guard let reply = await probe(
                method: "POST", url: tokenURL, body: Data(),
                contentType: "application/x-www-form-urlencoded", session: client
            ) else { continue }
            guard (400...401).contains(reply.http.statusCode),
                  let parsed = try? JSONDecoder().decode(OAuthErrorReply.self, from: reply.data),
                  rfc6749Errors.contains(parsed.error)
            else { continue }
            return FXPreview.OAuthMetadata(
                issuer: publicOrigin,
                authorizationEndpoint: "\(publicOrigin)\(pair.auth)",
                tokenEndpoint: "\(publicOrigin)\(pair.token)",
                registrationEndpoint: "\(publicOrigin)\(pair.register)",
                resource: prm?.resource,
                scopes: headerScopes,
                source: "Direct endpoint"
            )
        }

        return nil
    }

    private static func deduplicated(_ urls: [URL]) -> [URL] {
        var seen = Set<String>()
        return urls.filter { seen.insert($0.absoluteString).inserted }
    }

    private static func probe(
        method: String, url: URL, body: Data?, contentType: String?, session: URLSession
    ) async -> (http: HTTPURLResponse, data: Data)? {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.cachePolicy = .reloadIgnoringLocalCacheData
        if let contentType { request.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, data.count <= maxBodyBytes else { return nil }
            return (http, data)
        } catch {
            return nil
        }
    }

    private static func fetchJSON<T: Decodable>(url: URL, session: URLSession) async -> T? {
        guard let reply = await probe(method: "GET", url: url, body: nil, contentType: nil, session: session),
              reply.http.statusCode == 200
        else { return nil }
        return try? JSONDecoder().decode(T.self, from: reply.data)
    }
}

/// Runs OAuth 2.1 + PKCE (+ optional RFC 7591 Dynamic Client Registration) with an ephemeral loopback callback.
public final class MCPOAuthFlow: @unchecked Sendable {
    public let authorizeURL: URL
    private final class ConnectionRouter: @unchecked Sendable {
        private let lock = NSLock()
        private var handler: (@Sendable (NWConnection) -> Void)?
        private var pending: [NWConnection] = []

        func attach(_ handler: @escaping @Sendable (NWConnection) -> Void) {
            lock.lock()
            self.handler = handler
            let queued = pending
            pending.removeAll()
            lock.unlock()
            for conn in queued { handler(conn) }
        }

        func route(_ connection: NWConnection) {
            lock.lock()
            if let handler {
                lock.unlock()
                handler(connection)
            } else {
                pending.append(connection)
                lock.unlock()
            }
        }
    }

    private let listener: NWListener
    private let router: ConnectionRouter
    private let queue = DispatchQueue(label: "review-ninja.mcp-oauth")
    private let state: String
    private let codeVerifier: String
    private let redirectURI: String
    private let clientID: String
    private let clientSecret: String?
    private let tokenPublicURL: URL
    private let tokenTransportURL: URL
    private let resource: String?
    private let session: URLSession
    private let ownsSession: Bool

    private let lock = NSLock()
    private var continuation: CheckedContinuation<String, Error>?
    private var completed: Result<String, Error>?
    private var cancelled = false

    private init(
        authorizeURL: URL,
        listener: NWListener,
        router: ConnectionRouter,
        state: String,
        codeVerifier: String,
        redirectURI: String,
        clientID: String,
        clientSecret: String?,
        tokenPublicURL: URL,
        tokenTransportURL: URL,
        resource: String?,
        session: URLSession,
        ownsSession: Bool
    ) {
        self.authorizeURL = authorizeURL
        self.listener = listener
        self.router = router
        self.state = state
        self.codeVerifier = codeVerifier
        self.redirectURI = redirectURI
        self.clientID = clientID
        self.clientSecret = clientSecret
        self.tokenPublicURL = tokenPublicURL
        self.tokenTransportURL = tokenTransportURL
        self.resource = resource
        self.session = session
        self.ownsSession = ownsSession
    }

    deinit {
        listener.cancel()
        if ownsSession { session.invalidateAndCancel() }
    }

    public static func start(
        publicURL: URL,
        metadata: FXPreview.OAuthMetadata,
        clientID: String? = nil,
        scopes: [String]? = nil,
        routes: () -> [PortlessSession] = { PortlessStore.activeSessions() },
        session: URLSession? = nil
    ) async throws -> MCPOAuthFlow {
        let transportURL = try FXPreview.transport(publicURL, routes: routes)
        guard let publicOrigin = MCPOAuthDiscovery.origin(of: publicURL),
              let transportOrigin = MCPOAuthDiscovery.origin(of: transportURL)
        else { throw FXPreview.Failure("Invalid MCP endpoint.") }
        let allowLoopback = transportURL.scheme?.lowercased() == "http"

        guard let authURL = URL(string: metadata.authorizationEndpoint),
              let tokenURL = URL(string: metadata.tokenEndpoint),
              MCPOAuthDiscovery.isSafeOAuthURL(authURL, allowLoopback: allowLoopback),
              MCPOAuthDiscovery.isSafeOAuthURL(tokenURL, allowLoopback: allowLoopback)
        else { throw FXPreview.Failure("Invalid OAuth endpoint URL.") }

        let client = session ?? makeFlowSession()
        let ownsSession = session == nil
        let (listener, router, port) = try await startLoopbackListener()
        let redirectURI = "http://127.0.0.1:\(port)/callback"

        var resolvedClientID = clientID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var resolvedClientSecret: String?

        if resolvedClientID.isEmpty {
            if let regRaw = metadata.registrationEndpoint,
               let regURL = URL(string: regRaw),
               MCPOAuthDiscovery.isSafeOAuthURL(regURL, allowLoopback: allowLoopback) {
                let regFetchURL = MCPOAuthDiscovery.mapOrigin(regURL, from: publicOrigin, to: transportOrigin)
                if let registered = try? await registerClient(at: regFetchURL, redirectURI: redirectURI, session: client) {
                    resolvedClientID = registered.clientID
                    resolvedClientSecret = registered.clientSecret
                }
            }
        }

        guard !resolvedClientID.isEmpty else {
            listener.cancel()
            if ownsSession { client.invalidateAndCancel() }
            throw FXPreview.OAuthClientIDRequired(metadata: metadata)
        }

        let state = randomBase64URL(byteCount: 24)
        let verifier = randomBase64URL(byteCount: 32)
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URLEncodedString()

        guard var components = URLComponents(url: authURL, resolvingAgainstBaseURL: false) else {
            listener.cancel()
            if ownsSession { client.invalidateAndCancel() }
            throw FXPreview.Failure("Invalid authorization URL.")
        }
        var queryFields: [(String, String)] = (components.queryItems ?? []).map { ($0.name, $0.value ?? "") }
        queryFields.append(contentsOf: [
            ("response_type", "code"),
            ("client_id", resolvedClientID),
            ("redirect_uri", redirectURI),
            ("state", state),
            ("code_challenge", challenge),
            ("code_challenge_method", "S256"),
        ])
        if let resource = metadata.resource, !resource.isEmpty {
            queryFields.append(("resource", resource))
        }
        let scopeList = (scopes ?? metadata.scopes).filter { !$0.isEmpty }
        if !scopeList.isEmpty {
            queryFields.append(("scope", scopeList.joined(separator: " ")))
        }
        components.percentEncodedQuery = Self.formURLEncoded(queryFields)
        guard let finalAuthorizeURL = components.url else {
            listener.cancel()
            if ownsSession { client.invalidateAndCancel() }
            throw FXPreview.Failure("Could not construct OAuth authorization URL.")
        }

        let tokenPublic = MCPOAuthDiscovery.mapOrigin(tokenURL, from: transportOrigin, to: publicOrigin)
        let tokenTransport = MCPOAuthDiscovery.mapOrigin(tokenURL, from: publicOrigin, to: transportOrigin)
        let flow = MCPOAuthFlow(
            authorizeURL: finalAuthorizeURL,
            listener: listener,
            router: router,
            state: state,
            codeVerifier: verifier,
            redirectURI: redirectURI,
            clientID: resolvedClientID,
            clientSecret: resolvedClientSecret,
            tokenPublicURL: tokenPublic,
            tokenTransportURL: tokenTransport,
            resource: metadata.resource,
            session: client,
            ownsSession: ownsSession
        )
        flow.attachHandler()
        return flow
    }

    public func waitForTokenSet(timeoutSeconds: Int = 300) async throws -> MCPOAuthTokenSet {
        let code: String = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                lock.lock()
                if let completed {
                    lock.unlock()
                    cont.resume(with: completed)
                    return
                }
                if cancelled {
                    lock.unlock()
                    cont.resume(throwing: CancellationError())
                    return
                }
                continuation = cont
                lock.unlock()

                queue.asyncAfter(deadline: .now() + .seconds(timeoutSeconds)) { [weak self] in
                    self?.finish(.failure(FXPreview.Failure("OAuth sign-in timed out.")))
                }
            }
        } onCancel: { [weak self] in
            self?.cancel()
        }

        return try await exchangeCode(code)
    }

    public func waitForToken(timeoutSeconds: Int = 300) async throws -> String {
        try await waitForTokenSet(timeoutSeconds: timeoutSeconds).accessToken
    }

    public static func refresh(
        _ stored: MCPOAuthSession,
        publicURL: URL,
        routes: () -> [PortlessSession] = { PortlessStore.activeSessions() },
        session: URLSession? = nil
    ) async -> MCPOAuthTokenSet? {
        guard let refreshToken = stored.refreshToken, !refreshToken.isEmpty,
              let transportURL = try? FXPreview.transport(publicURL, routes: routes),
              let publicOrigin = MCPOAuthDiscovery.origin(of: publicURL),
              let transportOrigin = MCPOAuthDiscovery.origin(of: transportURL),
              let tokenURL = URL(string: stored.tokenEndpoint)
        else { return nil }
        let allowLoopback = transportURL.scheme?.lowercased() == "http"
        guard MCPOAuthDiscovery.isSafeOAuthURL(tokenURL, allowLoopback: allowLoopback) else { return nil }
        let tokenTransport = MCPOAuthDiscovery.mapOrigin(tokenURL, from: publicOrigin, to: transportOrigin)

        let client = session ?? makeFlowSession()
        defer { if session == nil { client.invalidateAndCancel() } }

        var request = URLRequest(url: tokenTransport)
        request.httpMethod = "POST"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        var fields: [(String, String)] = [
            ("grant_type", "refresh_token"),
            ("refresh_token", refreshToken),
            ("client_id", stored.clientId),
        ]
        if let clientSecret = stored.clientSecret, !clientSecret.isEmpty {
            fields.append(("client_secret", clientSecret))
        }
        if let resource = stored.resource, !resource.isEmpty {
            fields.append(("resource", resource))
        }
        request.httpBody = Data(Self.formURLEncoded(fields).utf8)

        guard let (data, response) = try? await client.data(for: request),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode)
        else { return nil }
        struct RefreshReply: Decodable {
            let access_token: String?
            let refresh_token: String?
            let expires_in: Double?
        }
        guard let reply = try? JSONDecoder().decode(RefreshReply.self, from: data),
              let token = reply.access_token, !token.isEmpty
        else { return nil }
        let expiresAt: Double? = reply.expires_in.flatMap { seconds in
            seconds.isFinite && seconds > 0 ? (Date().timeIntervalSince1970 * 1000) + seconds * 1000 : nil
        }
        let nextRefresh = (reply.refresh_token?.isEmpty == false) ? reply.refresh_token : refreshToken
        return MCPOAuthTokenSet(
            accessToken: token,
            refreshToken: nextRefresh,
            expiresAt: expiresAt,
            tokenEndpoint: stored.tokenEndpoint,
            clientId: stored.clientId,
            clientSecret: stored.clientSecret,
            resource: stored.resource
        )
    }

    public func cancel() {
        finish(.failure(CancellationError()), markCancelled: true)
    }

    private func attachHandler() {
        router.attach { [weak self] connection in
            self?.handleConnection(connection)
        }
    }

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, _, _ in
            guard let self else {
                connection.cancel()
                return
            }
            guard let data, let requestText = String(data: data, encoding: .utf8),
                  let firstLine = requestText.split(separator: "\r\n", maxSplits: 1).first
            else {
                Self.sendHTTP(connection, status: "400 Bad Request", body: "Invalid OAuth callback.")
                return
            }
            let parts = firstLine.split(separator: " ")
            guard parts.count >= 2, parts[0] == "GET",
                  let components = URLComponents(string: "http://127.0.0.1\(parts[1])"),
                  components.path == "/callback"
            else {
                Self.sendHTTP(connection, status: "404 Not Found", body: "Not found.")
                return
            }
            let query = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).compactMap { item in
                item.value.map { (item.name, $0) }
            })
            if let oauthError = query["error"] {
                let desc = query["error_description"] ?? oauthError
                Self.sendHTTP(connection, status: "400 Bad Request", body: "Sign-in was not completed. You can close this tab.")
                self.finish(.failure(FXPreview.Failure("OAuth sign-in failed: \(desc)")))
                return
            }
            guard let returnedState = query["state"], returnedState == self.state,
                  let code = query["code"], !code.isEmpty
            else {
                Self.sendHTTP(connection, status: "400 Bad Request", body: "Invalid or expired OAuth state.")
                self.finish(.failure(FXPreview.Failure("OAuth callback state mismatch.")))
                return
            }
            Self.sendHTTP(
                connection, status: "200 OK",
                body: "<!doctype html><meta charset=\"utf-8\"><title>Signed in</title><body style=\"font-family:-apple-system,sans-serif;padding:32px\"><h2>Signed in</h2><p>Returning to Review Ninja…</p></body>"
            )
            self.finish(.success(code))
        }
    }

    private func finish(_ result: Result<String, Error>, markCancelled: Bool = false) {
        lock.lock()
        if completed != nil {
            lock.unlock()
            return
        }
        completed = result
        if markCancelled { cancelled = true }
        let cont = continuation
        continuation = nil
        lock.unlock()
        listener.cancel()
        cont?.resume(with: result)
    }

    private func exchangeCode(_ code: String) async throws -> MCPOAuthTokenSet {
        var request = URLRequest(url: tokenTransportURL)
        request.httpMethod = "POST"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        var fields: [(String, String)] = [
            ("grant_type", "authorization_code"),
            ("code", code),
            ("redirect_uri", redirectURI),
            ("client_id", clientID),
            ("code_verifier", codeVerifier),
        ]
        if let clientSecret, !clientSecret.isEmpty {
            fields.append(("client_secret", clientSecret))
        }
        if let resource, !resource.isEmpty {
            fields.append(("resource", resource))
        }
        request.httpBody = Data(Self.formURLEncoded(fields).utf8)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw FXPreview.Failure("Invalid response from OAuth token endpoint.")
        }
        struct TokenReply: Decodable {
            let access_token: String?
            let refresh_token: String?
            let expires_in: Double?
            let error: String?
            let error_description: String?
        }
        let reply = try? JSONDecoder().decode(TokenReply.self, from: data)
        guard (200...299).contains(http.statusCode),
              let token = reply?.access_token, !token.isEmpty
        else {
            let detail = reply?.error_description ?? reply?.error ?? "HTTP \(http.statusCode)"
            throw FXPreview.Failure("OAuth token exchange failed (\(detail)).")
        }
        let expiresAt: Double? = reply?.expires_in.flatMap { seconds in
            seconds.isFinite && seconds > 0 ? (Date().timeIntervalSince1970 * 1000) + seconds * 1000 : nil
        }
        let refresh = (reply?.refresh_token?.isEmpty == false) ? reply?.refresh_token : nil
        return MCPOAuthTokenSet(
            accessToken: token,
            refreshToken: refresh,
            expiresAt: expiresAt,
            tokenEndpoint: tokenPublicURL.absoluteString,
            clientId: clientID,
            clientSecret: clientSecret,
            resource: resource
        )
    }

    private static func registerClient(
        at url: URL, redirectURI: String, session: URLSession
    ) async throws -> (clientID: String, clientSecret: String?) {
        func send(grantTypes: [String]) async throws -> (Data, HTTPURLResponse) {
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            let payload: [String: Any] = [
                "client_name": "Review Ninja",
                "redirect_uris": [redirectURI],
                "grant_types": grantTypes,
                "response_types": ["code"],
                "token_endpoint_auth_method": "none",
            ]
            request.httpBody = try JSONSerialization.data(withJSONObject: payload)
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw FXPreview.Failure("Dynamic client registration was rejected.")
            }
            return (data, http)
        }
        var (data, http) = try await send(grantTypes: ["authorization_code", "refresh_token"])
        if http.statusCode == 400 {
            (data, http) = try await send(grantTypes: ["authorization_code"])
        }
        guard (200...299).contains(http.statusCode) else {
            throw FXPreview.Failure("Dynamic client registration was rejected.")
        }
        struct Registered: Decodable {
            let client_id: String
            let client_secret: String?
        }
        let decoded = try JSONDecoder().decode(Registered.self, from: data)
        return (decoded.client_id, decoded.client_secret)
    }

    private final class PortWaiter: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<UInt16, Error>?

        init(_ continuation: CheckedContinuation<UInt16, Error>) {
            self.continuation = continuation
        }

        func resolve(_ result: Result<UInt16, Error>) {
            lock.lock()
            let cont = continuation
            continuation = nil
            lock.unlock()
            cont?.resume(with: result)
        }
    }

    private static func startLoopbackListener() async throws -> (NWListener, ConnectionRouter, UInt16) {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: params)
        let router = ConnectionRouter()
        listener.newConnectionHandler = { connection in
            router.route(connection)
        }
        let queue = DispatchQueue(label: "review-ninja.mcp-oauth.bind")
        let port: UInt16 = try await withCheckedThrowingContinuation { cont in
            let waiter = PortWaiter(cont)
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if let port = listener.port?.rawValue, port > 0 {
                        waiter.resolve(.success(port))
                    } else {
                        listener.cancel()
                        waiter.resolve(.failure(FXPreview.Failure("Could not bind loopback callback port.")))
                    }
                case .failed(let error):
                    listener.cancel()
                    waiter.resolve(.failure(FXPreview.Failure("Could not start OAuth callback listener: \(error.localizedDescription)")))
                case .cancelled:
                    waiter.resolve(.failure(CancellationError()))
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
        listener.stateUpdateHandler = nil
        return (listener, router, port)
    }

    private static func sendHTTP(_ connection: NWConnection, status: String, body: String) {
        let bodyData = Data(body.utf8)
        let header = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(bodyData.count)\r\nConnection: close\r\n\r\n"
        var response = Data(header.utf8)
        response.append(bodyData)
        connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
    }

    private static func makeFlowSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        return URLSession(configuration: config)
    }

    static func formURLEncoded(_ fields: [(String, String)]) -> String {
        fields.map { "\(percentEncodeFormComponent($0.0))=\(percentEncodeFormComponent($0.1))" }
            .joined(separator: "&")
    }

    private static func percentEncodeFormComponent(_ value: String) -> String {
        var encoded = ""
        encoded.reserveCapacity(value.utf8.count)
        for byte in value.utf8 {
            switch byte {
            case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0x2D, 0x2E, 0x5F, 0x7E: // 0-9 A-Z a-z - . _ ~
                encoded.append(Character(UnicodeScalar(byte)))
            default:
                encoded.append(String(format: "%%%02X", byte))
            }
        }
        return encoded
    }

    private static func randomBase64URL(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        _ = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        return Data(bytes).base64URLEncodedString()
    }
}

private extension Data {
    func base64URLEncodedString() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
