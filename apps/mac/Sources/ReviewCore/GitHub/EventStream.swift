import CryptoKit
import Foundation
import os

/// Pull request event types supported by GitHub Event Streams (`POST /event-subscriptions`).
///
/// GitHub returns `422 Unprocessable Content` for unknown event types, so only documented pull request event types are
/// subscribed to. Changes outside these types (such as legacy commit statuses, thread resolution, or conversation-tab
/// comments) are still covered by the relaxed ETag and full-refresh backstops.
public enum PullEventType: String, CaseIterable, Codable, Hashable, Sendable {
    case reviewSubmitted = "com.github.pull_request.review.submitted.v1"
    case headChanged = "com.github.pull_request.head.changed.v1"
    case stateChanged = "com.github.pull_request.state.changed.v1"
    case mergeConflict = "com.github.pull_request.merge_conflict.v1"
    case checkSuiteStatusChanged = "com.github.pull_request.check_suite.status.changed.v1"

    public static let pullDefaults: [PullEventType] = Self.allCases
}

/// A GitHub Event Streams subscription for one pull request.
public struct EventSubscription: Equatable, Sendable {
    public let id: String
    public let resourceURL: URL
    public let eventTypes: [String]
    public let createdAt: Date?
    public let expiresAt: Date
    public let eventsURL: URL
    /// True only when GitHub responded `201 Created`, meaning Review Ninja created this subscription.
    /// A `200 OK` response means GitHub reused an existing matching subscription that another tool may own.
    public let createdByClient: Bool

    public init(
        id: String,
        resourceURL: URL,
        eventTypes: [String],
        createdAt: Date? = nil,
        expiresAt: Date,
        eventsURL: URL,
        createdByClient: Bool
    ) {
        self.id = id
        self.resourceURL = resourceURL
        self.eventTypes = eventTypes
        self.createdAt = createdAt
        self.expiresAt = expiresAt
        self.eventsURL = eventsURL
        self.createdByClient = createdByClient
    }
}

/// A thin change notification delivered over a pull request's Event Stream.
public struct PullStreamEvent: Equatable, Sendable {
    public let id: String?
    public let type: String
    public let apiURL: URL?
    public let conclusion: String?

    public init(id: String? = nil, type: String, apiURL: URL? = nil, conclusion: String? = nil) {
        self.id = id
        self.type = type
        self.apiURL = apiURL
        self.conclusion = conclusion
    }
}

/// The reason GitHub closed an Event Stream (`event: github.stream.end`).
public enum StreamEndOutcome: Equatable, Sendable {
    /// The server closed the connection transiently; reopen on the same subscription with backoff.
    case reconnect
    /// The subscription expired or was deleted; recreate it if still needed.
    case subscriptionEnded
    /// An unrecognized server outcome; treat conservatively as a reconnectable close.
    case other(String)

    public init(rawOutcome: String) {
        switch rawOutcome {
        case "reconnect": self = .reconnect
        case "subscription_ended": self = .subscriptionEnded
        default: self = .other(rawOutcome)
        }
    }
}

/// An item emitted by an open GitHub Event Stream.
public enum GitHubStreamEvent: Equatable, Sendable {
    /// The HTTP `200 OK` SSE response headers were received and the stream is live.
    case opened
    /// A pull request change event arrived.
    case change(PullStreamEvent)
    /// GitHub explicitly ended the stream with an outcome directive.
    case ended(StreamEndOutcome)
}

/// A single decoded Server-Sent Events frame.
public struct SSEFrame: Equatable, Sendable {
    public var id: String?
    public var event: String?
    public var data: String

    public init(id: String? = nil, event: String? = nil, data: String) {
        self.id = id
        self.event = event
        self.data = data
    }
}

/// Pure, line-oriented Server-Sent Events parser following the WHATWG SSE framing rules.
///
/// Feed lines verbatim (without trailing `\r` or `\n`), **including empty lines**, because an empty line is the frame
/// delimiter. Comment lines starting with `:` (used by GitHub for <=15 s heartbeats) are ignored.
public struct SSEParser: Sendable {
    private var id: String?
    private var event: String?
    private var dataLines: [String] = []

    public init() {}

    public mutating func feed(line: String) -> SSEFrame? {
        if line.isEmpty {
            return dispatch()
        }
        if line.hasPrefix(":") {
            // Heartbeat or server comment.
            return nil
        }

        let field: Substring
        let value: Substring
        if let colon = line.firstIndex(of: ":") {
            field = line[..<colon]
            var rest = line[line.index(after: colon)...]
            if rest.first == " " {
                rest = rest.dropFirst()
            }
            value = rest
        } else {
            field = line[...]
            value = ""
        }

        switch field {
        case "event":
            event = String(value)
        case "data":
            dataLines.append(String(value))
        case "id":
            if !value.contains("\0") {
                id = String(value)
            }
        default:
            break
        }
        return nil
    }

    /// Flushes any buffered frame on EOF if data was received without a trailing blank line.
    public mutating func finish() -> SSEFrame? {
        dispatch()
    }

    private mutating func dispatch() -> SSEFrame? {
        defer {
            event = nil
            dataLines.removeAll(keepingCapacity: true)
            // Note: per SSE spec `lastEventId` persists across frames unless overwritten,
            // though we clear per-frame id so unrelated frames don't inherit a prior id.
            id = nil
        }
        guard !dataLines.isEmpty || event != nil else { return nil }
        return SSEFrame(id: id, event: event, data: dataLines.joined(separator: "\n"))
    }
}

extension GitHubStreamEvent {
    /// Parses a decoded SSE frame from GitHub Event Streams into a typed stream event.
    public static func parse(_ frame: SSEFrame) -> GitHubStreamEvent? {
        let payloadData = Data(frame.data.utf8)

        if frame.event == "github.stream.end" {
            struct StreamEndPayload: Decodable {
                var outcome: String?
            }
            let outcome = (try? JSONDecoder().decode(StreamEndPayload.self, from: payloadData))?.outcome ?? "reconnect"
            return .ended(StreamEndOutcome(rawOutcome: outcome))
        }

        struct CloudEventPayload: Decodable {
            struct InnerData: Decodable {
                var apiURL: String?
                var conclusion: String?

                enum CodingKeys: String, CodingKey {
                    case apiURL = "api_url"
                    case conclusion
                }
            }

            var id: String?
            var type: String?
            var event: String?
            var apiURL: String?
            var conclusion: String?
            var data: InnerData?

            enum CodingKeys: String, CodingKey {
                case id, type, event, conclusion, data
                case apiURL = "api_url"
            }
        }

        let decoded = try? JSONDecoder().decode(CloudEventPayload.self, from: payloadData)
        let eventType = frame.event ?? decoded?.type ?? decoded?.event
        guard let eventType, !eventType.isEmpty else { return nil }

        let apiURLString = decoded?.data?.apiURL ?? decoded?.apiURL
        let conclusion = decoded?.data?.conclusion ?? decoded?.conclusion
        return .change(
            PullStreamEvent(
                id: frame.id ?? decoded?.id,
                type: eventType,
                apiURL: apiURLString.flatMap(URL.init(string:)),
                conclusion: conclusion
            )
        )
    }
}

// MARK: - GitHubClient Event Streams transport

private struct RawEventSubscription: Decodable {
    var id: String
    var resourceURL: String
    var eventTypes: [String]
    var createdAt: String?
    var expiresAt: String
    var eventsURL: String

    enum CodingKeys: String, CodingKey {
        case id
        case resourceURL = "resource_url"
        case eventTypes = "event_types"
        case createdAt = "created_at"
        case expiresAt = "expires_at"
        case eventsURL = "events_url"
    }

    func toSubscription(createdByClient: Bool) throws -> EventSubscription {
        guard let resource = URL(string: resourceURL), let events = URL(string: eventsURL) else {
            throw GitHubError("GitHub returned an invalid event subscription URL", status: 502)
        }
        guard let expires = Self.parseISO8601(expiresAt) else {
            throw GitHubError("GitHub returned an invalid event subscription expiry", status: 502)
        }
        return EventSubscription(
            id: id,
            resourceURL: resource,
            eventTypes: eventTypes,
            createdAt: createdAt.flatMap(Self.parseISO8601),
            expiresAt: expires,
            eventsURL: events,
            createdByClient: createdByClient
        )
    }

    private static func parseISO8601(_ string: String) -> Date? {
        let withFractional = ISO8601DateFormatter()
        withFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFractional.date(from: string) { return date }

        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: string)
    }
}

private struct RawEventSubscriptionList: Decodable {
    var subscriptions: [RawEventSubscription]
}

extension GitHubClient {
    /// Event Streams is currently available on `github.com` (`https://api.github.com`) only.
    public var supportsEventStreams: Bool {
        api.scheme == Self.defaultAPI.scheme && api.host == Self.defaultAPI.host
    }

    /// A non-reversible fingerprint for scoping persisted owned-subscription IDs to this API host and token.
    public var eventSubscriptionScopeKey: String {
        let digest = SHA256.hash(data: Data("\(api.absoluteString):\(token)".utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// Creates or reuses an Event Streams subscription for a pull request.
    ///
    /// `EventSubscription.createdByClient` is `true` only on HTTP `201 Created`. A `200 OK` response means GitHub
    /// reused an existing identical subscription that may belong to another client and must not be deleted by us.
    public func createEventSubscription(
        for ref: PullRef,
        eventTypes: [PullEventType] = PullEventType.pullDefaults
    ) async throws -> EventSubscription {
        guard supportsEventStreams else {
            throw GitHubError("Event streams are only supported on github.com", status: 403)
        }
        guard let url = URL(string: "/event-subscriptions", relativeTo: api) else {
            throw GitHubError("Invalid request path", status: 400)
        }
        let resourceURL = "https://github.com/\(ref.owner)/\(ref.repo)/pull/\(ref.number)"
        let body: [String: JSON] = [
            "resource_url": .string(resourceURL),
            "event_types": .array(eventTypes.map { .string($0.rawValue) }),
        ]
        var req = request(url, accept: "application/vnd.github+json")
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(body)
        req.timeoutInterval = 20

        let (data, response) = try await send(req, keep: false)
        let raw = try JSONDecoder().decode(RawEventSubscription.self, from: data)
        return try raw.toSubscription(createdByClient: response.statusCode == 201)
    }

    /// Lists active event subscriptions for the authenticated user.
    public func listEventSubscriptions() async throws -> [EventSubscription] {
        guard supportsEventStreams else { return [] }
        let (data, _) = try await restRaw("/event-subscriptions", keep: false)
        let list = try JSONDecoder().decode(RawEventSubscriptionList.self, from: data)
        return try list.subscriptions.map { try $0.toSubscription(createdByClient: false) }
    }

    /// Deletes a subscription by ID. Treating `404` as success keeps cleanup idempotent.
    public func deleteEventSubscription(id: String) async throws {
        guard supportsEventStreams else { return }
        let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        guard let url = URL(string: "/event-subscriptions/\(encoded)", relativeTo: api) else {
            throw GitHubError("Invalid request path", status: 400)
        }
        var req = request(url, accept: "application/vnd.github+json")
        req.httpMethod = "DELETE"
        req.timeoutInterval = 15
        do {
            _ = try await send(req, keep: false)
        } catch let error as GitHubError where error.status == 404 {
            // Already expired or deleted.
        }
    }

    /// Opens an SSE stream on a subscription's `events_url`.
    ///
    /// Reads raw bytes instead of `AsyncBytes.lines` because Foundation's `AsyncLineSequence` skips empty lines,
    /// whereas SSE uses blank lines (`\n\n`) as frame delimiters.
    public func streamEvents(from eventsURL: URL) -> AsyncThrowingStream<GitHubStreamEvent, Error> {
        let allowed = eventsURL.scheme == api.scheme && eventsURL.host == api.host
        let req: URLRequest = {
            var r = request(eventsURL, accept: "text/event-stream")
            r.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
            r.cachePolicy = .reloadIgnoringLocalCacheData
            return r
        }()
        let streamingSession = Self.streamingSession

        return AsyncThrowingStream { continuation in
            let task = Task {
                guard allowed else {
                    continuation.finish(
                        throwing: GitHubError("Refusing to stream events from untrusted host", status: 400)
                    )
                    return
                }
                do {
                    let (bytes, response) = try await streamingSession.bytes(for: req)
                    guard let http = response as? HTTPURLResponse else {
                        continuation.finish(throwing: GitHubError("Unexpected response from GitHub", status: 0))
                        return
                    }
                    guard http.statusCode == 200 else {
                        var errorBytes: [UInt8] = []
                        errorBytes.reserveCapacity(1024)
                        for try await byte in bytes {
                            errorBytes.append(byte)
                            if errorBytes.count >= 16_384 { break }
                        }
                        struct Failure: Decodable { var message: String? }
                        let message = (try? JSONDecoder().decode(Failure.self, from: Data(errorBytes)))?.message
                        continuation.finish(
                            throwing: GitHubError(
                                message ?? "Event stream failed (\(http.statusCode))",
                                status: http.statusCode,
                                retryAfter: Self.retryAfter(from: http)
                            )
                        )
                        return
                    }

                    continuation.yield(.opened)

                    var parser = SSEParser()
                    var lineBytes: [UInt8] = []
                    lineBytes.reserveCapacity(256)

                    for try await byte in bytes {
                        if Task.isCancelled { break }
                        if byte == 0x0A { // '\n'
                            if lineBytes.last == 0x0D { // strip trailing '\r'
                                lineBytes.removeLast()
                            }
                            let line = String(decoding: lineBytes, as: UTF8.self)
                            lineBytes.removeAll(keepingCapacity: true)
                            if let frame = parser.feed(line: line), let event = GitHubStreamEvent.parse(frame) {
                                continuation.yield(event)
                            }
                        } else {
                            lineBytes.append(byte)
                        }
                    }

                    if !lineBytes.isEmpty {
                        if lineBytes.last == 0x0D { lineBytes.removeLast() }
                        let line = String(decoding: lineBytes, as: UTF8.self)
                        if let frame = parser.feed(line: line), let event = GitHubStreamEvent.parse(frame) {
                            continuation.yield(event)
                        }
                    }
                    if let frame = parser.finish(), let event = GitHubStreamEvent.parse(frame) {
                        continuation.yield(event)
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch let error as URLError where error.code == .cancelled {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }

            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }
}
