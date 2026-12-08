import Darwin
import Foundation

/// A live Cursor Desktop Bridge instance advertised in `~/.cursor/desktop-bridge/*.json`.
public struct CursorDesktopBridgeEndpoint: Codable, Sendable, Equatable {
    public let protocolVersion: Int
    public let pid: Int32
    public let socketPath: String
    public let token: String
    public let appName: String?
    public let appVersion: String?
    public let userDataDir: String?
    public let createdAt: Double?

    public init(
        protocolVersion: Int = 1,
        pid: Int32,
        socketPath: String,
        token: String,
        appName: String? = nil,
        appVersion: String? = nil,
        userDataDir: String? = nil,
        createdAt: Double? = nil
    ) {
        self.protocolVersion = protocolVersion
        self.pid = pid
        self.socketPath = socketPath
        self.token = token
        self.appName = appName
        self.appVersion = appVersion
        self.userDataDir = userDataDir
        self.createdAt = createdAt
    }
}

/// Client for Cursor's local Desktop Bridge (`~/.cursor/desktop-bridge/*.json`), which delivers messages
/// directly to existing Cursor Desktop chat threads over a local Unix-domain HTTP socket.
public enum CursorDesktopBridge {
    /// Maximum text byte length accepted by Cursor's Desktop Bridge (`256 KiB`).
    public static let maxTextBytes = 256 * 1024

    /// Where Cursor writes bridge discovery files; `CURSOR_DESKTOP_BRIDGE_DIR` overrides the default.
    public static func defaultDirectory(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        if let override = environment["CURSOR_DESKTOP_BRIDGE_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: override)
        }
        return home.appendingPathComponent(".cursor/desktop-bridge", isDirectory: true)
    }

    /// Lists live Desktop Bridge endpoints, newest first, filtering out stale PIDs or missing sockets.
    public static func discover(
        in directory: URL = defaultDirectory(),
        isProcessAlive: ((Int32) -> Bool)? = nil
    ) -> [CursorDesktopBridgeEndpoint] {
        let checkAlive = isProcessAlive ?? Self.processAlive
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let decoder = JSONDecoder()
        var found: [CursorDesktopBridgeEndpoint] = []
        for url in entries where url.pathExtension == "json" {
            guard let data = try? Data(contentsOf: url),
                let endpoint = try? decoder.decode(CursorDesktopBridgeEndpoint.self, from: data),
                endpoint.protocolVersion == 1,
                !endpoint.socketPath.isEmpty,
                !endpoint.token.isEmpty,
                endpoint.pid > 0,
                checkAlive(endpoint.pid),
                fm.fileExists(atPath: endpoint.socketPath)
            else {
                continue
            }
            found.append(endpoint)
        }
        return found.sorted { ($0.createdAt ?? 0) > ($1.createdAt ?? 0) }
    }

    /// Sends a message directly into an existing Cursor Desktop thread (`composerId`).
    /// Tries all live bridge instances (newest first) until one recognizes `threadId`.
    public static func sendMessage(
        threadId: String,
        text: String,
        in directory: URL = defaultDirectory(),
        isProcessAlive: ((Int32) -> Bool)? = nil
    ) async throws -> CursorChatDelivery {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw CursorChatError.api(status: 400, code: "validation_error", message: "Message cannot be empty.")
        }
        guard trimmed.utf8.count <= maxTextBytes else {
            throw CursorChatError.api(
                status: 413, code: "request_too_large", message: "Message exceeds Grok Build's 256 KB limit.")
        }
        let endpoints = discover(in: directory, isProcessAlive: isProcessAlive)
        guard !endpoints.isEmpty else {
            throw CursorChatError.bridgeUnavailable
        }

        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var lastError: CursorChatError?
                for endpoint in endpoints {
                    do {
                        let response = try sendOnce(endpoint: endpoint, threadId: threadId, text: trimmed)
                        switch response.status {
                        case "submitted":
                            continuation.resume(returning: .started)
                            return
                        case "queued":
                            continuation.resume(returning: .queued)
                            return
                        case "unknown-thread":
                            continue
                        case "not-sendable":
                            continuation.resume(
                                throwing: CursorChatError.api(
                                    status: 400, code: "not-sendable",
                                    message: response.reason ?? "This chat cannot accept messages."))
                            return
                        case "timeout":
                            continuation.resume(
                                throwing: CursorChatError.api(
                                    status: 504, code: "timeout", message: "Grok Build timed out handling the message."))
                            return
                        case "error":
                            lastError = CursorChatError.api(
                                status: 500, code: "error",
                                message: response.message ?? "Grok Build Desktop Bridge failed.")
                        default:
                            continuation.resume(throwing: CursorChatError.invalidResponse)
                            return
                        }
                    } catch let error as CursorChatError {
                        lastError = error
                        if case .api(let status, let code, _) = error, status == 400 || code == "not-sendable" {
                            continuation.resume(throwing: error)
                            return
                        }
                    } catch {
                        continuation.resume(throwing: error)
                        return
                    }
                }
                if let lastError {
                    continuation.resume(throwing: lastError)
                } else {
                    continuation.resume(
                        throwing: CursorChatError.api(
                            status: 404, code: "unknown-thread", message: "This chat isn't open in Grok Build."))
                }
            }
        }
    }

    // MARK: Unix socket HTTP/1.1 transport

    private struct SendPayload: Encodable {
        let type = "sendMessage"
        let threadId: String
        let text: String
    }

    private struct BridgeResponse: Decodable {
        let status: String?
        let reason: String?
        let message: String?
        let error: String?
    }

    private static func sendOnce(
        endpoint: CursorDesktopBridgeEndpoint,
        threadId: String,
        text: String
    ) throws -> BridgeResponse {
        let body = try JSONEncoder().encode(SendPayload(threadId: threadId, text: text))
        let raw = try postUnixHTTP(socketPath: endpoint.socketPath, token: endpoint.token, body: body)
        let parsed = try parseHTTPResponse(raw)
        let decoded = try? JSONDecoder().decode(BridgeResponse.self, from: parsed.body)
        if !(200..<300).contains(parsed.status) {
            let message = decoded?.message ?? decoded?.error ?? "Grok Build Desktop Bridge returned HTTP \(parsed.status)"
            throw CursorChatError.api(status: parsed.status, code: decoded?.error, message: message)
        }
        guard let decoded else { throw CursorChatError.invalidResponse }
        return decoded
    }

    private static func postUnixHTTP(socketPath: String, token: String, body: Data) throws -> Data {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw CursorChatError.api(status: 500, code: "socket", message: "Could not open Grok Build Desktop Bridge socket.")
        }
        defer { Darwin.close(fd) }

        var noSigPipe: Int32 = 1
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: 15, tv_usec: 0)
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard pathBytes.count < maxLen else {
            throw CursorChatError.api(status: 500, code: "socket", message: "Grok Build Desktop Bridge socket path is too long.")
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { buffer in
            for (index, byte) in pathBytes.enumerated() {
                buffer[index] = byte
            }
            buffer[pathBytes.count] = 0
        }

        let addrLen = socklen_t(MemoryLayout.size(ofValue: addr))
        let connected = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, addrLen)
            }
        }
        guard connected == 0 else {
            throw CursorChatError.bridgeUnavailable
        }

        let headers =
            "POST / HTTP/1.1\r\n"
            + "Host: localhost\r\n"
            + "Authorization: Bearer \(token)\r\n"
            + "Content-Type: application/json\r\n"
            + "Content-Length: \(body.count)\r\n"
            + "Connection: close\r\n\r\n"
        var payload = Data(headers.utf8)
        payload.append(body)

        try payload.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var offset = 0
            while offset < rawBuffer.count {
                let written = Darwin.write(fd, base.advanced(by: offset), rawBuffer.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw CursorChatError.api(status: 500, code: "write", message: "Failed writing to Grok Build Desktop Bridge.")
                }
                offset += written
            }
        }

        var response = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = Darwin.read(fd, &chunk, chunk.count)
            if count > 0 {
                response.append(contentsOf: chunk[0..<count])
            } else if count == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                throw CursorChatError.api(status: 500, code: "read", message: "Failed reading from Grok Build Desktop Bridge.")
            }
        }
        return response
    }

    static func parseHTTPResponse(_ data: Data) throws -> (status: Int, body: Data) {
        let separator = Data("\r\n\r\n".utf8)
        guard let range = data.range(of: separator) else { throw CursorChatError.invalidResponse }
        guard let head = String(data: data[..<range.lowerBound], encoding: .utf8) else {
            throw CursorChatError.invalidResponse
        }
        let lines = head.components(separatedBy: "\r\n")
        guard let statusLine = lines.first else { throw CursorChatError.invalidResponse }
        let parts = statusLine.split(separator: " ", maxSplits: 2)
        guard parts.count >= 2, let status = Int(parts[1]) else { throw CursorChatError.invalidResponse }

        var chunked = false
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces).lowercased()
                if name == "transfer-encoding" && value.contains("chunked") { chunked = true }
            }
        }

        let rawBody = Data(data[range.upperBound...])
        return (status, chunked ? decodeChunked(rawBody) : rawBody)
    }

    private static func decodeChunked(_ data: Data) -> Data {
        var out = Data()
        var index = data.startIndex
        let crlf = Data("\r\n".utf8)
        while index < data.endIndex {
            guard let lineEnd = data.range(of: crlf, in: index..<data.endIndex) else { break }
            guard let sizeLine = String(data: data[index..<lineEnd.lowerBound], encoding: .utf8) else { break }
            let hex = sizeLine.split(separator: ";", maxSplits: 1).first?.trimmingCharacters(in: .whitespaces) ?? ""
            guard let size = Int(hex, radix: 16) else { break }
            if size == 0 { break }
            let chunkStart = lineEnd.upperBound
            let chunkEnd = data.index(chunkStart, offsetBy: size, limitedBy: data.endIndex) ?? data.endIndex
            out.append(data[chunkStart..<chunkEnd])
            index = data.index(chunkEnd, offsetBy: 2, limitedBy: data.endIndex) ?? data.endIndex
        }
        return out
    }

    private static func processAlive(_ pid: Int32) -> Bool {
        if Darwin.kill(pid, 0) == 0 { return true }
        return errno == EPERM
    }
}
