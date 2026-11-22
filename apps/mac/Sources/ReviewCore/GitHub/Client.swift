import Foundation

public struct GitHubError: Error, LocalizedError, Equatable, Sendable {
    public var message: String
    /// HTTP status, or the closest equivalent for a GraphQL error.
    public var status: Int

    public init(_ message: String, status: Int) {
        self.message = message
        self.status = status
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

/// Talks to GitHub's REST and GraphQL APIs on behalf of one user.
public struct GitHubClient: Sendable {
    private let token: String
    private let session: URLSession
    private let api = URL(string: "https://api.github.com")!

    public init(token: String, session: URLSession = .shared) {
        self.token = token
        self.session = session
    }

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    private func request(_ url: URL, accept: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("review-ninja", forHTTPHeaderField: "User-Agent")
        return request
    }

    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError where error.code != .cancelled {
            throw GitHubError("Could not reach GitHub: \(error.localizedDescription)", status: 0)
        }
        guard let http = response as? HTTPURLResponse else {
            throw GitHubError("Unexpected response from GitHub", status: 0)
        }
        guard (200..<300).contains(http.statusCode) else {
            struct Failure: Decodable { var message: String? }
            let message = (try? JSONDecoder().decode(Failure.self, from: data))?.message
            throw GitHubError(
                message ?? "GitHub request failed (\(http.statusCode))", status: http.statusCode)
        }
        return (data, http)
    }

    /// `path` is everything after the host, already percent-encoded.
    func restRaw(_ path: String, accept: String = "application/vnd.github+json") async throws -> (
        Data, HTTPURLResponse
    ) {
        guard let url = URL(string: path, relativeTo: api) else {
            throw GitHubError("Invalid request path", status: 400)
        }
        return try await send(request(url, accept: accept))
    }

    func rest<T: Decodable>(_ path: String, as type: T.Type = T.self) async throws -> T {
        let (data, _) = try await restRaw(path)
        return try Self.decoder.decode(T.self, from: data)
    }

    /// `allowMissing` returns what GitHub found when the only errors are nodes it could not find.
    func graphql<T: Decodable>(
        _ query: String, variables: [String: JSON] = [:], as type: T.Type = T.self, allowMissing: Bool = false
    ) async throws -> T {
        var request = request(api.appendingPathComponent("graphql"), accept: "application/json")
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(GraphQLBody(query: query, variables: variables))

        let (data, _) = try await send(request)
        let envelope: GraphQLEnvelope<T>
        do {
            envelope = try Self.decoder.decode(GraphQLEnvelope<T>.self, from: data)
        } catch {
            // A failed request can carry partial data that does not fit the expected shape.
            if let failure = (try? JSONDecoder().decode(GraphQLFailures.self, from: data))?.errors?.first {
                throw Self.error(failure.message, type: failure.type)
            }
            throw error
        }
        // Any other error is treated as failure: partial data would silently show an incomplete pull request.
        let missingOnly = allowMissing && envelope.data != nil && envelope.errors?.allSatisfy { $0.type == "NOT_FOUND" } == true
        if !missingOnly, let failure = envelope.errors?.first { throw Self.error(failure.message, type: failure.type) }
        guard let result = envelope.data else { throw GitHubError("GitHub returned no data", status: 502) }
        return result
    }

    private static func error(_ message: String, type: String?) -> GitHubError {
        let status =
            switch type {
            case "NOT_FOUND": 404
            case "FORBIDDEN": 403
            default: 422
            }
        return GitHubError(message, status: status)
    }

    /// Percent-encodes a repository path, keeping its slashes.
    static func encodePath(_ path: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return path.split(separator: "/", omittingEmptySubsequences: false)
            .map { $0.addingPercentEncoding(withAllowedCharacters: allowed) ?? String($0) }
            .joined(separator: "/")
    }
}
