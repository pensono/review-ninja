import Foundation

/// What part of a file a message to Cursor refers to.
public enum CursorChatTarget: Sendable, Equatable {
    case file
    case lines(start: Int, end: Int, side: DiffSide, lines: [String])
}

/// How Cursor accepted a message sent to an existing chat.
public enum CursorChatDelivery: String, Sendable, Equatable {
    case started
    case steered
    case queued
}

public enum CursorChatError: Error, LocalizedError, Equatable, Sendable {
    case invalidSession
    case invalidResponse
    case bridgeUnavailable
    case api(status: Int, code: String?, message: String)

    public var errorDescription: String? {
        switch self {
        case .invalidSession: "This session is not a Grok Build Cloud Agent."
        case .invalidResponse: "Grok Build returned an unexpected response."
        case .bridgeUnavailable: "Grok Build Desktop Bridge is not running."
        case .api(_, _, let message): message
        }
    }
}

/// Formatting and sending diff feedback directly to existing Cursor chats:
/// - Cloud Agents (`bc-*`) via `POST https://api.cursor.com/v1/agents/{id}/runs`
/// - Local Desktop chats via `CursorDesktopBridge` (`~/.cursor/desktop-bridge/*.json`)
public enum CursorChat {
    private static let defaultBaseURL = URL(string: "https://api.cursor.com")!

    /// Formats a diff selection and reply into a concise prompt for Cursor.
    public static func formatMessage(
        path: String,
        target: CursorChatTarget,
        reply: String,
        pull: PullRef? = nil
    ) -> String {
        let trimmedReply = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        let header = formatHeader(path: path, target: target, pull: pull)
        switch target {
        case .file:
            return "\(header)\n\n\(trimmedReply)"
        case .lines(_, _, _, let lines):
            guard !lines.isEmpty else { return "\(header)\n\n\(trimmedReply)" }
            let body = fenced(lines.joined(separator: "\n"))
            return "\(header)\n\(body)\n\n\(trimmedReply)"
        }
    }

    /// Sends a follow-up message directly to a Cursor Cloud Agent (`bc-*`) via `POST /v1/agents/{id}/runs`.
    /// If another run is currently active (`409 agent_busy`), automatically retries with `delivery: "steer"`.
    public static func sendToCloudAgent(
        id: String,
        text: String,
        apiKey: String,
        baseURL: URL? = nil,
        transport: (@Sendable (URLRequest) async throws -> (Data, HTTPURLResponse))? = nil
    ) async throws -> CursorChatDelivery {
        let send = transport ?? Self.urlSessionTransport
        guard id.hasPrefix("bc-") else { throw CursorChatError.invalidSession }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw CursorChatError.api(status: 400, code: "validation_error", message: "Message cannot be empty.")
        }

        let endpoint = (baseURL ?? defaultBaseURL)
            .appendingPathComponent("v1")
            .appendingPathComponent("agents")
            .appendingPathComponent(id)
            .appendingPathComponent("runs")

        let first = try await postRun(
            endpoint: endpoint, apiKey: apiKey,
            body: RunRequest(prompt: .init(text: trimmed), delivery: nil),
            transport: send)
        if (200..<300).contains(first.response.statusCode) {
            return .started
        }

        let firstError = parseError(data: first.data, status: first.response.statusCode)
        if first.response.statusCode == 409, firstError.code == "agent_busy" {
            let steered = try await postRun(
                endpoint: endpoint, apiKey: apiKey,
                body: RunRequest(prompt: .init(text: trimmed), delivery: "steer"),
                transport: send)
            if (200..<300).contains(steered.response.statusCode) {
                if let parsed = try? JSONDecoder().decode(SteerResponse.self, from: steered.data),
                    let delivery = CursorChatDelivery(rawValue: parsed.delivery)
                {
                    return delivery
                }
                return .steered
            }
            let steerError = parseError(data: steered.data, status: steered.response.statusCode)
            throw CursorChatError.api(
                status: steered.response.statusCode, code: steerError.code, message: steerError.message)
        }

        throw CursorChatError.api(
            status: first.response.statusCode, code: firstError.code, message: firstError.message)
    }

    // MARK: Internals

    private struct RunRequest: Encodable {
        struct Prompt: Encodable {
            let text: String
        }
        let prompt: Prompt
        let delivery: String?
    }

    private struct SteerResponse: Decodable {
        let delivery: String
    }

    private struct ErrorEnvelope: Decodable {
        struct Inner: Decodable {
            let code: String?
            let message: String?
        }
        let error: Inner?
        let code: String?
        let message: String?
    }

    private static func postRun(
        endpoint: URL,
        apiKey: String,
        body: RunRequest,
        transport: @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
    ) async throws -> (data: Data, response: HTTPURLResponse) {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(body)
        return try await transport(request)
    }

    private static func urlSessionTransport(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw CursorChatError.invalidResponse }
        return (data, http)
    }

    private static func parseError(data: Data, status: Int) -> (code: String?, message: String) {
        if let envelope = try? JSONDecoder().decode(ErrorEnvelope.self, from: data) {
            let code = envelope.error?.code ?? envelope.code
            if let message = envelope.error?.message ?? envelope.message, !message.isEmpty {
                return (code, message)
            }
            return (code, "Grok Build returned HTTP \(status)")
        }
        return (nil, "Grok Build returned HTTP \(status)")
    }

    private static func formatHeader(path: String, target: CursorChatTarget, pull: PullRef?) -> String {
        let location: String
        let sideNote: String
        switch target {
        case .file:
            location = path
            sideNote = ""
        case .lines(let start, let end, let side, _):
            location = start != end ? "\(path):\(start)-\(end)" : "\(path):\(end)"
            sideNote = side == .left ? " (removed)" : ""
        }
        let pullNote = pull.map { " on \($0.description)" } ?? ""
        return "In `\(location)`\(sideNote)\(pullNote):"
    }

    private static func fenced(_ code: String) -> String {
        var longest = 0
        var run = 0
        for ch in code {
            if ch == "`" {
                run += 1
                if run > longest { longest = run }
            } else {
                run = 0
            }
        }
        let fence = String(repeating: "`", count: max(3, longest + 1))
        return "\(fence)\n\(code)\n\(fence)"
    }
}
