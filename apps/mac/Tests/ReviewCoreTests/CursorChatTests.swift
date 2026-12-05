import Darwin
import Foundation
import ReviewCore
import Testing

@Suite
struct CursorChatTests {
    @Test func formatsLinesRemovedSideFileAndPullContext() {
        let pull = PullRef(owner: "acme", repo: "app", number: 42)
        let ranged = CursorChat.formatMessage(
            path: "src/foo.ts",
            target: .lines(start: 10, end: 12, side: .right, lines: ["const a = 1;", "const b = 2;"]),
            reply: "  Rename these variables.  ",
            pull: pull)
        #expect(
            ranged == """
                In `src/foo.ts:10-12` on acme/app#42:
                ```
                const a = 1;
                const b = 2;
                ```

                Rename these variables.
                """)

        let removed = CursorChat.formatMessage(
            path: "src/foo.ts",
            target: .lines(start: 5, end: 5, side: .left, lines: ["oldCall()"]),
            reply: "Why was this removed?")
        #expect(
            removed == """
                In `src/foo.ts:5` (removed):
                ```
                oldCall()
                ```

                Why was this removed?
                """)

        let fileOnly = CursorChat.formatMessage(path: "README.md", target: .file, reply: "Tighten the intro.")
        #expect(fileOnly == "In `README.md`:\n\nTighten the intro.")
    }

    @Test func usesLongerFenceWhenSnippetContainsTripleBackticks() {
        let message = CursorChat.formatMessage(
            path: "docs.md",
            target: .lines(start: 1, end: 3, side: .right, lines: ["```ts", "x()", "```"]),
            reply: "Fix the example.")
        #expect(message.contains("````\n```ts\nx()\n```\n````"))
    }

    @Test func sendToCloudAgentStartsRunAndSteersWhenBusy() async throws {
        actor Recorder {
            var requests: [URLRequest] = []
            func append(_ req: URLRequest) { requests.append(req) }
        }

        // Ordinary 201 Created
        let recorder1 = Recorder()
        let delivery1 = try await CursorChat.sendToCloudAgent(
            id: "bc-00000000-0000-0000-0000-000000000001",
            text: "Please add a test",
            apiKey: "secret-key",
            baseURL: URL(string: "https://api.example.test")!
        ) { request in
            await recorder1.append(request)
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 201, httpVersion: nil, headerFields: nil)!
            return (Data(#"{"run":{"id":"run-1","status":"CREATING"}}"#.utf8), response)
        }
        #expect(delivery1 == .started)
        let sent1 = await recorder1.requests
        #expect(sent1.count == 1)
        #expect(sent1[0].url?.absoluteString == "https://api.example.test/v1/agents/bc-00000000-0000-0000-0000-000000000001/runs")
        #expect(sent1[0].value(forHTTPHeaderField: "Authorization") == "Bearer secret-key")

        // 409 agent_busy -> automatic retry with delivery: "steer" -> 202 Accepted
        let recorder2 = Recorder()
        let delivery2 = try await CursorChat.sendToCloudAgent(
            id: "bc-00000000-0000-0000-0000-000000000002",
            text: "Cover nil input too",
            apiKey: "secret-key",
            baseURL: URL(string: "https://api.example.test")!
        ) { request in
            await recorder2.append(request)
            let count = await recorder2.requests.count
            if count == 1 {
                let response = HTTPURLResponse(
                    url: request.url!, statusCode: 409, httpVersion: nil, headerFields: nil)!
                return (Data(#"{"error":{"code":"agent_busy","message":"Agent is running"}}"#.utf8), response)
            }
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 202, httpVersion: nil, headerFields: nil)!
            return (Data(#"{"delivery":"steered","runId":"run-2"}"#.utf8), response)
        }
        #expect(delivery2 == .steered)
        let sent2 = await recorder2.requests
        #expect(sent2.count == 2)
        let retryBody = try #require(sent2[1].httpBody.flatMap { String(data: $0, encoding: .utf8) })
        #expect(retryBody.contains(#""delivery":"steer""#))
    }

    @Test func sendToCloudAgentSurfacesAuthAndRejectsLocalIDs() async {
        await #expect(throws: CursorChatError.invalidSession) {
            _ = try await CursorChat.sendToCloudAgent(id: "local-uuid", text: "hi", apiKey: "k") { _ in
                fatalError("should not call transport")
            }
        }

        await #expect(
            throws: CursorChatError.api(status: 401, code: "error", message: "Invalid User API Key")
        ) {
            _ = try await CursorChat.sendToCloudAgent(
                id: "bc-00000000-0000-0000-0000-000000000003",
                text: "hi",
                apiKey: "bad"
            ) { request in
                let response = HTTPURLResponse(
                    url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!
                return (Data(#"{"code":"error","message":"Invalid User API Key"}"#.utf8), response)
            }
        }
    }

    @Test func desktopBridgeDiscoversAndSendsOverUnixSocketIncludingChunkedResponses() async throws {
        // Use a short /tmp path so sun_path stays well under macOS's 104-byte limit.
        let dir = URL(fileURLWithPath: "/tmp/rn-bridge-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let socketPath = dir.appendingPathComponent("bridge.sock").path
        let serverFD = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        #expect(serverFD >= 0)
        defer { Darwin.close(serverFD) }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            for (i, b) in socketPath.utf8.enumerated() { buf[i] = b }
        }
        let addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(serverFD, $0, addrLen)
            }
        }
        #expect(bound == 0)
        #expect(Darwin.listen(serverFD, 4) == 0)

        let endpoint = CursorDesktopBridgeEndpoint(
            protocolVersion: 1, pid: getpid(), socketPath: socketPath, token: "tok123", createdAt: 2000)
        try JSONEncoder().encode(endpoint).write(to: dir.appendingPathComponent("cursor.json"))

        // Also write a stale entry whose PID is dead to verify discover() skips it.
        let stale = CursorDesktopBridgeEndpoint(
            protocolVersion: 1, pid: 999_999, socketPath: socketPath, token: "stale", createdAt: 3000)
        try JSONEncoder().encode(stale).write(to: dir.appendingPathComponent("stale.json"))

        let discovered = CursorDesktopBridge.discover(in: dir, isProcessAlive: { $0 == getpid() })
        #expect(discovered == [endpoint])

        var acceptTimeout = timeval(tv_sec: 5, tv_usec: 0)
        _ = Darwin.setsockopt(
            serverFD, SOL_SOCKET, SO_RCVTIMEO, &acceptTimeout, socklen_t(MemoryLayout<timeval>.size))

        // Serve one HTTP/1.1 chunked response on a GCD thread (never block Swift's cooperative pool).
        let received = Box<String>()
        let serverDone = AsyncSignal()
        DispatchQueue.global(qos: .userInitiated).async {
            defer { serverDone.signal() }
            let clientFD = Darwin.accept(serverFD, nil, nil)
            guard clientFD >= 0 else { return }
            defer { Darwin.close(clientFD) }
            var buf = [UInt8](repeating: 0, count: 4096)
            let n = Darwin.read(clientFD, &buf, buf.count)
            if n > 0 {
                received.set(String(decoding: buf[0..<n], as: UTF8.self))
            }
            let json = #"{"status":"queued","threadId":"chat-1","windowId":1,"threadTitle":"Demo"}"#
            let hexLen = String(json.utf8.count, radix: 16)
            let reply =
                "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n"
                + "\(hexLen)\r\n\(json)\r\n0\r\n\r\n"
            _ = reply.withCString { Darwin.write(clientFD, $0, strlen($0)) }
        }

        let delivery = try await CursorDesktopBridge.sendMessage(
            threadId: "chat-1", text: "Fix this bug", in: dir, isProcessAlive: { $0 == getpid() })
        await serverDone.wait()

        #expect(delivery == .queued)
        let rawRequest = received.get() ?? ""
        #expect(rawRequest.contains("Authorization: Bearer tok123"))
        #expect(rawRequest.contains(#""type":"sendMessage""#))
        #expect(rawRequest.contains(#""threadId":"chat-1""#))
        #expect(rawRequest.contains(#""text":"Fix this bug""#))
    }
}

private final class Box<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T?
    func set(_ v: T) { lock.withLock { value = v } }
    func get() -> T? { lock.withLock { value } }
}

private final class AsyncSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var signaled = false
    private var continuation: CheckedContinuation<Void, Never>?

    func signal() {
        let toResume: CheckedContinuation<Void, Never>? = lock.withLock {
            signaled = true
            let cont = continuation
            continuation = nil
            return cont
        }
        toResume?.resume()
    }

    func wait() async {
        await withCheckedContinuation { cont in
            let alreadySignaled: Bool = lock.withLock {
                if signaled { return true }
                continuation = cont
                return false
            }
            if alreadySignaled { cont.resume() }
        }
    }
}
