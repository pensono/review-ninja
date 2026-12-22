import Foundation
import Testing

@testable import ReviewCore

@Suite("MCP preview")
struct FXPreviewTests {
    @Test("Project servers come first; only approved names can connect")
    func discovery() throws {
        let data = Data("""
            {"servers":[
              {"name":"cloud","transport":"http","source":"profile","status":"not_started"},
              {"name":"local","transport":"stdio","source":"project","status":"waiting_for_approval"},
              {"name":"--help","transport":"stdio","source":"project","status":"ready"}
            ]}
            """.utf8)
        let servers = try FXPreview.parseServers(data)
        #expect(servers.map(\.name) == ["local", "cloud"])
        #expect(servers.first?.notice?.contains("fx mcp approve local") == true)
        #expect(servers.last?.notice == nil)
    }

    @Test("Inspect and ask use a current server list and send prompts on stdin")
    func commands() async throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let bin = home.appendingPathComponent(".local/bin")
        let fxHome = home.appendingPathComponent(".fx")
        try files.createDirectory(at: bin, withIntermediateDirectories: true)
        try files.createDirectory(at: fxHome, withIntermediateDirectories: true)
        try #"{"mcpServers":{"fixture":{"type":"http","url":"https://fixture.example/mcp"},"unrelated":{"type":"http","url":"https://other.example/mcp"}}}"#.write(
            to: fxHome.appendingPathComponent("mcp.json"),
            atomically: true,
            encoding: .utf8
        )
        let fx = bin.appendingPathComponent("fx")
        try """
            #!/bin/sh
            test -d .local/bin || exit 1
            case "$1 $2" in
              "mcp list")
                echo '{"servers":[{"name":"fixture","source":"profile","transport":"stdio","status":"not_started"},{"name":"blocked","source":"project","transport":"stdio","status":"waiting_for_approval"}]}' ;;
              "mcp show")
                echo '{"status":"ready","version":"1","tools":[{"name":"echo","description":"Echo text"}]}' ;;
              "ask --stream-events")
                test -n "$FX_HOME" && test -f "$FX_HOME/mcp.json" && test -f "$FX_HOME/settings.json" || exit 1
                case "$(/bin/cat "$FX_HOME/mcp.json")" in *fixture*) ;; *) exit 1 ;; esac
                case "$(/bin/cat "$FX_HOME/mcp.json")" in *unrelated*) exit 1 ;; *) ;; esac
                case "$(/bin/cat "$FX_HOME/settings.json")" in *exa_search*deny*) ;; *) exit 1 ;; esac
                case "$(/bin/cat "$FX_HOME/settings.json")" in *web_fetch*) exit 1 ;; *) ;; esac
                if test "$#" = 3 && test "$3" = --auto; then
                  test "$(/bin/cat)" = '--test prompt' &&
                  echo '{"type":"result","output":"progress","final_output":"done","tool_calls":[{"name":"echo","status":"completed"}]}'
                elif test "$#" = 5 && test "$3" = --auto && test "$4" = --system && test "$5" = "Be concise."; then
                  test "$(/bin/cat)" = '--test prompt' &&
                  echo '{"type":"result","output":"progress","final_output":"done-sys","tool_calls":[{"name":"echo","status":"completed"}]}'
                else
                  exit 1
                fi ;;
              *) exit 1 ;;
            esac
            """.write(to: fx, atomically: true, encoding: .utf8)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fx.path)
        let preview = FXPreview(folder: home.path, environment: ["HOME": home.path])
        await #expect(throws: FXPreview.Failure.self) { try await preview.inspect("blocked") }
        await #expect(throws: FXPreview.Failure.self) { try await preview.ask("other", prompt: "--test prompt") }
        let inspection = try await preview.inspect("fixture")
        #expect(inspection.tools.first?.description == "Echo text")
        let answer = try await preview.ask("fixture", prompt: "--test prompt")
        #expect(answer.text == "done")
        #expect(answer.systemPrompt == nil)
        #expect(answer.calls.first?.name == "echo")
        #expect(answer.calls.first?.status == "completed")
        let customAnswer = try await preview.ask("fixture", prompt: "--test prompt", systemPrompt: "Be concise.")
        #expect(customAnswer.text == "done-sys")
        #expect(customAnswer.systemPrompt == "Be concise.")
    }

    @Test("A nonzero needs_login is actionable; fx login re-inspects the approved HTTP server")
    func login() async throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let bin = home.appendingPathComponent(".local/bin")
        try files.createDirectory(at: bin, withIntermediateDirectories: true)
        let fx = bin.appendingPathComponent("fx")
        try """
            #!/bin/sh
            case "$*" in
              "mcp list --json")
                echo '{"servers":[{"name":"private","source":"profile","transport":"http","status":"needs_login"}]}' ;;
              "mcp login private") : > signed-in ;;
              "mcp show private --json")
                if test ! -f signed-in; then echo '{"status":"needs_login","error":null}'; exit 1; fi
                echo '{"status":"ready","tools":[{"name":"echo"}]}' ;;
              *) exit 1 ;;
            esac
            """.write(to: fx, atomically: true, encoding: .utf8)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fx.path)
        let preview = FXPreview(folder: home.path, environment: ["HOME": home.path])
        let challenge = try await preview.inspect("private")
        #expect(challenge.needsLogin && challenge.endpoint == nil)
        await #expect(throws: FXPreview.Failure.self) { try await preview.login("unknown") }
        let result = try await preview.login("private")
        #expect(!result.needsLogin && result.tools.first?.name == "echo")
    }

    @Test("Deduplicates previews and prefers linked MCP endpoints for the same browser origin")
    func targets() throws {
        let pages = [
            "https://app.vercel.app/", "https://app.vercel.app/v1/mcp?private=abc#test",
            "https://docs.vercel.app/page", "https://x.mcp.localhost/", "https://x.mcp.localhost/docs",
            "https://user@app.vercel.app/", "https://app.vercel.app.example.com/", "http://127.0.0.1:8080/",
        ].map { PreviewPage(label: "app", url: URL(string: $0)!) }
        let targets = FXPreview.Server.previews(pages)
        #expect(targets.map(\.name) == ["https://app.vercel.app/v1/mcp", "https://x.mcp.localhost/", "https://docs.vercel.app/"])
        #expect(FXPreview.Server.browserTarget(pages.first?.url, pages: pages)?.name == "https://app.vercel.app/v1/mcp")
        let route = PortlessSession(hostname: "x.mcp.localhost", url: pages[3].url, label: "app", port: 4621, pid: 123)
        let page = URL(string: "https://x.mcp.localhost/api/mcp")!
        #expect(try FXPreview.transport(page, routes: { [route] }).absoluteString == "http://127.0.0.1:4621/api/mcp")
        #expect(throws: FXPreview.Failure.self) { try FXPreview.transport(page, routes: { [] }) }
        #expect(throws: FXPreview.Failure.self) { try FXPreview.transport(pages[2].url) }
    }

    @Test("Discovered servers use an isolated FX_HOME and stream fx ask directly")
    func previewSession() async throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let bin = home.appendingPathComponent(".local/bin")
        let fxHome = home.appendingPathComponent(".fx")
        try files.createDirectory(at: bin, withIntermediateDirectories: true)
        try files.createDirectory(at: fxHome, withIntermediateDirectories: true)
        try #"{"default_model":"openai/gpt-5"}"#.write(
            to: fxHome.appendingPathComponent("settings.json"),
            atomically: true,
            encoding: .utf8
        )
        let fx = bin.appendingPathComponent("fx")
        try #"""
            #!/bin/sh
            if test "$1" = mcp; then
              test "$3" = preview && test -f "$HOME/.fx/mcp.json" || exit 1
              case "$(/bin/cat "$HOME/.fx/mcp.json")" in
                *example.vercel.app*api*mcp*) echo '{"status":"ready","tools":[{"name":"echo"}]}' ;;
                *vercel.app*mcp*) echo '{"status":"needs_login"}'; exit 1 ;;
                *) exit 1 ;;
              esac
              exit
            fi
            test "$1" = ask && test "$2" = --stream-events && test "$3" = --auto || exit 1
            test -n "$FX_HOME" && test -f "$FX_HOME/mcp.json" && test -f "$FX_HOME/settings.json" || exit 1
            test ! -L "$FX_HOME/settings.json" || exit 1
            case "$(/bin/cat "$FX_HOME/settings.json")" in *default_model*) ;; *) exit 1 ;; esac
            case "$(/bin/cat "$FX_HOME/settings.json")" in *exa_search*deny*) ;; *) exit 1 ;; esac
            case "$(/bin/cat "$FX_HOME/settings.json")" in *web_fetch*) exit 1 ;; *) ;; esac
            case "$(/bin/cat "$FX_HOME/mcp.json")" in *example.vercel.app*api*mcp*) ;; *) exit 1 ;; esac
            test "$REVIEW_NINJA_MCP_TOKEN" = "super-secret-token" || exit 1
            test "$FX_TRACE" = "1" && test "$FX_TRACE_STDERR" = "1" && test "$FX_TRACE_SCOPES" = "sse" || exit 1
            prompt="$(/bin/cat)"
            case "$prompt" in *Prior*Hello*) ;; *) exit 1 ;; esac
            sdir="$FX_HOME/sessions/v2/sess_1"
            /bin/mkdir -p "$sdir/blobs"
            hash="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
            printf '%s' '{"server":"preview","tool":"mcp_preview_echo","result":{"content":[{"type":"text","text":"{\"ok\":true}"}]}}' > "$sdir/blobs/$hash"
            echo '{"type":"turn_start","session_id":"sess_1","model":"openai/gpt-5","provider":"openai"}'
            echo '1797905463114 [sse] event type=reasoning-start bytes=35' >&2
            echo '1797905463116 [sse] event type=reasoning-delta bytes=206' >&2
            echo '1797905463119 [sse] event type=tool-input-start bytes=40' >&2
            printf '%s\n' '{"kind":"item","type":"tool_running","data":{"call_id":"a","tool_name":"mcp_preview_echo","arguments_json":"{\"q\":\"hi\"}"}}' >> "$sdir/log.jsonl"
            echo '{"type":"tool_start","call_id":"a","name":"mcp_preview_echo","target":""}'
            printf '%s\n' '{"kind":"item","type":"assistant","data":{"text":"","provider_replay":{"parts_json":"[{\"type\":\"reasoning\",\"text\":\"Checking echo tool.\"}]"}}}' >> "$sdir/log.jsonl"
            printf '%s\n' "{\"kind\":\"item\",\"type\":\"tool_result\",\"data\":{\"call_id\":\"a\",\"tool_name\":\"mcp_preview_echo\",\"status\":\"success\",\"artifact_ref\":\"result-$hash.txt\"}}" >> "$sdir/log.jsonl"
            echo '{"type":"tool_end","call_id":"a","name":"mcp_preview_echo","status":"completed"}'
            echo '1797905463121 [sse] event type=text-start bytes=30' >&2
            echo '{"type":"text_delta","text":"done"}'
            echo '1797905463141 [sse] event type=finish bytes=100' >&2
            echo '{"type":"result","session_id":"sess_1","final_output":"done","exit_code":0,"model":"openai/gpt-5","usage":{"input_tokens":120,"output_tokens":45}}'
            """#.write(to: fx, atomically: true, encoding: .utf8)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fx.path)
        let preview = FXPreview(folder: home.path, environment: ["HOME": home.path])
        let targets = FXPreview.Server.previews([
            PreviewPage(label: "docs", url: URL(string: "https://docs.vercel.app/")!),
            PreviewPage(label: "app", url: URL(string: "https://example.vercel.app/")!),
        ])
        let protected = try await preview.findServer(in: [targets[0]])
        #expect(protected.needsLogin)
        #expect(protected.endpoint == "https://docs.vercel.app/mcp")
        let result = try await preview.findServer(in: targets)
        let endpoint = try #require(result.endpoint)
        #expect(endpoint == "https://example.vercel.app/api/mcp")
        #expect(!files.fileExists(atPath: home.appendingPathComponent(".fx/mcp.json").path))
        final class StreamCollector: @unchecked Sendable {
            private let lock = NSLock()
            var events: [FXPreview.StreamEvent] = []
            func append(_ event: FXPreview.StreamEvent) {
                lock.lock()
                events.append(event)
                lock.unlock()
            }
        }
        let collector = StreamCollector()
        let answer = try await preview.ask(
            endpoint,
            prompt: "Hello",
            auth: .bearer("super-secret-token"),
            history: [.init(role: "user", text: "Prior question")],
            onEvent: { collector.append($0) }
        )
        #expect(answer.text == "done")
        #expect(answer.thinking == "Checking echo tool.")
        #expect(answer.model == "openai/gpt-5")
        #expect(answer.usage?.inputTokens == 120)
        #expect(answer.usage?.outputTokens == 45)
        #expect(answer.calls.map(\.name) == ["mcp_preview_echo"])
        #expect(answer.calls.first?.status == "completed")
        #expect(answer.calls.first?.server == "preview")
        #expect(answer.calls.first?.tool == "echo")
        #expect(answer.calls.first?.input?.contains("\"q\"") == true)
        #expect(answer.calls.first?.output?.contains("mcp_preview_echo") == true)
        #expect(answer.calls.first?.output?.contains("ok") == true)
        #expect(!answer.debugEvents.isEmpty)
        #expect(answer.debugEvents.allSatisfy { !($0.payload?.contains("super-secret-token") ?? false) })
        let streamedText = collector.events.compactMap { if case .textDelta(let s) = $0 { return s } else { return nil } }.joined()
        let streamedThinking = collector.events.compactMap { if case .thinkingDelta(let s) = $0 { return s } else { return nil } }.joined()
        let streamedStatuses = collector.events.compactMap { if case .toolCall(let c) = $0 { return c.status } else { return nil } }
        let streamedLivePhases = collector.events.compactMap { if case .status(let s) = $0 { return s } else { return nil } }
        let streamedDebugCount = collector.events.filter { if case .debugEvent = $0 { return true } else { return false } }.count
        #expect(streamedText == "done")
        #expect(streamedThinking == "Checking echo tool.")
        #expect(streamedStatuses == ["running", "completed"])
        #expect(streamedLivePhases == ["Thinking…", "Preparing tool call…", "Generating…"])
        #expect(streamedDebugCount == answer.debugEvents.count)
    }

    @Test("Bearer token and custom header auth pass securely to fx inspection and direct fx ask")
    func authMechanisms() async throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let bin = home.appendingPathComponent(".local/bin")
        try files.createDirectory(at: bin, withIntermediateDirectories: true)
        let fx = bin.appendingPathComponent("fx")
        try #"""
            #!/bin/sh
            if test "$1" = mcp; then
              cfg="$(/bin/cat "$HOME/.fx/mcp.json")"
              if test "$REVIEW_NINJA_MCP_TOKEN" = "tok-secret" && printf '%s' "$cfg" | /usr/bin/grep -q '"bearer_token_env":"REVIEW_NINJA_MCP_TOKEN"'; then
                echo '{"status":"ready","tools":[{"name":"bearer_tool"}]}'
                exit
              fi
              if printf '%s' "$cfg" | /usr/bin/grep -q '"X-API-Key":"key-42"'; then
                echo '{"status":"ready","tools":[{"name":"key_tool"}]}'
                exit
              fi
              echo '{"status":"needs_login"}'
              exit 1
            fi
            test "$1" = ask && test "$2" = --stream-events || exit 1
            cfg="$(/bin/cat "$FX_HOME/mcp.json")"
            if test "$REVIEW_NINJA_MCP_TOKEN" = "tok-secret" && printf '%s' "$cfg" | /usr/bin/grep -q '"bearer_token_env":"REVIEW_NINJA_MCP_TOKEN"'; then
              echo '{"type":"result","final_output":"authed","exit_code":0}'
              exit
            fi
            if printf '%s' "$cfg" | /usr/bin/grep -q '"X-API-Key":"key-42"'; then
              echo '{"type":"result","final_output":"authed","exit_code":0}'
              exit
            fi
            exit 1
            """#.write(to: fx, atomically: true, encoding: .utf8)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fx.path)
        let preview = FXPreview(folder: home.path, environment: ["HOME": home.path])

        let bearerInspection = try await preview.inspect("https://example.vercel.app/api/mcp", auth: .bearer("tok-secret"))
        #expect(bearerInspection.tools.first?.name == "bearer_tool")
        let bearerAnswer = try await preview.ask("https://example.vercel.app/api/mcp", prompt: "Hi", auth: .bearer("tok-secret"))
        #expect(bearerAnswer.text == "authed")

        // Authorization: Bearer ... entered as a custom header is normalized to bearer_token_env.
        let normalized = try await preview.inspect(
            "https://example.vercel.app/api/mcp",
            auth: .header(name: "Authorization", value: "Bearer tok-secret")
        )
        #expect(normalized.tools.first?.name == "bearer_tool")

        let keyInspection = try await preview.inspect(
            "https://example.vercel.app/api/mcp",
            auth: .header(name: "X-API-Key", value: "key-42")
        )
        #expect(keyInspection.tools.first?.name == "key_tool")
        let keyAnswer = try await preview.ask(
            "https://example.vercel.app/api/mcp",
            prompt: "Hi",
            auth: .header(name: "X-API-Key", value: "key-42")
        )
        #expect(keyAnswer.text == "authed")

        await #expect(throws: FXPreview.Failure.self) {
            try await preview.inspect("https://example.vercel.app/api/mcp", auth: .header(name: "Bad Header", value: "x"))
        }
        await #expect(throws: FXPreview.Failure.self) {
            try await preview.inspect("https://example.vercel.app/api/mcp", auth: .header(name: "Authorization", value: "Basic abc"))
        }
    }

    @Test("OAuth URL safety rejects private, credentialed, and non-HTTPS remote URLs")
    func oauthURLSafety() {
        #expect(MCPOAuthDiscovery.isSafeOAuthURL(URL(string: "https://auth.example.com/authorize")!, allowLoopback: false))
        #expect(!MCPOAuthDiscovery.isSafeOAuthURL(URL(string: "http://auth.example.com/authorize")!, allowLoopback: false))
        #expect(!MCPOAuthDiscovery.isSafeOAuthURL(URL(string: "https://user:pass@auth.example.com/authorize")!, allowLoopback: false))
        #expect(!MCPOAuthDiscovery.isSafeOAuthURL(URL(string: "https://169.254.169.254/latest/meta-data")!, allowLoopback: false))
        #expect(!MCPOAuthDiscovery.isSafeOAuthURL(URL(string: "https://127.0.0.1/authorize")!, allowLoopback: false))
        #expect(!MCPOAuthDiscovery.isSafeOAuthURL(URL(string: "https://10.0.0.1/authorize")!, allowLoopback: false))
        #expect(MCPOAuthDiscovery.isSafeOAuthURL(URL(string: "http://127.0.0.1:4621/authorize")!, allowLoopback: true))
        #expect(MCPOAuthDiscovery.isSafeOAuthURL(URL(string: "http://branch.app.localhost/authorize")!, allowLoopback: true))
        #expect(!MCPOAuthDiscovery.isSafeOAuthURL(URL(string: "http://169.254.169.254/authorize")!, allowLoopback: true))
    }

    @Test("OAuth autodetection discovers RFC 9728, RFC 8414, OIDC, and direct endpoints without false positives")
    func oauthDiscovery() async throws {
        final class MockProtocol: URLProtocol, @unchecked Sendable {
            nonisolated(unsafe) static var handler: ((URLRequest) -> (Int, [String: String], Data))?

            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

            override func startLoading() {
                guard let url = request.url, let handler = Self.handler else {
                    client?.urlProtocol(self, didFailWithError: URLError(.badURL))
                    return
                }
                let (status, headers, body) = handler(request)
                let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: body)
                client?.urlProtocolDidFinishLoading(self)
            }

            override func stopLoading() {}
        }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        let endpoint = URL(string: "https://app.vercel.app/api/mcp")!

        // 1. RFC 9728 via WWW-Authenticate pointing to an external IdP.
        MockProtocol.handler = { req in
            switch req.url?.absoluteString {
            case "https://app.vercel.app/api/mcp":
                return (
                    401,
                    ["WWW-Authenticate": #"Bearer resource_metadata="https://app.vercel.app/.well-known/oauth-protected-resource/api/mcp", scope="mcp:read""#],
                    Data()
                )
            case "https://app.vercel.app/.well-known/oauth-protected-resource/api/mcp":
                return (
                    200,
                    ["Content-Type": "application/json"],
                    Data(#"{"resource":"https://app.vercel.app/api/mcp","authorization_servers":["https://auth.example.com"]}"#.utf8)
                )
            case "https://auth.example.com/.well-known/oauth-authorization-server":
                return (
                    200,
                    ["Content-Type": "application/json"],
                    Data(#"{"issuer":"https://auth.example.com","authorization_endpoint":"https://auth.example.com/authorize","token_endpoint":"https://auth.example.com/token","registration_endpoint":"https://auth.example.com/register"}"#.utf8)
                )
            default:
                return (404, [:], Data())
            }
        }
        let rfc9728 = try #require(await MCPOAuthDiscovery.detect(publicURL: endpoint, transportURL: endpoint, session: session))
        #expect(rfc9728.source == "RFC 9728")
        #expect(rfc9728.authorizationEndpoint == "https://auth.example.com/authorize")
        #expect(rfc9728.tokenEndpoint == "https://auth.example.com/token")
        #expect(rfc9728.registrationEndpoint == "https://auth.example.com/register")
        #expect(rfc9728.scopes == ["mcp:read"])

        // 2. OIDC fallback under /api/auth/.well-known/openid-configuration.
        MockProtocol.handler = { req in
            if req.url?.absoluteString == "https://app.vercel.app/api/auth/.well-known/openid-configuration" {
                return (
                    200,
                    ["Content-Type": "application/json"],
                    Data(#"{"issuer":"https://app.vercel.app","authorization_endpoint":"https://app.vercel.app/api/auth/oauth2/authorize","token_endpoint":"https://app.vercel.app/api/auth/oauth2/token"}"#.utf8)
                )
            }
            return (404, [:], Data())
        }
        let oidc = try #require(await MCPOAuthDiscovery.detect(publicURL: endpoint, transportURL: endpoint, session: session))
        #expect(oidc.source == "OpenID Connect")
        #expect(oidc.authorizationEndpoint == "https://app.vercel.app/api/auth/oauth2/authorize")

        // 3. Direct fallback verified via RFC 6749 JSON error on /oauth/token.
        MockProtocol.handler = { req in
            if req.url?.absoluteString == "https://app.vercel.app/oauth/token", req.httpMethod == "POST" {
                return (400, ["Content-Type": "application/json"], Data(#"{"error":"invalid_request"}"#.utf8))
            }
            return (404, [:], Data())
        }
        let direct = try #require(await MCPOAuthDiscovery.detect(publicURL: endpoint, transportURL: endpoint, session: session))
        #expect(direct.source == "Direct endpoint")
        #expect(direct.authorizationEndpoint == "https://app.vercel.app/oauth/authorize")
        #expect(direct.tokenEndpoint == "https://app.vercel.app/oauth/token")

        // 4. SPA catch-all returning 200 HTML must not false-positive as OAuth.
        MockProtocol.handler = { _ in
            (200, ["Content-Type": "text/html"], Data("<html><body>Sign in</body></html>".utf8))
        }
        let spa = await MCPOAuthDiscovery.detect(publicURL: endpoint, transportURL: endpoint, session: session)
        #expect(spa == nil)

        // 5. Full PKCE + DCR + loopback callback flow end-to-end.
        MockProtocol.handler = { req in
            if req.url?.absoluteString == "https://auth.example.com/register", req.httpMethod == "POST" {
                return (201, ["Content-Type": "application/json"], Data(#"{"client_id":"dcr-client-1"}"#.utf8))
            }
            if req.url?.absoluteString == "https://auth.example.com/token", req.httpMethod == "POST" {
                return (200, ["Content-Type": "application/json"], Data(#"{"access_token":"oauth-tok-99","token_type":"Bearer"}"#.utf8))
            }
            return (404, [:], Data())
        }
        let flow = try await MCPOAuthFlow.start(publicURL: endpoint, metadata: rfc9728, session: session)
        let components = try #require(URLComponents(url: flow.authorizeURL, resolvingAgainstBaseURL: false))
        let query = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).compactMap { item in
            item.value.map { (item.name, $0) }
        })
        #expect(query["client_id"] == "dcr-client-1")
        #expect(query["code_challenge_method"] == "S256")
        let redirect = try #require(query["redirect_uri"])
        let state = try #require(query["state"])

        async let tokenTask = flow.waitForToken(timeoutSeconds: 10)
        var callbackURL = try #require(URLComponents(string: redirect))
        callbackURL.queryItems = [
            URLQueryItem(name: "code", value: "auth-code-123"),
            URLQueryItem(name: "state", value: state),
        ]
        let (_, callbackResponse) = try await URLSession.shared.data(from: try #require(callbackURL.url))
        #expect((callbackResponse as? HTTPURLResponse)?.statusCode == 200)
        let accessToken = try await tokenTask
        #expect(accessToken == "oauth-tok-99")

        // 6. Missing DCR and no Client ID prompts for a Client ID.
        let noDcr = FXPreview.OAuthMetadata(
            authorizationEndpoint: "https://auth.example.com/authorize",
            tokenEndpoint: "https://auth.example.com/token",
            source: "RFC 8414"
        )
        await #expect(throws: FXPreview.OAuthClientIDRequired.self) {
            _ = try await MCPOAuthFlow.start(publicURL: endpoint, metadata: noDcr, session: session)
        }
    }

    @Test func formURLEncodingAndEmbeddedFxLogin() async throws {
        // Strict application/x-www-form-urlencoded encoding (encodes +, :, /, &, =).
        let encoded = MCPOAuthFlow.formURLEncoded([
            ("code", "abc+123/456="),
            ("redirect_uri", "http://127.0.0.1:54321/callback"),
            ("scope", "openid offline_access"),
        ])
        #expect(encoded == "code=abc%2B123%2F456%3D&redirect_uri=http%3A%2F%2F127.0.0.1%3A54321%2Fcallback&scope=openid%20offline_access")

        // Extracts authorization URL from `fx mcp login --no-browser` output and rejects unsafe schemes.
        let fxOutput = """
            Open this address in a browser and approve:
              http://127.0.0.1:54321/auth/v1/oauth/authorize?response_type=code&client_id=abc&scope=offline_access
            Then paste the address the browser ends on here, or wait if it comes back on its own.
            """
        #expect(
            FXPreview.extractAuthorizeURL(from: fxOutput)?.absoluteString
                == "http://127.0.0.1:54321/auth/v1/oauth/authorize?response_type=code&client_id=abc&scope=offline_access"
        )
        #expect(FXPreview.extractAuthorizeURL(from: "file:///etc/passwd javascript:alert(1)") == nil)

        // Embedded `fx mcp login --no-browser` streams authorizeURL and completes asynchronously.
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let binDir = root.appendingPathComponent(".local/bin")
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        let flag = root.appendingPathComponent("signed-in")
        let release = root.appendingPathComponent("release")
        let script = """
            #!/bin/sh
            case "$1 $2" in
              "mcp list")
                echo '{"servers":[{"name":"sample","source":"profile","transport":"http","status":"needs_login"}]}'
                ;;
              "mcp login")
                test "$3" = "--no-browser" && test "$4" = "sample" || exit 1
                echo "Open this address in a browser and approve:"
                echo "  http://127.0.0.1:54321/auth/v1/oauth/authorize?client_id=sample&state=xyz"
                while [ ! -f "\(release.path)" ]; do sleep 0.05; done
                : > "\(flag.path)"
                ;;
              "mcp show")
                if [ ! -f "\(flag.path)" ]; then
                  echo '{"status":"needs_login","error":null}'
                  exit 1
                fi
                echo '{"status":"ready","tools":[{"name":"search","description":"Search docs"}]}'
                ;;
              *) exit 1 ;;
            esac
            """
        let fxBin = binDir.appendingPathComponent("fx")
        try Data(script.utf8).write(to: fxBin)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fxBin.path)

        let fx = FXPreview(folder: root.path, environment: ["HOME": root.path, "PATH": "/usr/bin:/bin"])
        let session = try await fx.startLogin("sample")
        #expect(session.authorizeURL.absoluteString == "http://127.0.0.1:54321/auth/v1/oauth/authorize?client_id=sample&state=xyz")
        async let completed = session.waitForCompletion()
        try Data().write(to: release)
        let inspection = try await completed
        #expect(!inspection.needsLogin)
        #expect(inspection.tools.map(\.name) == ["search"])
    }

    @Test func mcpURLParsingAndFormatting() {
        #expect(MCPURL.normalizeAddress("mcp://") == MCPURL.serversURL)
        #expect(MCPURL.normalizeAddress("mcp://servers") == MCPURL.serversURL)
        #expect(MCPURL.normalizeAddress("mcp://4cae4d.research.localhost/api/mcp")?.absoluteString == "mcp://4cae4d.research.localhost/api/mcp")
        #expect(MCPURL.normalizeAddress("mcp://https://4cae4d.research.localhost/api/mcp")?.absoluteString == "mcp://4cae4d.research.localhost/api/mcp")
        #expect(MCPURL.normalizeAddress("mcp://fx/sample")?.absoluteString == "mcp://fx/sample")
        #expect(MCPURL.normalizeAddress("https://4cae4d.research.localhost/") == nil)

        #expect(MCPURL.parse(URL(string: "mcp://servers")!) == .servers)
        #expect(MCPURL.parse(URL(string: "mcp://fx/regbase_dev")!) == .configured("regbase_dev"))
        #expect(
            MCPURL.parse(URL(string: "mcp://4cae4d.research.localhost/api/mcp")!)
                == .preview(URL(string: "https://4cae4d.research.localhost/api/mcp")!)
        )
        #expect(
            MCPURL.from(URL(string: "https://4cae4d.research.localhost/dashboard")!).absoluteString
                == "mcp://4cae4d.research.localhost/"
        )
        #expect(MCPURL.title(for: URL(string: "mcp://4cae4d.research.localhost/api/mcp")!) == "MCP · 4cae4d.research.localhost/api/mcp")
        #expect(MCPURL.title(for: URL(string: "mcp://fx/sample")!) == "MCP · sample")
        #expect(MCPURL.title(for: MCPURL.serversURL) == "MCP")
    }

    @Test("fx ask stream events parse MCP tool metadata and redact errors")
    func streamEventsParseToolMetadataAndRedactErrors() async throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let bin = home.appendingPathComponent(".local/bin")
        try files.createDirectory(at: bin, withIntermediateDirectories: true)
        let fx = bin.appendingPathComponent("fx")
        try #"""
            #!/bin/sh
            test "$1" = ask && test "$2" = --stream-events || exit 1
            /bin/cat >/dev/null
            echo '{"type":"tool_start","call_id":"t1","name":"mcp_preview_read_schema","target":"usitc"}'
            printf '%s\n' '{"type":"tool_end","call_id":"t1","name":"mcp_preview_read_schema","status":"completed","output":"USITC Annual Tariff Data\nLine 2"}'
            echo '{"type":"tool_start","call_id":"t2","name":"mcp_preview_read_large"}'
            echo '{"type":"tool_end","call_id":"t2","name":"mcp_preview_read_large","status":"failed","error":"401 Unauthorized Bearer secret-token-999"}'
            echo '{"type":"result","final_output":"ok","exit_code":0}'
            """#.write(to: fx, atomically: true, encoding: .utf8)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fx.path)
        let preview = FXPreview(folder: home.path, environment: ["HOME": home.path])
        let answer = try await preview.ask("https://example.vercel.app/api/mcp", prompt: "inspect")
        #expect(answer.calls.count == 2)
        #expect(answer.calls[0].server == "preview")
        #expect(answer.calls[0].tool == "read_schema")
        #expect(answer.calls[0].input == "usitc")
        #expect(answer.calls[0].output == "USITC Annual Tariff Data\nLine 2")
        #expect(answer.calls[1].server == "preview")
        #expect(answer.calls[1].tool == "read_large")
        #expect(answer.calls[1].status == "failed")
        #expect(answer.calls[1].error?.contains("secret-token-999") == false)
        #expect(answer.calls[1].error?.contains("[REDACTED]") == true)
    }

    @Test func modelsCatalogAndAskForwardsModelAndEffortFlags() async throws {
        let catalog = FXPreview.parseModelCatalog(
            modelsData: Data(#"{"models":[{"id":"google/gemini-4-neon","name":"Gemini 4 Neon","efforts":["low","high","auto","invalid"]},{"id":"--bad","name":"Bad","efforts":["low"]}]}"#.utf8),
            statusData: Data(#"{"model":"google/gemini-4-neon","effort":"high"}"#.utf8)
        )
        #expect(catalog.defaultModel == "google/gemini-4-neon")
        #expect(catalog.defaultEffort == "high")
        #expect(catalog.models == [
            FXPreview.ModelInfo(id: "google/gemini-4-neon", name: "Gemini 4 Neon", efforts: ["low", "high"]),
        ])
        #expect(throws: FXPreview.Failure.self) { _ = try FXPreview.validatedModel("--flag") }
        #expect(throws: FXPreview.Failure.self) { _ = try FXPreview.validatedEffort("bogus") }
        #expect(try FXPreview.validatedSystemPrompt("   ") == nil)
        #expect(try FXPreview.validatedSystemPrompt("  Be brief  ") == "Be brief")
        #expect(throws: FXPreview.Failure.self) { _ = try FXPreview.validatedSystemPrompt(String(repeating: "a", count: 8001)) }

        let files = FileManager.default
        let home = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let bin = home.appendingPathComponent(".local/bin")
        let argsLog = home.appendingPathComponent("args.txt")
        let promptLog = home.appendingPathComponent("prompt.txt")
        let settingsLog = home.appendingPathComponent("settings.txt")
        try files.createDirectory(at: bin, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: home) }

        let fx = bin.appendingPathComponent("fx")
        try """
            #!/bin/sh
            printf '%s\\n' "$@" > "\(argsLog.path)"
            /bin/cat "$FX_HOME/settings.json" > "\(settingsLog.path)"
            /bin/cat > "\(promptLog.path)"
            echo '{"type":"result","final_output":"ok","exit_code":0,"model":"google/gemini-4-neon"}'
            """.write(to: fx, atomically: true, encoding: .utf8)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fx.path)
        let preview = FXPreview(folder: home.path, environment: ["HOME": home.path])
        let answer = try await preview.ask(
            "https://example.vercel.app/api/mcp",
            prompt: "hi",
            model: "google/gemini-4-neon",
            effort: "high"
        )
        let logged = try String(contentsOf: argsLog, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: "\n")
            .map(String.init)
        #expect(logged == ["ask", "--stream-events", "--auto", "--model", "google/gemini-4-neon", "--effort", "high"])
        #expect(answer.model == "google/gemini-4-neon")
        #expect(answer.systemPrompt == nil)
        let defaultPromptLine = try String(contentsOf: promptLog, encoding: .utf8)
        #expect(defaultPromptLine == "hi")

        let withSystem = try await preview.ask(
            "https://example.vercel.app/api/mcp",
            prompt: "hi",
            systemPrompt: "Only use echo."
        )
        #expect(withSystem.systemPrompt == "Only use echo.")
        let sysLogged = try String(contentsOf: argsLog, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: "\n")
            .map(String.init)
        #expect(sysLogged == ["ask", "--stream-events", "--auto", "--system", "Only use echo."])
        let customPromptLine = try String(contentsOf: promptLog, encoding: .utf8)
        #expect(customPromptLine == "hi")

        // Built-in tools: custom allow/deny list + validation.
        _ = try await preview.ask(
            "https://example.vercel.app/api/mcp",
            prompt: "hi",
            disabledBuiltInTools: []
        )
        let allowAllSettings = try String(contentsOf: settingsLog, encoding: .utf8)
        #expect(!allowAllSettings.contains("exa_search"))

        _ = try await preview.ask(
            "https://example.vercel.app/api/mcp",
            prompt: "hi",
            disabledBuiltInTools: ["web_fetch", "shell"]
        )
        let customDenySettings = try String(contentsOf: settingsLog, encoding: .utf8)
        #expect(!customDenySettings.contains("exa_search"))
        #expect(customDenySettings.contains("web_fetch"))
        #expect(customDenySettings.contains("shell"))
        #expect(customDenySettings.contains("bash"))

        await #expect(throws: FXPreview.Failure.self) {
            _ = try await preview.ask(
                "https://example.vercel.app/api/mcp",
                prompt: "hi",
                disabledBuiltInTools: ["not_a_real_tool"]
            )
        }
    }

    @Test func oauthSessionStorePersistsMatchesRootAndRemoves() throws {
        let files = FileManager.default
        let dir = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: dir) }

        let storeURL = dir.appendingPathComponent("mcp-oauth.json")
        let store = MCPOAuthSessionStore(fileURL: storeURL)
        let saved = store.save(
            endpoint: "http://app.localhost/api/mcp/",
            tokens: MCPOAuthTokenSet(
                accessToken: "at-1",
                refreshToken: "rt-1",
                expiresAt: (Date().timeIntervalSince1970 - 10) * 1000,
                tokenEndpoint: "http://app.localhost/token",
                clientId: "cid-1"
            )
        )
        #expect(saved.endpoint == "http://app.localhost/api/mcp")
        #expect(saved.isExpiringSoon == true)

        let attrs = try files.attributesOfItem(atPath: storeURL.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o600)

        let reloaded = MCPOAuthSessionStore(fileURL: storeURL)
        let fromRoot = reloaded.find(for: URL(string: "http://app.localhost/")!)
        #expect(fromRoot?.endpoint == "http://app.localhost/api/mcp")
        #expect(fromRoot?.accessToken == "at-1")
        #expect(fromRoot?.refreshToken == "rt-1")

        reloaded.remove(endpoint: "http://app.localhost/api/mcp")
        #expect(reloaded.find(for: URL(string: "http://app.localhost/")!) == nil)
    }

    @Test func oauthDiscoveryReportFormatsRedirectsAndCorsClearly() {
        let ssoReport = FXPreview.OAuthDiscoveryReport(
            metadata: nil,
            attempts: [
                .init(
                    step: "prm",
                    method: "GET",
                    url: "https://preview.vercel.app/.well-known/oauth-protected-resource",
                    source: "native",
                    status: 302,
                    location: "https://vercel.com/sso-api?url=https://preview.vercel.app/",
                    outcome: "error",
                    detail: "HTTP 302 redirect → https://vercel.com/sso-api?url=https://preview.vercel.app/"
                ),
            ]
        )
        #expect(ssoReport.failureMessage.contains("blocked by a login redirect"))
        #expect(ssoReport.failureMessage.contains("vercel.com/sso-api"))
        #expect(ssoReport.failureMessage.contains("Tried:"))

        let corsReport = FXPreview.OAuthDiscoveryReport(
            metadata: nil,
            attempts: [
                .init(
                    step: "prm",
                    method: "GET",
                    url: "https://preview.vercel.app/.well-known/oauth-protected-resource",
                    source: "browser",
                    outcome: "error",
                    detail: "CORS or network error (Failed to fetch — check Access-Control-Allow-Origin)"
                ),
            ]
        )
        #expect(corsReport.failureMessage.contains("Browser OAuth discovery failed"))
        #expect(corsReport.failureMessage.contains("Access-Control-Allow-Origin"))

        let protection401Report = FXPreview.OAuthDiscoveryReport(
            metadata: nil,
            attempts: [
                .init(
                    step: "prm",
                    method: "GET",
                    url: "https://preview.vercel.app/.well-known/oauth-protected-resource",
                    source: "native",
                    status: 401,
                    outcome: "miss",
                    detail: "HTTP 401"
                ),
            ]
        )
        #expect(protection401Report.failureMessage.contains("Deployment Protection"))
    }
}
