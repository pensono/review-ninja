import CryptoKit
import Foundation
import Network
import Security
import os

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

    public struct OAuthProbeAttempt: Codable, Equatable, Sendable {
        public let step: String
        public let method: String
        public let url: String
        public let source: String
        public let status: Int?
        public let location: String?
        public let outcome: String
        public let detail: String

        public init(
            step: String,
            method: String,
            url: String,
            source: String,
            status: Int? = nil,
            location: String? = nil,
            outcome: String,
            detail: String
        ) {
            self.step = step
            self.method = method
            self.url = url
            self.source = source
            self.status = status
            self.location = location
            self.outcome = outcome
            self.detail = detail
        }
    }

    public struct OAuthDiscoveryReport: Codable, Equatable, Sendable {
        public let metadata: OAuthMetadata?
        public let attempts: [OAuthProbeAttempt]

        public init(metadata: OAuthMetadata?, attempts: [OAuthProbeAttempt]) {
            self.metadata = metadata
            self.attempts = attempts
        }

        public var failureMessage: String {
            Self.formatFailure(attempts: attempts)
        }

        /// Summarizes what OAuth discovery tried and highlights the highest-signal root cause
        /// (such as Vercel Deployment Protection redirects, CORS errors, or non-JSON responses).
        public static func formatFailure(attempts: [OAuthProbeAttempt]) -> String {
            guard !attempts.isEmpty else {
                return "No OAuth endpoints found at common /.well-known/ paths. Enter OAuth URLs below or choose another method from the menu."
            }
            let ssoRedirect = attempts.first { attempt in
                let loc = (attempt.location ?? "").lowercased()
                let det = attempt.detail.lowercased()
                return loc.contains("vercel.com/sso-api")
                    || loc.contains("/login")
                    || det.contains("deployment protection")
                    || det.contains("opaque redirect")
            }
            let corsError = attempts.first { $0.detail.lowercased().contains("cors") }
            let anyRedirect = attempts.first { ($0.status ?? 0) >= 300 && ($0.status ?? 0) < 400 }

            let wellKnownAttempts = attempts.filter { $0.step == "prm" || $0.step == "as" }
            let allWellKnown401 = !wellKnownAttempts.isEmpty && wellKnownAttempts.allSatisfy { $0.status == 401 }

            let headline: String
            if let hit = ssoRedirect {
                let target = hit.location.map { " → \($0)" } ?? ""
                headline = "OAuth discovery was blocked by a login redirect on \(hit.url)\(target). Open the preview site tab to sign in past Deployment Protection, then retry OAuth."
            } else if let hit = corsError {
                headline = "Browser OAuth discovery failed on \(hit.url): \(hit.detail)."
            } else if allWellKnown401 {
                headline = "All /.well-known/ OAuth probes returned HTTP 401 without a WWW-Authenticate header — the preview is likely behind Deployment Protection. Open the preview tab and sign in first, then retry OAuth."
            } else if let hit = anyRedirect {
                let target = hit.location.map { " → \($0)" } ?? ""
                headline = "OAuth discovery hit HTTP \(hit.status ?? 302) redirect on \(hit.url)\(target)."
            } else {
                headline = "No OAuth endpoints found after checking \(attempts.count) URL\(attempts.count == 1 ? "" : "s")."
            }

            let lines = attempts.prefix(10).map { attempt -> String in
                let loc = attempt.location.map { " → \($0)" } ?? ""
                return "• [\(attempt.source)] \(attempt.method) \(attempt.url) — \(attempt.detail)\(loc.isEmpty || attempt.detail.contains(loc) ? "" : loc)"
            }
            let extra = attempts.count > 10 ? "\n• …and \(attempts.count - 10) more (see Trace for full list)" : ""
            return "\(headline)\n\nTried:\n\(lines.joined(separator: "\n"))\(extra)"
        }
    }

    public struct OAuthClientIDRequired: LocalizedError, Sendable {
        public let metadata: OAuthMetadata
        public let detail: String?

        public init(metadata: OAuthMetadata, detail: String? = nil) {
            self.metadata = metadata
            self.detail = detail
        }

        public var errorDescription: String? {
            if let detail, !detail.isEmpty {
                return "Dynamic client registration failed (\(detail)). Enter a Client ID to continue."
            }
            return "This OAuth server does not advertise dynamic client registration. Enter a Client ID to continue."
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

    static func makeSession(cookies: [HTTPCookie] = []) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 2.5
        config.timeoutIntervalForResource = 4.0
        config.httpShouldSetCookies = !cookies.isEmpty
        config.httpCookieAcceptPolicy = .never
        if !cookies.isEmpty, let storage = config.httpCookieStorage {
            for cookie in cookies { storage.setCookie(cookie) }
        }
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
        await detectReport(publicURL: publicURL, transportURL: transportURL, session: session).metadata
    }

    public static func detectReport(
        publicURL: URL,
        transportURL: URL,
        session: URLSession? = nil,
        cookies: [HTTPCookie] = []
    ) async -> FXPreview.OAuthDiscoveryReport {
        let client = session ?? makeSession(cookies: cookies)
        defer { if session == nil { client.invalidateAndCancel() } }
        guard let publicOrigin = origin(of: publicURL),
              let transportOrigin = origin(of: transportURL)
        else {
            return FXPreview.OAuthDiscoveryReport(metadata: nil, attempts: [
                FXPreview.OAuthProbeAttempt(
                    step: "probe", method: "GET", url: publicURL.absoluteString, source: "native",
                    outcome: "error", detail: "Invalid endpoint URL"
                )
            ])
        }
        let allowLoopback = transportURL.scheme?.lowercased() == "http"
        var attempts: [FXPreview.OAuthProbeAttempt] = []

        func recordHTTP(step: String, method: String, url: URL, http: HTTPURLResponse) -> String? {
            let status = http.statusCode
            if (300..<400).contains(status) {
                let location = http.value(forHTTPHeaderField: "Location")
                let detail = location.map { "HTTP \(status) redirect → \($0)" } ?? "HTTP \(status) redirect"
                attempts.append(FXPreview.OAuthProbeAttempt(
                    step: step, method: method, url: url.absoluteString, source: "native",
                    status: status, location: location, outcome: "error", detail: detail
                ))
                return detail
            }
            return nil
        }

        // 1. Probe the MCP endpoint to read WWW-Authenticate hints on HTTP 401.
        var wwwParams: [String: String] = [:]
        switch await probe(method: "POST", url: transportURL, body: nil, contentType: "application/json", session: client) {
        case .response(let http, _):
            if recordHTTP(step: "probe", method: "POST", url: publicURL, http: http) == nil {
                if let www = http.value(forHTTPHeaderField: "WWW-Authenticate") {
                    wwwParams = parseWWWAuthenticate(www)
                    attempts.append(FXPreview.OAuthProbeAttempt(
                        step: "probe", method: "POST", url: publicURL.absoluteString, source: "native",
                        status: http.statusCode, outcome: "ok", detail: "HTTP \(http.statusCode) with WWW-Authenticate header"
                    ))
                } else {
                    attempts.append(FXPreview.OAuthProbeAttempt(
                        step: "probe", method: "POST", url: publicURL.absoluteString, source: "native",
                        status: http.statusCode, outcome: "miss", detail: "HTTP \(http.statusCode) (no WWW-Authenticate header)"
                    ))
                }
            }
        case .failed(let reason):
            attempts.append(FXPreview.OAuthProbeAttempt(
                step: "probe", method: "POST", url: publicURL.absoluteString, source: "native",
                outcome: "error", detail: reason
            ))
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
            guard let decoded: PRM = await fetchJSON(step: "prm", publicURL: candidate, fetchURL: fetchURL, session: client, attempts: &attempts) else {
                continue
            }
            if decoded.authorization_servers?.isEmpty == false || decoded.resource != nil {
                prm = decoded
                let count = decoded.authorization_servers?.count ?? 0
                attempts.append(FXPreview.OAuthProbeAttempt(
                    step: "prm", method: "GET", url: candidate.absoluteString, source: "native",
                    status: 200, outcome: "ok", detail: "Found PRM (\(count) authorization server\(count == 1 ? "" : "s"))"
                ))
                break
            } else {
                attempts.append(FXPreview.OAuthProbeAttempt(
                    step: "prm", method: "GET", url: candidate.absoluteString, source: "native",
                    status: 200, outcome: "miss", detail: "HTTP 200, JSON missing authorization_servers and resource"
                ))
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
                guard let meta: ASMetadata = await fetchJSON(step: "as", publicURL: candidate, fetchURL: fetchURL, session: client, attempts: &attempts) else {
                    continue
                }
                guard let rawAuth = meta.authorization_endpoint,
                      let rawToken = meta.token_endpoint,
                      let authURL = URL(string: rawAuth),
                      let tokenURL = URL(string: rawToken),
                      isSafeOAuthURL(authURL, allowLoopback: allowLoopback),
                      isSafeOAuthURL(tokenURL, allowLoopback: allowLoopback)
                else {
                    attempts.append(FXPreview.OAuthProbeAttempt(
                        step: "as", method: "GET", url: candidate.absoluteString, source: "native",
                        status: 200, outcome: "miss", detail: "HTTP 200, missing valid authorization_endpoint or token_endpoint"
                    ))
                    continue
                }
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
                attempts.append(FXPreview.OAuthProbeAttempt(
                    step: "as", method: "GET", url: candidate.absoluteString, source: "native",
                    status: 200, outcome: "ok", detail: "Found \(source) metadata"
                ))
                let metadata = FXPreview.OAuthMetadata(
                    issuer: meta.issuer,
                    authorizationEndpoint: mapOrigin(authURL, from: transportOrigin, to: publicOrigin).absoluteString,
                    tokenEndpoint: mapOrigin(tokenURL, from: transportOrigin, to: publicOrigin).absoluteString,
                    registrationEndpoint: regURL,
                    resource: prm?.resource,
                    scopes: scopes,
                    source: source
                )
                return FXPreview.OAuthDiscoveryReport(metadata: metadata, attempts: attempts)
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
            guard let tokenURL = URL(string: "\(transportOrigin)\(pair.token)"),
                  let publicTokenURL = URL(string: "\(publicOrigin)\(pair.token)")
            else { continue }
            switch await probe(
                method: "POST", url: tokenURL, body: Data(),
                contentType: "application/x-www-form-urlencoded", session: client
            ) {
            case .response(let http, let data):
                if recordHTTP(step: "direct", method: "POST", url: publicTokenURL, http: http) != nil { continue }
                guard (400...401).contains(http.statusCode) else {
                    attempts.append(FXPreview.OAuthProbeAttempt(
                        step: "direct", method: "POST", url: publicTokenURL.absoluteString, source: "native",
                        status: http.statusCode, outcome: "miss", detail: "HTTP \(http.statusCode)"
                    ))
                    continue
                }
                if let parsed = try? JSONDecoder().decode(OAuthErrorReply.self, from: data),
                   rfc6749Errors.contains(parsed.error) {
                    attempts.append(FXPreview.OAuthProbeAttempt(
                        step: "direct", method: "POST", url: publicTokenURL.absoluteString, source: "native",
                        status: http.statusCode, outcome: "ok", detail: "Direct token endpoint (\(parsed.error))"
                    ))
                    let metadata = FXPreview.OAuthMetadata(
                        issuer: publicOrigin,
                        authorizationEndpoint: "\(publicOrigin)\(pair.auth)",
                        tokenEndpoint: "\(publicOrigin)\(pair.token)",
                        registrationEndpoint: "\(publicOrigin)\(pair.register)",
                        resource: prm?.resource,
                        scopes: headerScopes,
                        source: "Direct endpoint"
                    )
                    return FXPreview.OAuthDiscoveryReport(metadata: metadata, attempts: attempts)
                }
                attempts.append(FXPreview.OAuthProbeAttempt(
                    step: "direct", method: "POST", url: publicTokenURL.absoluteString, source: "native",
                    status: http.statusCode, outcome: "miss", detail: "HTTP \(http.statusCode) (not an RFC 6749 JSON error)"
                ))
            case .failed(let reason):
                attempts.append(FXPreview.OAuthProbeAttempt(
                    step: "direct", method: "POST", url: publicTokenURL.absoluteString, source: "native",
                    outcome: "error", detail: reason
                ))
            }
        }

        let report = FXPreview.OAuthDiscoveryReport(metadata: nil, attempts: attempts)
        Logger.preview.info("MCP OAuth discovery failed for \(publicURL.absoluteString): \(report.failureMessage)")
        return report
    }

    /// Probes an MCP endpoint directly with the given auth + cookies after `fx` reports HTTP 401 so we can surface
    /// the exact status, `WWW-Authenticate` error, Deployment Protection hint, and server error body.
    public static func diagnoseAuthRejection(
        publicURL: URL,
        transportURL: URL? = nil,
        auth: FXPreview.Auth,
        cookies: [HTTPCookie] = [],
        routes: () -> [PortlessSession] = { PortlessStore.activeSessions() }
    ) async -> (summary: String, attempts: [FXPreview.OAuthProbeAttempt]) {
        let resolvedTransport = transportURL ?? (try? FXPreview.transport(publicURL, routes: routes)) ?? publicURL
        let client = makeSession(cookies: cookies)
        defer { client.invalidateAndCancel() }

        let body = Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"Review Ninja","version":"1.0"}}}"#.utf8)
        var request = URLRequest(url: resolvedTransport)
        request.httpMethod = "POST"
        request.httpBody = body
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        switch auth {
        case .bearer(let token):
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        case .header(let name, let value):
            request.setValue(value, forHTTPHeaderField: name)
        }

        let hasProtectionCookie = cookies.contains { $0.name == "_vercel_jwt" || $0.name == "x-vercel-protection-bypass" }
        let cookieNote = hasProtectionCookie ? "sent with _vercel_jwt" : "no Deployment Protection cookie"

        do {
            let (data, response) = try await client.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                let msg = "MCP endpoint returned a non-HTTP response (\(cookieNote))."
                return (msg, [FXPreview.OAuthProbeAttempt(step: "probe", method: "POST", url: publicURL.absoluteString, source: "native", outcome: "error", detail: msg)])
            }
            let status = http.statusCode
            let www = http.value(forHTTPHeaderField: "WWW-Authenticate")
            let location = http.value(forHTTPHeaderField: "Location")
            let vercelErr = http.value(forHTTPHeaderField: "x-vercel-error")
            let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "")
                .split(separator: ";").first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
            let rawSnippet = String(data: data.prefix(512), encoding: .utf8)?
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let snippet = rawSnippet.count > 180 ? String(rawSnippet.prefix(180)) + "…" : rawSnippet

            var detailParts: [String] = ["HTTP \(status)", cookieNote]
            if let location, !location.isEmpty { detailParts.append("redirect → \(location)") }
            if let www, !www.isEmpty { detailParts.append("WWW-Authenticate: \(www)") }
            if let vercelErr, !vercelErr.isEmpty { detailParts.append("x-vercel-error: \(vercelErr)") }
            if !contentType.isEmpty { detailParts.append(contentType) }
            if !snippet.isEmpty, !contentType.lowercased().contains("html") { detailParts.append("body: \(snippet)") }

            let summary: String
            if let www, !www.isEmpty {
                let params = parseWWWAuthenticate(www)
                if let err = params["error"] {
                    let desc = params["error_description"].map { " — \($0)" } ?? ""
                    summary = "MCP server rejected the token (HTTP \(status): \(err)\(desc))."
                } else {
                    summary = "MCP server returned HTTP \(status) with WWW-Authenticate: \(www)."
                }
            } else if (300..<400).contains(status), let location {
                summary = "MCP endpoint redirected (HTTP \(status) → \(location)) instead of accepting the token."
            } else if status == 401, !hasProtectionCookie {
                summary = "MCP endpoint returned HTTP 401 without WWW-Authenticate and no Deployment Protection cookie (_vercel_jwt) was available. Sign in to the preview site tab first, then retry."
            } else if status == 401, contentType.lowercased().contains("html") {
                summary = "MCP endpoint returned HTTP 401 HTML without WWW-Authenticate (\(cookieNote)) — likely Deployment Protection or an upstream proxy rejecting the request."
            } else if !snippet.isEmpty, !contentType.lowercased().contains("html") {
                summary = "MCP endpoint returned HTTP \(status) (\(cookieNote)): \(snippet)"
            } else {
                summary = "MCP endpoint returned HTTP \(status) without WWW-Authenticate (\(cookieNote))."
            }

            Logger.preview.info("MCP auth rejection on \(publicURL.absoluteString, privacy: .public): \(detailParts.joined(separator: " · "), privacy: .public)")
            return (summary, [
                FXPreview.OAuthProbeAttempt(
                    step: "probe", method: "POST", url: publicURL.absoluteString, source: "native",
                    status: status, location: location, outcome: "error",
                    detail: detailParts.joined(separator: " · ")
                ),
            ])
        } catch {
            let msg = "POST \(publicURL.absoluteString) failed (\(cookieNote)): \(error.localizedDescription)"
            Logger.preview.info("MCP auth rejection probe failed: \(msg, privacy: .public)")
            return (msg, [
                FXPreview.OAuthProbeAttempt(
                    step: "probe", method: "POST", url: publicURL.absoluteString, source: "native",
                    outcome: "error", detail: msg
                ),
            ])
        }
    }

    /// Probes an MCP endpoint directly with a JSON-RPC `initialize` POST after `fx` fails its handshake so we can
    /// report exact HTTP status, redirects, `x-vercel-error`, `WWW-Authenticate`, cookie status, and response snippet.
    public static func diagnoseHandshakeFailure(
        publicURL: URL,
        transportURL: URL? = nil,
        auth: FXPreview.Auth? = nil,
        extraHeaders: [(name: String, value: String)] = [],
        cookies: [HTTPCookie] = [],
        routes: () -> [PortlessSession] = { PortlessStore.activeSessions() }
    ) async -> (summary: String, attempt: FXPreview.OAuthProbeAttempt) {
        let resolvedTransport = transportURL ?? (try? FXPreview.transport(publicURL, routes: routes)) ?? publicURL
        let client = makeSession(cookies: cookies)
        defer { client.invalidateAndCancel() }

        let body = Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"Review Ninja","version":"1.0"}}}"#.utf8)
        var request = URLRequest(url: resolvedTransport)
        request.httpMethod = "POST"
        request.httpBody = body
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        for header in extraHeaders {
            request.setValue(header.value, forHTTPHeaderField: header.name)
        }
        switch auth {
        case .bearer(let token):
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        case .header(let name, let value):
            request.setValue(value, forHTTPHeaderField: name)
        case nil:
            break
        }

        let hasProtectionHeader = extraHeaders.contains {
            let lower = $0.name.lowercased()
            return (lower == "cookie" && ($0.value.contains("_vercel_jwt=") || $0.value.contains("x-vercel-protection-bypass=")))
                || lower == "x-vercel-protection-bypass"
        }
        let hasProtectionCookie = hasProtectionHeader || cookies.contains {
            $0.name == "_vercel_jwt" || $0.name == "x-vercel-protection-bypass"
        }
        let cookieNote = hasProtectionCookie ? "sent with _vercel_jwt" : "no Deployment Protection cookie"

        do {
            let (data, response) = try await client.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                let msg = "Non-HTTP response (\(cookieNote))"
                return (msg, FXPreview.OAuthProbeAttempt(
                    step: "probe", method: "POST", url: publicURL.absoluteString, source: "native",
                    outcome: "error", detail: msg
                ))
            }
            let status = http.statusCode
            let www = http.value(forHTTPHeaderField: "WWW-Authenticate")
            let location = http.value(forHTTPHeaderField: "Location")
            let vercelErr = http.value(forHTTPHeaderField: "x-vercel-error")
            let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "")
                .split(separator: ";").first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
            let rawText = String(data: data.prefix(2048), encoding: .utf8) ?? ""
            let trimmedLower = rawText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let isHTML = contentType.lowercased().contains("html")
                || trimmedLower.hasPrefix("<!doctype")
                || trimmedLower.hasPrefix("<html")
            let htmlTitle: String? = isHTML ? extractHTMLTitle(rawText) : nil
            let compactBody = rawText.prefix(512)
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let snippet = compactBody.count > 220 ? String(compactBody.prefix(220)) + "…" : compactBody

            var detailParts: [String] = ["HTTP \(status)"]
            if publicURL.host?.hasSuffix(".vercel.app") == true { detailParts.append(cookieNote) }
            if let location, !location.isEmpty { detailParts.append("redirect → \(location)") }
            if let www, !www.isEmpty { detailParts.append("WWW-Authenticate: \(www)") }
            if let vercelErr, !vercelErr.isEmpty { detailParts.append("x-vercel-error: \(vercelErr)") }
            if !contentType.isEmpty { detailParts.append(contentType) }
            if let htmlTitle, !htmlTitle.isEmpty {
                detailParts.append("title: \(htmlTitle)")
            } else if !snippet.isEmpty, !isHTML {
                detailParts.append("body: \(snippet)")
            }

            let summary: String
            if let vercelErr, !vercelErr.isEmpty {
                summary = "HTTP \(status) (\(vercelErr))."
            } else if (300..<400).contains(status), let location, !location.isEmpty {
                let ssoHint = location.contains("vercel.com") || location.contains("sso")
                    ? " — likely Vercel Deployment Protection; open and sign in to the preview site first"
                    : ""
                summary = "HTTP \(status) redirect → \(location)\(ssoHint)."
            } else if status == 401 || status == 403 {
                let hint = (!hasProtectionCookie && publicURL.host?.hasSuffix(".vercel.app") == true)
                    ? " (\(cookieNote) — sign in to the preview site first or check deployment access)"
                    : ""
                summary = "HTTP \(status)\(hint)."
            } else if status == 404 || status == 405 {
                let extra = htmlTitle.map { " (\($0))" } ?? (!isHTML && !snippet.isEmpty ? ": \(snippet)" : "")
                summary = "HTTP \(status)\(extra) — route may not accept MCP POST requests."
            } else if !isHTML, !snippet.isEmpty {
                summary = "HTTP \(status): \(snippet)"
            } else if let htmlTitle, !htmlTitle.isEmpty {
                summary = "HTTP \(status) (\(contentType.isEmpty ? "HTML" : contentType): \(htmlTitle))."
            } else {
                summary = "HTTP \(status) (\(contentType.isEmpty ? "empty response" : contentType))."
            }

            Logger.preview.info("MCP handshake probe on \(publicURL.absoluteString, privacy: .public): \(detailParts.joined(separator: " · "), privacy: .public)")
            return (summary, FXPreview.OAuthProbeAttempt(
                step: "probe", method: "POST", url: publicURL.absoluteString, source: "native",
                status: status, location: location, outcome: (200..<300).contains(status) ? "miss" : "error",
                detail: detailParts.joined(separator: " · ")
            ))
        } catch {
            let msg = "POST failed (\(cookieNote)): \(error.localizedDescription)"
            Logger.preview.info("MCP handshake probe failed on \(publicURL.absoluteString, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return (msg, FXPreview.OAuthProbeAttempt(
                step: "probe", method: "POST", url: publicURL.absoluteString, source: "native",
                outcome: "error", detail: msg
            ))
        }
    }

    private static func extractHTMLTitle(_ html: String) -> String? {
        guard let range = html.range(of: #"<title[^>]*>(.*?)</title>"#, options: [.regularExpression, .caseInsensitive]) else {
            return nil
        }
        let tag = String(html[range])
        let inner = tag
            .replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return inner.isEmpty ? nil : String(inner.prefix(120))
    }

    /// Queries an HTTP MCP endpoint directly (`initialize` → `tools/list`) to recover full tool metadata
    /// (`title`, `inputSchema`, `outputSchema`, `annotations`) that `fx mcp show --json` omits.
    /// Non-fatal: returns an empty dictionary if the server doesn't answer or times out.
    public static func fetchToolDetails(
        transportURL: URL,
        auth: FXPreview.Auth? = nil,
        extraHeaders: [(name: String, value: String)] = [],
        cookies: [HTTPCookie] = []
    ) async -> [String: FXPreview.Inspection.Tool] {
        let client = makeSession(cookies: cookies)
        defer { client.invalidateAndCancel() }

        var sessionID: String?
        var protocolVersion: String?
        var nextID = 0

        func postRPC(method: String, params: [String: Any], notify: Bool = false) async -> ([String: Any]?, HTTPURLResponse?) {
            var message: [String: Any] = ["jsonrpc": "2.0", "method": method, "params": params]
            let requestID: Int?
            if !notify {
                nextID += 1
                requestID = nextID
                message["id"] = nextID
            } else {
                requestID = nil
            }
            guard let body = try? JSONSerialization.data(withJSONObject: message) else { return (nil, nil) }
            var request = URLRequest(url: transportURL)
            request.httpMethod = "POST"
            request.httpBody = body
            request.timeoutInterval = 4
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
            if let sessionID { request.setValue(sessionID, forHTTPHeaderField: "Mcp-Session-Id") }
            if let protocolVersion { request.setValue(protocolVersion, forHTTPHeaderField: "MCP-Protocol-Version") }
            for header in extraHeaders {
                request.setValue(header.value, forHTTPHeaderField: header.name)
            }
            switch auth {
            case .bearer(let token):
                request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            case .header(let name, let value):
                request.setValue(value, forHTTPHeaderField: name)
            case nil:
                break
            }

            guard let (data, response) = try? await client.data(for: request),
                  let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode)
            else { return (nil, nil) }
            if notify { return ([:], http) }

            let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
            let payloads: [Data]
            if contentType.contains("text/event-stream"), let text = String(data: data, encoding: .utf8) {
                payloads = text
                    .components(separatedBy: "\n\n")
                    .compactMap { block -> Data? in
                        let dataLines = block
                            .components(separatedBy: .newlines)
                            .filter { $0.hasPrefix("data:") }
                            .map { line -> String in
                                let rest = String(line.dropFirst(5))
                                return rest.hasPrefix(" ") ? String(rest.dropFirst()) : rest
                            }
                        let joined = dataLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                        return joined.isEmpty ? nil : Data(joined.utf8)
                    }
            } else {
                payloads = [data]
            }

            for chunk in payloads {
                guard let obj = try? JSONSerialization.jsonObject(with: chunk) as? [String: Any],
                      obj["jsonrpc"] as? String == "2.0"
                else { continue }
                if let requestID, let respID = obj["id"] as? Int, respID != requestID { continue }
                if let result = obj["result"] as? [String: Any] {
                    return (result, http)
                }
            }
            return (nil, http)
        }

        let initParams: [String: Any] = [
            "protocolVersion": "2025-06-18",
            "capabilities": [:],
            "clientInfo": ["name": "Review Ninja", "version": "1.0"],
        ]
        let (initResult, initHTTP) = await postRPC(method: "initialize", params: initParams)
        guard let initResult else { return [:] }
        if let sid = initHTTP?.value(forHTTPHeaderField: "Mcp-Session-Id"), !sid.isEmpty {
            sessionID = sid
        }
        if let proto = initResult["protocolVersion"] as? String, !proto.isEmpty {
            protocolVersion = proto
        }
        _ = await postRPC(method: "notifications/initialized", params: [:], notify: true)

        func prettyJSON(_ value: Any?) -> String? {
            guard let value, JSONSerialization.isValidJSONObject(value),
                  let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]),
                  let text = String(data: data, encoding: .utf8)
            else { return nil }
            return text
        }

        var byName: [String: FXPreview.Inspection.Tool] = [:]
        var cursor: String?
        for _ in 0..<5 {
            var listParams: [String: Any] = [:]
            if let cursor { listParams["cursor"] = cursor }
            let (listResult, _) = await postRPC(method: "tools/list", params: listParams)
            guard let listResult, let rawTools = listResult["tools"] as? [[String: Any]] else { break }
            for raw in rawTools {
                guard let name = raw["name"] as? String, !name.isEmpty else { continue }
                let rawAnn = raw["annotations"] as? [String: Any]
                let annotations: FXPreview.Inspection.ToolAnnotations? = rawAnn.map { a in
                    FXPreview.Inspection.ToolAnnotations(
                        title: a["title"] as? String,
                        readOnlyHint: a["readOnlyHint"] as? Bool,
                        destructiveHint: a["destructiveHint"] as? Bool,
                        idempotentHint: a["idempotentHint"] as? Bool,
                        openWorldHint: a["openWorldHint"] as? Bool
                    )
                }
                let title = (raw["title"] as? String) ?? annotations?.title
                let description = raw["description"] as? String
                let schema = prettyJSON(raw["inputSchema"])
                let outputSchema = prettyJSON(raw["outputSchema"])
                byName[name] = FXPreview.Inspection.Tool(
                    name: name,
                    title: title,
                    description: description,
                    schema: schema,
                    outputSchema: outputSchema,
                    annotations: annotations
                )
            }
            if let next = listResult["nextCursor"] as? String, !next.isEmpty {
                cursor = next
            } else {
                break
            }
        }
        return byName
    }

    private static func deduplicated(_ urls: [URL]) -> [URL] {
        var seen = Set<String>()
        return urls.filter { seen.insert($0.absoluteString).inserted }
    }

    private enum ProbeResult {
        case response(HTTPURLResponse, Data)
        case failed(String)
    }

    private static func probe(
        method: String, url: URL, body: Data?, contentType: String?, session: URLSession
    ) async -> ProbeResult {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.cachePolicy = .reloadIgnoringLocalCacheData
        if let contentType { request.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return .failed("Non-HTTP response") }
            guard data.count <= maxBodyBytes else {
                return .failed("HTTP \(http.statusCode) response exceeded \(maxBodyBytes / 1024) KB")
            }
            return .response(http, data)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    private static func fetchJSON<T: Decodable>(
        step: String,
        publicURL: URL,
        fetchURL: URL,
        session: URLSession,
        attempts: inout [FXPreview.OAuthProbeAttempt]
    ) async -> T? {
        switch await probe(method: "GET", url: fetchURL, body: nil, contentType: nil, session: session) {
        case .failed(let reason):
            attempts.append(FXPreview.OAuthProbeAttempt(
                step: step, method: "GET", url: publicURL.absoluteString, source: "native",
                outcome: "error", detail: reason
            ))
            return nil
        case .response(let http, let data):
            let status = http.statusCode
            if (300..<400).contains(status) {
                let location = http.value(forHTTPHeaderField: "Location")
                let detail = location.map { "HTTP \(status) redirect → \($0)" } ?? "HTTP \(status) redirect"
                attempts.append(FXPreview.OAuthProbeAttempt(
                    step: step, method: "GET", url: publicURL.absoluteString, source: "native",
                    status: status, location: location, outcome: "error", detail: detail
                ))
                return nil
            }
            guard status == 200 else {
                attempts.append(FXPreview.OAuthProbeAttempt(
                    step: step, method: "GET", url: publicURL.absoluteString, source: "native",
                    status: status, outcome: "miss", detail: "HTTP \(status)"
                ))
                return nil
            }
            do {
                return try JSONDecoder().decode(T.self, from: data)
            } catch {
                let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "")
                    .split(separator: ";").first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? "non-JSON"
                attempts.append(FXPreview.OAuthProbeAttempt(
                    step: step, method: "GET", url: publicURL.absoluteString, source: "native",
                    status: status, outcome: "miss", detail: "HTTP 200 (\(contentType) — not valid JSON)"
                ))
                return nil
            }
        }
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
        session: URLSession? = nil,
        cookies: [HTTPCookie] = []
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

        let client = session ?? makeFlowSession(cookies: cookies)
        let ownsSession = session == nil
        let (listener, router, port) = try await startLoopbackListener()
        let redirectURI = "http://127.0.0.1:\(port)/callback"

        var resolvedClientID = clientID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var resolvedClientSecret: String?

        var dcrError: String?
        if resolvedClientID.isEmpty {
            if let regRaw = metadata.registrationEndpoint,
               let regURL = URL(string: regRaw),
               MCPOAuthDiscovery.isSafeOAuthURL(regURL, allowLoopback: allowLoopback) {
                let regFetchURL = MCPOAuthDiscovery.mapOrigin(regURL, from: publicOrigin, to: transportOrigin)
                do {
                    let registered = try await registerClient(at: regFetchURL, redirectURI: redirectURI, session: client)
                    resolvedClientID = registered.clientID
                    resolvedClientSecret = registered.clientSecret
                } catch {
                    dcrError = "POST \(regRaw) — \(error.localizedDescription)"
                    Logger.preview.info("MCP OAuth dynamic client registration failed: \(dcrError ?? "")")
                }
            }
        }

        guard !resolvedClientID.isEmpty else {
            listener.cancel()
            if ownsSession { client.invalidateAndCancel() }
            throw FXPreview.OAuthClientIDRequired(metadata: metadata, detail: dcrError)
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
        session: URLSession? = nil,
        cookies: [HTTPCookie] = []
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

        let client = session ?? makeFlowSession(cookies: cookies)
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
            if (300..<400).contains(http.statusCode), let loc = http.value(forHTTPHeaderField: "Location") {
                throw FXPreview.Failure("HTTP \(http.statusCode) redirect → \(loc)")
            }
            throw FXPreview.Failure("HTTP \(http.statusCode)")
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

    private static func makeFlowSession(cookies: [HTTPCookie] = []) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        config.httpShouldSetCookies = !cookies.isEmpty
        config.httpCookieAcceptPolicy = .never
        if !cookies.isEmpty, let storage = config.httpCookieStorage {
            for cookie in cookies { storage.setCookie(cookie) }
        }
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
