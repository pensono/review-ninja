import Foundation
import os

public struct GitHubError: Error, LocalizedError, Equatable, Sendable {
    public var message: String
    /// HTTP status, or the closest equivalent for a GraphQL error.
    public var status: Int
    /// Seconds GitHub asked us to wait before retrying (e.g. from a `Retry-After` header on 503/429).
    public var retryAfter: TimeInterval?

    public init(_ message: String, status: Int, retryAfter: TimeInterval? = nil) {
        self.message = message
        self.status = status
        self.retryAfter = retryAfter
    }

    public var errorDescription: String? { message }
}

/// A JSON value, for request bodies whose shape varies.
public enum JSON: Encodable, Sendable, ExpressibleByStringLiteral, ExpressibleByIntegerLiteral,
    ExpressibleByBooleanLiteral, ExpressibleByDictionaryLiteral
{
    case string(String)
    case int(Int)
    case bool(Bool)
    case object([String: JSON])
    case array([JSON])

    public init(stringLiteral value: String) { self = .string(value) }
    public init(integerLiteral value: Int) { self = .int(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(dictionaryLiteral elements: (String, JSON)...) {
        self = .object(Dictionary(elements, uniquingKeysWith: { $1 }))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        }
    }
}

private struct GraphQLBody: Encodable {
    var query: String
    var variables: [String: JSON]
}

private struct GraphQLFailure: Decodable {
    var message: String
    var type: String?
}

private struct GraphQLFailures: Decodable {
    var errors: [GraphQLFailure]?
}

private struct GraphQLEnvelope<T: Decodable>: Decodable {
    var data: T?
    var errors: [GraphQLFailure]?
}

/// Thrown by a client that may only answer from its cache, for a request it has no answer to.
public struct NotKept: Error, LocalizedError {
    public var errorDescription: String? { "This has not been loaded from GitHub yet." }
}

/// Where a client's reads are answered from. Writes always go to GitHub.
public enum CachePolicy: Sendable {
    /// Ask GitHub, and keep what it answers.
    case network
    /// Answer from the cache when it can, otherwise ask GitHub. For data that never changes, like a file at a commit.
    case cacheFirst
    /// Answer only from the cache, throwing `NotKept` otherwise.
    case cacheOnly
}

/// Talks to GitHub's REST and GraphQL APIs on behalf of one user.
public struct GitHubClient: Sendable {
    public static let defaultAPI = URL(string: "https://api.github.com")!
    public static let defaultUploads = URL(string: "https://uploads.github.com")!

    let token: String
    let session: URLSession
    let cache: ResponseCache?
    public private(set) var policy: CachePolicy = .network
    let api: URL
    let uploads: URL

    /// GitHub lets its REST answers be reused for a minute, which `URLSession.shared` does without asking, so a
    /// refresh could show files as they were. What is worth keeping goes in a `ResponseCache` instead.
    public static let uncachedSession: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration)
    }()

    /// Dedicated session for long-lived Server-Sent Events streams. GitHub sends heartbeat comments at least every
    /// 15 seconds, so a 60-second request idle timeout detects half-open sockets while letting healthy streams stay
    /// open for up to a subscription's 24-hour lifetime.
    public static let streamingSession: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 86_400
        return URLSession(configuration: configuration)
    }()

    public init(
        token: String,
        session: URLSession = uncachedSession,
        cache: ResponseCache? = nil,
        api: URL = defaultAPI,
        uploads: URL = defaultUploads
    ) {
        self.token = token
        self.session = session
        self.cache = cache
        self.api = api
        self.uploads = uploads
    }

    /// A client that shows what was kept, for before a token is at hand.
    public static func kept(_ cache: ResponseCache, api: URL = defaultAPI) -> GitHubClient {
        GitHubClient(token: "", cache: cache, api: api).with(.cacheOnly)
    }

    public func with(_ policy: CachePolicy) -> GitHubClient {
        var client = self
        client.policy = policy
        return client
    }

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    static let defaultAPIVersion = "2022-11-28"
    static let asyncMergeAPIVersion = "2026-03-10"

    func request(_ url: URL, accept: String, apiVersion: String = defaultAPIVersion) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue(apiVersion, forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("review-ninja", forHTTPHeaderField: "User-Agent")
        return request
    }

    static func retryAfter(from response: HTTPURLResponse) -> TimeInterval? {
        guard let raw = response.value(forHTTPHeaderField: "Retry-After")?.trimmingCharacters(in: .whitespaces),
            !raw.isEmpty
        else { return nil }
        if let seconds = TimeInterval(raw), seconds >= 0 { return seconds }
        return nil
    }

    /// `keep` is false for requests that change something, or whose answers are not worth keeping.
    /// `operation` names a GraphQL request in the log; REST requests go by their method and path.
    func send(_ request: URLRequest, keep: Bool, operation: String? = nil) async throws -> (
        Data, HTTPURLResponse
    ) {
        let name = operation ?? request.httpMethod ?? "GET"
        let path = operation == nil ? request.url?.path(percentEncoded: false) ?? "" : ""
        guard let cache, keep else {
            if policy == .cacheOnly { throw NotKept() }
            return try await fetch(request, name: name, path: path)
        }
        let key = ResponseCache.key(for: request)
        if policy != .network, let url = request.url, let kept = await cache.response(for: key, url: url) {
            Logger.cache.debug("\(name, privacy: .public) \(path) answered from the cache")
            return kept
        }
        if policy == .cacheOnly { throw NotKept() }
        let (data, response) = try await fetch(request, name: name, path: path)
        let headers = response.allHeaderFields.reduce(into: [String: String]()) { headers, field in
            if let name = field.key as? String, let value = field.value as? String { headers[name] = value }
        }
        await cache.store(data, headers: headers, for: key)
        return (data, response)
    }

    /// `notModified` takes a 304 as an answer rather than a failure.
    private func fetch(
        _ request: URLRequest,
        name: String,
        path: String,
        notModified: Bool = false,
        allowedStatuses: Set<Int> = []
    ) async throws -> (Data, HTTPURLResponse) {
        let started = ContinuousClock.now
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError where error.code != .cancelled {
            let reason = error.localizedDescription
            Logger.network.error("\(name, privacy: .public) \(path) did not reach GitHub: \(reason, privacy: .public)")
            throw GitHubError("Could not reach GitHub: \(reason)", status: 0)
        }
        let elapsed = started.duration(to: .now).milliseconds
        guard let http = response as? HTTPURLResponse else {
            Logger.network.error("\(name, privacy: .public) \(path) got a response that is not HTTP")
            throw GitHubError("Unexpected response from GitHub", status: 0)
        }
        guard (200..<300).contains(http.statusCode)
            || (notModified && http.statusCode == 304)
            || allowedStatuses.contains(http.statusCode)
        else {
            struct Failure: Decodable { var message: String? }
            let message = (try? JSONDecoder().decode(Failure.self, from: data))?.message
            let outcome = "\(http.statusCode) in \(elapsed) ms"
            Logger.network.error("\(name, privacy: .public) \(path) \(outcome, privacy: .public): \(message ?? "")")
            throw GitHubError(
                message ?? "GitHub request failed (\(http.statusCode))",
                status: http.statusCode,
                retryAfter: Self.retryAfter(from: http)
            )
        }
        let outcome = "\(http.statusCode) in \(elapsed) ms, \(data.count) bytes"
        Logger.network.info("\(name, privacy: .public) \(path) \(outcome, privacy: .public)")
        return (data, http)
    }

    /// `path` is everything after the host, already percent-encoded.
    func restRaw(
        _ path: String,
        accept: String = "application/vnd.github+json",
        apiVersion: String = defaultAPIVersion,
        keep: Bool = true
    ) async throws -> (Data, HTTPURLResponse) {
        guard let url = URL(string: path, relativeTo: api) else {
            throw GitHubError("Invalid request path", status: 400)
        }
        return try await send(request(url, accept: accept, apiVersion: apiVersion), keep: keep)
    }

    /// Asks whether what a REST endpoint answers has changed since `etag`, without keeping it. GitHub doesn't count
    /// an answer that nothing changed against the rate limit.
    public func changed(_ path: String, since etag: String?) async throws -> Changed {
        if policy == .cacheOnly { throw NotKept() }
        guard let url = URL(string: path, relativeTo: api) else {
            throw GitHubError("Invalid request path", status: 400)
        }
        var request = request(url, accept: "application/vnd.github+json")
        // URLSession would otherwise answer a 304 from its own cache, hiding whether anything changed.
        request.cachePolicy = .reloadIgnoringLocalCacheData
        if let etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        let (_, response) = try await fetch(request, name: "GET", path: url.path(), notModified: true)
        let pollInterval = (response.value(forHTTPHeaderField: "X-Poll-Interval")).flatMap { Int($0) }
        if response.statusCode == 304 { return Changed(etag: etag, changed: false, pollInterval: pollInterval) }
        return Changed(etag: response.value(forHTTPHeaderField: "ETag"), changed: true, pollInterval: pollInterval)
    }

    func rest<T: Decodable>(_ path: String, as type: T.Type = T.self) async throws -> T {
        let (data, _) = try await restRaw(path)
        do {
            return try Self.decoder.decode(T.self, from: data)
        } catch {
            Logger.network.error("Could not read GitHub's answer to GET \(path): \(error)")
            throw error
        }
    }

    /// Sends a REST write (`POST`, `DELETE`, `PATCH`, `PUT`) with a JSON object body. Writes are never cached.
    func restMutate(_ method: String, _ path: String, body: [String: JSON]) async throws {
        _ = try await restMutateRaw(method, path, body: body)
    }

    /// Sends a REST write and returns its raw body and HTTP response, optionally allowing specific non-2xx statuses
    /// (such as `409` on `merge-async`, which returns the UUID of an already-pending merge request).
    func restMutateRaw(
        _ method: String,
        _ path: String,
        body: [String: JSON],
        apiVersion: String = defaultAPIVersion,
        allowedStatuses: Set<Int> = []
    ) async throws -> (Data, HTTPURLResponse) {
        if policy == .cacheOnly { throw NotKept() }
        guard let url = URL(string: path, relativeTo: api) else {
            throw GitHubError("Invalid request path", status: 400)
        }
        var request = request(url, accept: "application/vnd.github+json", apiVersion: apiVersion)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        request.timeoutInterval = 20
        return try await fetch(
            request,
            name: method,
            path: url.path(percentEncoded: false),
            allowedStatuses: allowedStatuses
        )
    }

    /// Sends a binary POST request (never cached), such as uploading an image attachment.
    func postBinary(
        _ url: URL,
        accept: String = "application/json",
        contentType: String,
        data: Data,
        timeout: TimeInterval = 60
    ) async throws -> (Data, HTTPURLResponse) {
        var request = request(url, accept: accept)
        request.httpMethod = "POST"
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        request.httpBody = data
        request.timeoutInterval = timeout
        return try await send(request, keep: false)
    }

    /// `allowMissing` returns what GitHub found when the only errors are nodes it could not find.
    func graphql<T: Decodable>(
        _ query: String, variables: [String: JSON] = [:], as type: T.Type = T.self, allowMissing: Bool = false
    ) async throws -> T {
        var request = request(api.appendingPathComponent("graphql"), accept: "application/json")
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try Self.graphqlBody(query, variables: variables)

        let isMutation = query.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("mutation")
        // A change already shows as made; one that won't reach GitHub should be taken back soon, not after a minute.
        if isMutation { request.timeoutInterval = 20 }
        let operation = Self.operationName(query)
        let (data, _) = try await send(request, keep: !isMutation, operation: operation)
        let envelope: GraphQLEnvelope<T>
        do {
            envelope = try Self.decoder.decode(GraphQLEnvelope<T>.self, from: data)
        } catch {
            // A failed request can carry partial data that does not fit the expected shape.
            if let failure = (try? JSONDecoder().decode(GraphQLFailures.self, from: data))?.errors?.first {
                throw Self.error(failure, in: operation)
            }
            Logger.network.error("Could not read GitHub's answer to \(operation, privacy: .public): \(error)")
            throw error
        }
        // Any other error is treated as failure: partial data would silently show an incomplete pull request.
        let missingOnly = allowMissing && envelope.data != nil && envelope.errors?.allSatisfy { $0.type == "NOT_FOUND" } == true
        if !missingOnly, let failure = envelope.errors?.first { throw Self.error(failure, in: operation) }
        guard let result = envelope.data else {
            Logger.network.error("\(operation, privacy: .public) returned no data")
            throw GitHubError("GitHub returned no data", status: 502)
        }
        return result
    }

    /// "query PullDetail" for `query PullDetail($owner: String!) { … }`, or just "query" for an unnamed one.
    static func operationName(_ query: String) -> String {
        let head = query.trimmingCharacters(in: .whitespacesAndNewlines).prefix { $0 != "(" && $0 != "{" }
        return head.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Keys are sorted because the body is part of the cache key, and dictionary order changes with every launch.
    static func graphqlBody(_ query: String, variables: [String: JSON]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(GraphQLBody(query: query, variables: variables))
    }

    private static func error(_ failure: GraphQLFailure, in operation: String) -> GitHubError {
        let type = failure.type ?? "an error"
        Logger.network.error("\(operation, privacy: .public) returned \(type, privacy: .public): \(failure.message)")
        let status =
            switch failure.type {
            case "NOT_FOUND": 404
            case "FORBIDDEN": 403
            default: 422
            }
        return GitHubError(failure.message, status: status)
    }

    /// Percent-encodes a repository path, keeping its slashes.
    static func encodePath(_ path: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return path.split(separator: "/", omittingEmptySubsequences: false)
            .map { $0.addingPercentEncoding(withAllowedCharacters: allowed) ?? String($0) }
            .joined(separator: "/")
    }

    private static func encodeQueryValue(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~/")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    /// Fetches raw bytes for a repository file via the Contents API (`Accept: application/vnd.github.raw+json`).
    /// Immutable commit SHAs are served cache-first from `ResponseCache`; slashed branch names are resolved
    /// across candidate `(ref, path)` splits on 404.
    public func rawFile(_ target: GitHubRepoImageURL) async throws -> (data: Data, contentType: String?) {
        let client = target.isCommitSHA ? with(.cacheFirst) : self
        let splits = target.candidateSplits()
        var lastError: Error?
        for (index, split) in splits.enumerated() {
            let encodedPath = Self.encodePath(split.path)
            let encodedRef = Self.encodeQueryValue(split.ref)
            let path = "/repos/\(target.owner)/\(target.repo)/contents/\(encodedPath)?ref=\(encodedRef)"
            do {
                let (data, http) = try await client.restRaw(
                    path,
                    accept: "application/vnd.github.raw+json",
                    keep: target.isCommitSHA
                )
                return (data, http.value(forHTTPHeaderField: "Content-Type"))
            } catch let error as GitHubError where error.status == 404 && index + 1 < splits.count {
                lastError = error
                continue
            }
        }
        throw lastError ?? GitHubError("Not found", status: 404)
    }
}
