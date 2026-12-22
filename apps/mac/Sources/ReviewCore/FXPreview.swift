import Foundation
import OSLog

/// Runs Vercel's local fx CLI. Discovery does not start configured servers.
public struct FXPreview: Sendable {
    public struct Server: Decodable, Identifiable, Sendable {
        public let name, source, transport, status: String
        public var id: String { name }

        public var notice: String? {
            switch status {
            case "not_started", "idle", "ready", "needs_login": nil
            case "waiting_for_approval":
                "Review .mcp.json first. If you trust this server, run fx mcp approve \(name) in the checkout, then refresh."
            default: "fx reports: \(status.replacingOccurrences(of: "_", with: " ")). Check fx mcp list, then refresh."
            }
        }
    }

    public struct Inspection: Decodable, Sendable {
        public struct ToolAnnotations: Codable, Equatable, Sendable {
            public let title: String?
            public let readOnlyHint: Bool?
            public let destructiveHint: Bool?
            public let idempotentHint: Bool?
            public let openWorldHint: Bool?

            public init(
                title: String? = nil,
                readOnlyHint: Bool? = nil,
                destructiveHint: Bool? = nil,
                idempotentHint: Bool? = nil,
                openWorldHint: Bool? = nil
            ) {
                self.title = title
                self.readOnlyHint = readOnlyHint
                self.destructiveHint = destructiveHint
                self.idempotentHint = idempotentHint
                self.openWorldHint = openWorldHint
            }
        }

        public struct Tool: Decodable, Sendable {
            public let name: String
            public let title: String?
            public let description: String?
            public let schema: String?
            public let outputSchema: String?
            public let annotations: ToolAnnotations?

            public init(
                name: String,
                title: String? = nil,
                description: String? = nil,
                schema: String? = nil,
                outputSchema: String? = nil,
                annotations: ToolAnnotations? = nil
            ) {
                self.name = name
                self.title = title
                self.description = description
                self.schema = schema
                self.outputSchema = outputSchema
                self.annotations = annotations
            }

            private enum CodingKeys: String, CodingKey {
                case name, title, description, schema, outputSchema, annotations
            }

            public init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                name = try c.decode(String.self, forKey: .name)
                title = try c.decodeIfPresent(String.self, forKey: .title)
                description = try c.decodeIfPresent(String.self, forKey: .description)
                schema = try c.decodeIfPresent(String.self, forKey: .schema)
                outputSchema = try c.decodeIfPresent(String.self, forKey: .outputSchema)
                annotations = try c.decodeIfPresent(ToolAnnotations.self, forKey: .annotations)
            }
        }
        let status: String
        public var needsLogin: Bool { status == "needs_login" }
        public var usesBrowser: Bool { status == "browser" }
        public internal(set) var endpoint: String?
        public internal(set) var oauth: OAuthMetadata?
        public let version: String?
        public internal(set) var tools: [Tool]

        static var loginRequired: Self { Self(status: "needs_login", endpoint: nil, oauth: nil, version: nil, tools: []) }
    }

    public struct ModelInfo: Decodable, Identifiable, Sendable, Equatable {
        public let id: String
        public let name: String
        public let efforts: [String]
    }

    public struct ModelCatalog: Sendable, Equatable {
        public let defaultModel: String?
        public let defaultEffort: String?
        public let models: [ModelInfo]
    }

    public static let validEfforts: Set<String> = [
        "auto", "none", "minimal", "low", "medium", "high", "xhigh", "max",
    ]

    public static func validatedModel(_ raw: String?) throws -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        guard trimmed.wholeMatch(of: /[a-zA-Z0-9][a-zA-Z0-9_.\/:-]{0,127}/) != nil else {
            throw Failure("Invalid model identifier.")
        }
        return trimmed
    }

    public static func validatedEffort(_ raw: String?) throws -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        guard validEfforts.contains(trimmed) else {
            throw Failure("Invalid reasoning effort.")
        }
        return trimmed
    }

    public struct HistoryTurn: Sendable {
        public let role: String
        public let text: String
        public init(role: String, text: String) {
            self.role = role
            self.text = text
        }
    }

    public struct Answer: Decodable, Sendable {
        public struct Call: Decodable, Sendable {
            public struct OutputItem: Decodable, Sendable {
                public let type: String
                public let text: String
                public let mimeType: String?
                public let uri: String?

                public init(type: String, text: String, mimeType: String? = nil, uri: String? = nil) {
                    self.type = type
                    self.text = text
                    self.mimeType = mimeType
                    self.uri = uri
                }
            }

            public let id: String?
            public let name, status: String
            public let kind: String?
            public let server: String?
            public let tool: String?
            public let input: String?
            public let output: String?
            public let outputItems: [OutputItem]?
            public let outputTruncated: Bool?
            public let error: String?
            public let durationMs: Int?

            enum CodingKeys: String, CodingKey {
                case id, name, status, kind, server, tool, input, arguments, rawInput, output, outputItems, outputTruncated, result, rawOutput, error, durationMs, duration_ms
            }

            public init(
                id: String? = nil, name: String, status: String, kind: String? = nil,
                server: String? = nil, tool: String? = nil,
                input: String? = nil, output: String? = nil, outputItems: [OutputItem]? = nil,
                outputTruncated: Bool? = nil,
                error: String? = nil, durationMs: Int? = nil
            ) {
                self.id = id
                self.name = name
                self.status = status
                self.kind = kind
                self.server = server
                self.tool = tool
                self.input = input
                self.output = output
                self.outputItems = outputItems
                self.outputTruncated = outputTruncated
                self.error = error
                self.durationMs = durationMs
            }

            public init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                self.id = try c.decodeIfPresent(String.self, forKey: .id)
                self.name = try c.decode(String.self, forKey: .name)
                self.status = try c.decode(String.self, forKey: .status)
                self.kind = try c.decodeIfPresent(String.self, forKey: .kind)
                self.server = try c.decodeIfPresent(String.self, forKey: .server)
                self.tool = try c.decodeIfPresent(String.self, forKey: .tool)
                self.input = Self.decodeFlexible(c, keys: [.input, .rawInput, .arguments])
                self.output = Self.decodeFlexible(c, keys: [.output, .rawOutput, .result])
                self.outputItems = try? c.decodeIfPresent([OutputItem].self, forKey: .outputItems)
                self.outputTruncated = try c.decodeIfPresent(Bool.self, forKey: .outputTruncated)
                self.error = Self.decodeFlexible(c, keys: [.error])
                self.durationMs = try c.decodeIfPresent(Int.self, forKey: .durationMs)
                    ?? (try c.decodeIfPresent(Int.self, forKey: .duration_ms))
            }

            private static func decodeFlexible(_ c: KeyedDecodingContainer<CodingKeys>, keys: [CodingKeys]) -> String? {
                for key in keys {
                    if let str = try? c.decodeIfPresent(String.self, forKey: key), !str.isEmpty {
                        return str
                    }
                    if let any = try? c.decodeIfPresent(AnyJSON.self, forKey: key), let pretty = any.prettyPrinted {
                        return pretty
                    }
                }
                return nil
            }
        }

        public struct DebugEvent: Decodable, Sendable {
            public let offsetMs: Int
            public let direction: String
            public let type: String
            public let summary: String
            public let payload: String?

            public init(offsetMs: Int, direction: String, type: String, summary: String, payload: String? = nil) {
                self.offsetMs = offsetMs
                self.direction = direction
                self.type = type
                self.summary = summary
                self.payload = payload
            }
        }

        public struct Usage: Decodable, Sendable {
            public let inputTokens: Int?
            public let outputTokens: Int?
            public let cacheReadTokens: Int?
            public let cacheWriteTokens: Int?

            enum CodingKeys: String, CodingKey {
                case inputTokens, outputTokens, cacheReadTokens, cacheWriteTokens
                case input_tokens, output_tokens, cache_read_tokens, cache_write_tokens
            }

            public init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                self.inputTokens = (try? c.decodeIfPresent(Int.self, forKey: .inputTokens))
                    ?? (try? c.decodeIfPresent(Int.self, forKey: .input_tokens))
                self.outputTokens = (try? c.decodeIfPresent(Int.self, forKey: .outputTokens))
                    ?? (try? c.decodeIfPresent(Int.self, forKey: .output_tokens))
                self.cacheReadTokens = (try? c.decodeIfPresent(Int.self, forKey: .cacheReadTokens))
                    ?? (try? c.decodeIfPresent(Int.self, forKey: .cache_read_tokens))
                self.cacheWriteTokens = (try? c.decodeIfPresent(Int.self, forKey: .cacheWriteTokens))
                    ?? (try? c.decodeIfPresent(Int.self, forKey: .cache_write_tokens))
            }
        }

        private let final_output, output: String?
        private let tool_calls: [Call]?
        public let thinking: String?
        public let events: [DebugEvent]?
        public let usage: Usage?
        public let stopReason: String?
        public internal(set) var durationMs: Int?
        public internal(set) var model: String?
        public internal(set) var systemPrompt: String?
        public var calls: [Call] { tool_calls ?? [] }
        public var debugEvents: [DebugEvent] { events ?? [] }
        public var text: String {
            if let final_output, !final_output.isEmpty { return final_output }
            return output ?? ""
        }
    }

    public enum StreamEvent: Sendable {
        case textDelta(String)
        case thinkingDelta(String)
        case status(String)
        case toolCall(Answer.Call)
        case debugEvent(Answer.DebugEvent)
    }

    private enum AnyJSON: Decodable {
        case string(String), number(Double), bool(Bool), object([String: AnyJSON]), array([AnyJSON]), null

        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if c.decodeNil() { self = .null }
            else if let b = try? c.decode(Bool.self) { self = .bool(b) }
            else if let n = try? c.decode(Double.self) { self = .number(n) }
            else if let s = try? c.decode(String.self) { self = .string(s) }
            else if let a = try? c.decode([AnyJSON].self) { self = .array(a) }
            else if let o = try? c.decode([String: AnyJSON].self) { self = .object(o) }
            else { self = .null }
        }

        var foundationValue: Any {
            switch self {
            case .string(let s): s
            case .number(let n): n
            case .bool(let b): b
            case .object(let o): o.mapValues(\.foundationValue)
            case .array(let a): a.map(\.foundationValue)
            case .null: NSNull()
            }
        }

        var prettyPrinted: String? {
            switch self {
            case .null: return nil
            case .string(let s): return s
            case .bool(let b): return b ? "true" : "false"
            case .number(let n): return n.truncatingRemainder(dividingBy: 1) == 0 ? String(Int64(n)) : String(n)
            case .object, .array:
                guard let data = try? JSONSerialization.data(
                    withJSONObject: foundationValue,
                    options: [.prettyPrinted, .sortedKeys]
                ) else { return nil }
                return String(data: data, encoding: .utf8)
            }
        }
    }

    public struct Failure: LocalizedError {
        public let message: String
        public let title: String?
        public let attempts: [OAuthProbeAttempt]
        public init(_ message: String, title: String? = nil, attempts: [OAuthProbeAttempt] = []) {
            self.message = message
            self.title = title
            self.attempts = attempts
        }
        public var errorDescription: String? { message }
    }

    private let folder: String?
    private let runtime: FXRuntimeConfiguration
    let detectOAuthHandler: @Sendable (URL, URL) async -> OAuthMetadata?

    public init(folder: String?, runtime: FXRuntimeConfiguration? = nil) {
        self.init(
            folder: folder,
            runtime: runtime ?? FXRuntimeConfiguration.shared,
            detectOAuth: { publicURL, transportURL in
                await MCPOAuthDiscovery.detect(publicURL: publicURL, transportURL: transportURL)
            }
        )
    }

    init(
        folder: String?,
        environment: [String: String],
        detectOAuth: @escaping @Sendable (URL, URL) async -> OAuthMetadata? = { _, _ in nil }
    ) {
        self.init(
            folder: folder,
            runtime: FXRuntimeConfiguration(
                method: .auto,
                bundledBinaryPath: nil,
                managedBinaryPath: "",
                embeddedHomePath: "",
                environment: environment
            ),
            detectOAuth: detectOAuth
        )
    }

    init(
        folder: String?,
        runtime: FXRuntimeConfiguration,
        detectOAuth: @escaping @Sendable (URL, URL) async -> OAuthMetadata? = { _, _ in nil }
    ) {
        self.folder = folder
        self.runtime = runtime
        self.detectOAuthHandler = detectOAuth
    }

    static func parseServers(_ data: Data) throws -> [Server] {
        struct List: Decodable { let servers: [Server] }
        return try JSONDecoder().decode(List.self, from: data).servers.filter {
            $0.name.wholeMatch(of: /[a-zA-Z0-9_][a-zA-Z0-9_.-]*/) != nil
        }.sorted { $0.source == "project" && $1.source != "project" }
    }

    public func servers() async throws -> [Server] {
        try Self.parseServers(await run(["mcp", "list", "--json"]))
    }

    static func parseModelCatalog(modelsData: Data?, statusData: Data?) -> ModelCatalog {
        struct RawModel: Decodable {
            let id: String?
            let name: String?
            let efforts: [String]?
        }
        struct RawModels: Decodable { let models: [RawModel]? }
        struct RawStatus: Decodable { let model: String?; let effort: String? }

        var models: [ModelInfo] = []
        var seen = Set<String>()
        if let modelsData, let decoded = try? JSONDecoder().decode(RawModels.self, from: modelsData) {
            for item in decoded.models ?? [] {
                guard let id = try? validatedModel(item.id), seen.insert(id).inserted else { continue }
                let rawName = item.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let name = rawName.isEmpty ? id : rawName
                let efforts = (item.efforts ?? []).filter { validEfforts.contains($0) && $0 != "auto" }
                models.append(ModelInfo(id: id, name: name, efforts: efforts))
            }
        }
        let status = statusData.flatMap { try? JSONDecoder().decode(RawStatus.self, from: $0) }
        let defaultModel = try? validatedModel(status?.model)
        let defaultEffort = try? validatedEffort(status?.effort)
        return ModelCatalog(defaultModel: defaultModel, defaultEffort: defaultEffort, models: models)
    }

    public func models() async throws -> ModelCatalog {
        async let modelsResult: Result<Data, Error> = {
            do { return .success(try await run(["models", "--json"])) }
            catch { return .failure(error) }
        }()
        async let statusResult: Result<Data, Error> = {
            do { return .success(try await run(["status", "--json"])) }
            catch { return .failure(error) }
        }()
        let (mRes, sRes) = await (modelsResult, statusResult)
        if case .failure(let err) = mRes, case .failure = sRes {
            throw err
        }
        let mData = try? mRes.get()
        let sData = try? sRes.get()
        return Self.parseModelCatalog(modelsData: mData, statusData: sData)
    }

    @discardableResult private func check(_ name: String) async throws -> Server {
        guard let server = try await servers().first(where: { $0.name == name }) else {
            throw Failure("Server not found. Refresh the server list.")
        }
        if let notice = server.notice { throw Failure(notice) }
        return server
    }

    public final class OAuthLoginSession: @unchecked Sendable {
        public let authorizeURL: URL
        private let preview: FXPreview
        private let serverName: String
        private let lock = NSLock()
        private var finished: Result<Void, Error>?
        private var continuation: CheckedContinuation<Void, Error>?
        private var cancelled = false
        private let cancelProcess: @Sendable () -> Void

        init(
            authorizeURL: URL,
            preview: FXPreview,
            serverName: String,
            cancelProcess: @escaping @Sendable () -> Void
        ) {
            self.authorizeURL = authorizeURL
            self.preview = preview
            self.serverName = serverName
            self.cancelProcess = cancelProcess
        }

        deinit {
            cancel()
        }

        func resolve(_ result: Result<Void, Error>) {
            lock.lock()
            guard finished == nil else {
                lock.unlock()
                return
            }
            finished = result
            let cont = continuation
            continuation = nil
            lock.unlock()
            cont?.resume(with: result)
        }

        public func waitForCompletion() async throws -> Inspection {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { cont in
                    lock.lock()
                    if let finished {
                        lock.unlock()
                        cont.resume(with: finished)
                        return
                    }
                    if cancelled {
                        lock.unlock()
                        cont.resume(throwing: CancellationError())
                        return
                    }
                    continuation = cont
                    lock.unlock()
                }
            } onCancel: { [weak self] in
                self?.cancel()
            }
            try Task.checkCancellation()
            return try await preview.inspect(serverName)
        }

        public func cancel() {
            lock.lock()
            let wasCancelled = cancelled
            cancelled = true
            let alreadyFinished = finished != nil
            if finished == nil {
                finished = .failure(CancellationError())
            }
            let cont = continuation
            continuation = nil
            lock.unlock()
            if !wasCancelled && !alreadyFinished {
                cancelProcess()
            }
            cont?.resume(throwing: CancellationError())
        }
    }

    static func extractAuthorizeURL(from text: String) -> URL? {
        for rawLine in text.split(whereSeparator: \.isNewline) {
            for rawToken in rawLine.split(whereSeparator: \.isWhitespace) {
                let token = rawToken.trimmingCharacters(in: CharacterSet(charactersIn: "<>\"'()[].,;"))
                guard token.hasPrefix("https://") || token.hasPrefix("http://"),
                      let url = URL(string: token),
                      MCPOAuthDiscovery.isSafeOAuthURL(url, allowLoopback: true)
                else { continue }
                return url
            }
        }
        return nil
    }

    private func resolveExecutable() throws -> FXResolvedBinary {
        if let resolved = runtime.resolveBinary() {
            if resolved.source == .embedded, !runtime.embeddedHomePath.isEmpty {
                try runtime.ensureEmbeddedHomeExists()
            }
            return resolved
        }
        switch runtime.method {
        case .local:
            throw Failure("Local fx CLI not found. Install it from fx.sh or switch to Embedded in Settings → Logins.")
        case .embeddedOAuth, .embeddedAPIKey:
            throw Failure("Embedded fx is not installed yet. Download it in Settings → Logins, then refresh.")
        case .auto:
            throw Failure("Install Vercel’s fx CLI from fx.sh or download Embedded fx in Settings → Logins, then refresh.")
        }
    }

    public func startLogin(_ name: String) async throws -> OAuthLoginSession {
        guard try await check(name).transport == "http" else { throw Failure("Only HTTP servers support sign-in.") }
        try Task.checkCancellation()
        let resolved = try resolveExecutable()
        let files = FileManager.default
        let ownsCwd = folder == nil
        let cwd = folder.map { URL(fileURLWithPath: $0) }
            ?? files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        if ownsCwd {
            try files.createDirectory(at: cwd, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: resolved.path)
        process.arguments = ["mcp", "login", "--no-browser", name]
        process.currentDirectoryURL = cwd
        process.environment = runtime.processEnvironment(for: resolved)

        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice

        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do {
            try process.run()
        } catch {
            if ownsCwd { try? files.removeItem(at: cwd) }
            throw error
        }
        try? input.fileHandleForWriting.close()

        final class TimerHandle: @unchecked Sendable {
            private let lock = NSLock()
            private var work: DispatchWorkItem?
            init(after seconds: Int, action: @escaping @Sendable () -> Void) {
                let item = DispatchWorkItem(block: action)
                self.work = item
                DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(seconds), execute: item)
            }
            func cancel() {
                lock.lock()
                let item = work
                work = nil
                lock.unlock()
                item?.cancel()
            }
        }

        let stop: @Sendable () -> Void = {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
        let startupTimeout = TimerHandle(after: 15, action: stop)
        let overallTimeout = TimerHandle(after: 300, action: stop)

        final class StartState: @unchecked Sendable {
            let lock = NSLock()
            var startCont: CheckedContinuation<OAuthLoginSession, Error>?
            var session: OAuthLoginSession?
            var pendingCompletion: Result<Void, Error>?
        }
        let state = StartState()
        let previewCopy = self

        let session: OAuthLoginSession = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                state.lock.lock()
                state.startCont = cont
                state.lock.unlock()

                DispatchQueue.global(qos: .userInitiated).async {
                    let fd = output.fileHandleForReading.fileDescriptor
                    var buffer = [UInt8](repeating: 0, count: 4096)
                    var collected = Data()
                    var foundURL = false
                    while true {
                        let count = buffer.withUnsafeMutableBytes { ptr in
                            Darwin.read(fd, ptr.baseAddress, ptr.count)
                        }
                        if count < 0 {
                            if errno == EINTR { continue }
                            break
                        }
                        if count == 0 { break }
                        if collected.count < 256 * 1024 {
                            collected.append(contentsOf: buffer.prefix(count))
                        }
                        if !foundURL, let text = String(data: collected, encoding: .utf8),
                           let url = Self.extractAuthorizeURL(from: text) {
                            foundURL = true
                            startupTimeout.cancel()
                            let created = OAuthLoginSession(
                                authorizeURL: url,
                                preview: previewCopy,
                                serverName: name,
                                cancelProcess: {
                                    overallTimeout.cancel()
                                    stop()
                                }
                            )
                            state.lock.lock()
                            state.session = created
                            let pending = state.pendingCompletion
                            let startCont = state.startCont
                            state.startCont = nil
                            state.lock.unlock()
                            if let pending { created.resolve(pending) }
                            startCont?.resume(returning: created)
                        }
                    }

                    _ = exited.wait(timeout: .now() + .seconds(5))
                    startupTimeout.cancel()
                    overallTimeout.cancel()
                    if ownsCwd { try? FileManager.default.removeItem(at: cwd) }

                    let completion: Result<Void, Error>
                    if process.terminationReason == .exit && process.terminationStatus == 0 {
                        completion = .success(())
                    } else {
                        completion = .failure(Failure("OAuth sign-in did not complete. Try again."))
                    }

                    state.lock.lock()
                    state.pendingCompletion = completion
                    let activeSession = state.session
                    let startCont = state.startCont
                    state.startCont = nil
                    state.lock.unlock()

                    if let activeSession {
                        activeSession.resolve(completion)
                    } else if let startCont {
                        startCont.resume(throwing: Failure("Could not start OAuth sign-in for this server."))
                    }
                }
            }
        } onCancel: {
            startupTimeout.cancel()
            overallTimeout.cancel()
            stop()
        }

        return session
    }

    public func login(_ name: String) async throws -> Inspection {
        guard try await check(name).transport == "http" else { throw Failure("Only HTTP servers support sign-in.") }
        _ = try await run(["mcp", "login", name])
        return try await inspect(name)
    }

    public func inspect(
        _ name: String,
        auth: Auth? = nil,
        extraHeaders: [(name: String, value: String)] = []
    ) async throws -> Inspection {
        if name.contains("://"), let url = URL(string: name) {
            return try await discover(url, auth: auth, extraHeaders: extraHeaders)
        }
        try await check(name)
        let data = try await run(["mcp", "show", name, "--json"])
        return try inspection(data)
    }

    func inspectEndpoint(
        _ endpoint: URL,
        auth: Auth? = nil,
        extraHeaders: [(name: String, value: String)] = []
    ) async throws -> Inspection {
        try inspection(await run(["mcp", "show", "preview", "--json"], endpoint: endpoint, auth: auth, extraHeaders: extraHeaders))
    }

    private func inspection(_ data: Data) throws -> Inspection {
        struct State: Decodable { let status: String }
        if try JSONDecoder().decode(State.self, from: data).status == "needs_login" { return .loginRequired }
        var result = try JSONDecoder().decode(Inspection.self, from: data)
        result.endpoint = nil
        result.oauth = nil
        guard result.status == "ready" else { throw Failure("The server isn’t ready. Check fx mcp list.") }
        return result
    }

    static func validatedSystemPrompt(_ raw: String?) throws -> String? {
        guard let raw else { return nil }
        guard raw.utf16.count <= 8000 else {
            throw Failure("Enter a system prompt of up to 8,000 characters.")
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public static let configurableBuiltInTools: [String] = [
        "exa_search",
        "web_fetch",
        "shell",
        "read_file",
        "glob_files",
        "grep_files",
        "edit_file",
        "write_file",
        "ask_user_question",
    ]

    public static let defaultDisabledBuiltInTools: [String] = ["exa_search"]

    private static let configurableBuiltInToolSet = Set(configurableBuiltInTools)

    static func validatedDisabledBuiltInTools(_ raw: [String]?) throws -> [String] {
        guard let raw else { return defaultDisabledBuiltInTools }
        var result: [String] = []
        var seen: Set<String> = []
        for tool in raw {
            guard configurableBuiltInToolSet.contains(tool) else {
                throw Failure("Unsupported built-in tool: \(tool)")
            }
            if seen.insert(tool).inserted {
                result.append(tool)
            }
        }
        return result
    }

    public func ask(
        _ name: String,
        prompt: String,
        auth: Auth? = nil,
        extraHeaders: [(name: String, value: String)] = [],
        history: [HistoryTurn] = [],
        model: String? = nil,
        effort: String? = nil,
        systemPrompt: String? = nil,
        disabledBuiltInTools: [String]? = nil,
        onEvent: (@Sendable (StreamEvent) -> Void)? = nil
    ) async throws -> Answer {
        guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, prompt.utf16.count <= 8000 else {
            throw Failure("Enter a prompt of up to 8,000 characters.")
        }
        let validatedAuth = try auth?.validated()
        let validatedModel = try Self.validatedModel(model)
        let validatedEffort = try Self.validatedEffort(effort)
        let validatedSystem = try Self.validatedSystemPrompt(systemPrompt)
        let validatedDisabledTools = try Self.validatedDisabledBuiltInTools(disabledBuiltInTools)
        let fullPrompt = Self.composePrompt(prompt, history: history)
        let startedAt = Date()
        let data: Data
        var askArgs = ["ask", "--stream-events", "--auto"]
        if let validatedModel { askArgs += ["--model", validatedModel] }
        if let validatedEffort { askArgs += ["--effort", validatedEffort] }
        if let validatedSystem { askArgs += ["--system", validatedSystem] }

        if name.contains("://"), let url = URL(string: name) {
            data = try await run(
                askArgs, prompt: fullPrompt, endpoint: Self.transport(url),
                auth: validatedAuth, extraHeaders: extraHeaders, systemPrompt: validatedSystem,
                disabledBuiltInTools: validatedDisabledTools, onEvent: onEvent
            )
        } else {
            try await check(name)
            data = try await run(
                askArgs, prompt: fullPrompt, scopedServer: name, systemPrompt: validatedSystem,
                disabledBuiltInTools: validatedDisabledTools, onEvent: onEvent
            )
        }
        var result = try JSONDecoder().decode(Answer.self, from: data)
        guard !result.text.isEmpty else { throw Failure("fx returned no answer.") }
        if result.durationMs == nil {
            result.durationMs = max(0, Int(Date().timeIntervalSince(startedAt) * 1000))
        }
        if result.model == nil, let validatedModel {
            result.model = validatedModel
        }
        if result.systemPrompt == nil, let validatedSystem {
            result.systemPrompt = validatedSystem
        }
        return result
    }

    private static func composePrompt(_ prompt: String, history: [HistoryTurn]) -> String {
        let turns = history.suffix(12).compactMap { turn -> String? in
            let text = turn.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            let role = turn.role == "assistant" ? "Assistant" : "User"
            let clipped = text.count > 1200 ? String(text.prefix(1200)) + "…" : text
            return "\(role): \(clipped)"
        }
        guard !turns.isEmpty else { return prompt }
        return """
            Previous conversation in this MCP debugging session:
            \(turns.joined(separator: "\n"))

            New user message:
            \(prompt)
            """
    }

    private static func denyRules(for disabledTools: [String]) -> [String: String] {
        var rules: [String: String] = [:]
        for tool in disabledTools {
            rules[tool] = "deny"
            if tool == "exa_search" { rules["web_search"] = "deny" }
            if tool == "shell" { rules["bash"] = "deny" }
        }
        return rules
    }

    private func populateIsolatedFXHome(
        at profile: URL,
        resolved: FXResolvedBinary,
        includeMCPCredentials: Bool,
        disabledBuiltInTools: [String]
    ) {
        let files = FileManager.default
        let sourceFXHome: String = {
            if resolved.source == .embedded { return runtime.embeddedHomePath }
            if let custom = runtime.environment["FX_HOME"], !custom.isEmpty { return custom }
            let home = runtime.environment["HOME"] ?? files.homeDirectoryForCurrentUser.path
            return URL(fileURLWithPath: home).appendingPathComponent(".fx").path
        }()
        if let entries = try? files.contentsOfDirectory(atPath: sourceFXHome) {
            for entry in entries where entry != "mcp.json" && entry != "sessions" && entry != "logs" && entry != "cache" && entry != "mcp-credentials" {
                let src = URL(fileURLWithPath: sourceFXHome).appendingPathComponent(entry)
                guard let vals = try? src.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                      vals.isRegularFile == true, vals.isSymbolicLink != true
                else { continue }
                let dst = profile.appendingPathComponent(entry)
                try? files.copyItem(at: src, to: dst)
                try? files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dst.path)
            }
        }
        if includeMCPCredentials {
            let srcCreds = URL(fileURLWithPath: sourceFXHome).appendingPathComponent("mcp-credentials")
            let dstCreds = profile.appendingPathComponent("mcp-credentials")
            if let entries = try? files.contentsOfDirectory(atPath: srcCreds.path) {
                try? files.createDirectory(at: dstCreds, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                for entry in entries {
                    let src = srcCreds.appendingPathComponent(entry)
                    guard let vals = try? src.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                          vals.isRegularFile == true, vals.isSymbolicLink != true
                    else { continue }
                    let dst = dstCreds.appendingPathComponent(entry)
                    try? files.copyItem(at: src, to: dst)
                    try? files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dst.path)
                }
            }
        }
        // Merge configured built-in tool deny rules into settings.json (defaults to denying exa_search only).
        let settingsURL = profile.appendingPathComponent("settings.json")
        var settings: [String: Any] = [:]
        if let raw = try? Data(contentsOf: settingsURL),
           let parsed = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] {
            settings = parsed
        }
        var permissions = (settings["permission"] as? [String: Any]) ?? [:]
        for tool in Self.configurableBuiltInTools {
            permissions.removeValue(forKey: tool)
        }
        permissions.removeValue(forKey: "web_search")
        permissions.removeValue(forKey: "bash")
        for (tool, action) in Self.denyRules(for: disabledBuiltInTools) {
            permissions[tool] = action
        }
        if !permissions.isEmpty {
            settings["permission"] = permissions
        } else {
            settings.removeValue(forKey: "permission")
        }
        settings["context"] = false
        if let encoded = try? JSONSerialization.data(withJSONObject: settings) {
            try? encoded.write(to: settingsURL)
            try? files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: settingsURL.path)
        }
    }

    private func writeScopedProfileMCPConfig(
        for serverName: String,
        to profile: URL,
        resolved: FXResolvedBinary
    ) throws {
        let files = FileManager.default
        let sourceFXHome: String = {
            if resolved.source == .embedded { return runtime.embeddedHomePath }
            if let custom = runtime.environment["FX_HOME"], !custom.isEmpty { return custom }
            let home = runtime.environment["HOME"] ?? files.homeDirectoryForCurrentUser.path
            return URL(fileURLWithPath: home).appendingPathComponent(".fx").path
        }()
        let sourceConfigURL = URL(fileURLWithPath: sourceFXHome).appendingPathComponent("mcp.json")
        var scoped: [String: Any] = ["mcp": [:] as [String: Any]]
        if let raw = try? Data(contentsOf: sourceConfigURL),
           let parsed = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] {
            if let servers = parsed["mcpServers"] as? [String: Any], let entry = servers[serverName] {
                scoped = ["mcpServers": [serverName: entry]]
            } else if let servers = parsed["mcp"] as? [String: Any], let entry = servers[serverName] {
                scoped = ["mcp": [serverName: entry]]
            }
        }
        let config = try JSONSerialization.data(withJSONObject: scoped)
        let configURL = profile.appendingPathComponent("mcp.json")
        try config.write(to: configURL)
        try? files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: configURL.path)
    }

    private func run(
        _ arguments: [String],
        prompt: String? = nil,
        endpoint: URL? = nil,
        scopedServer: String? = nil,
        auth: Auth? = nil,
        extraHeaders: [(name: String, value: String)] = [],
        systemPrompt: String? = nil,
        disabledBuiltInTools: [String] = defaultDisabledBuiltInTools,
        onEvent: (@Sendable (StreamEvent) -> Void)? = nil
    ) async throws -> Data {
        try Task.checkCancellation()
        let validatedAuth = try auth?.validated()
        let files = FileManager.default
        let resolved = try resolveExecutable()

        // For pulls without a checkout use only the user's profile, not the app's launch directory.
        let checkout = endpoint == nil ? folder : nil
        let cwd = checkout.map { URL(fileURLWithPath: $0) }
            ?? files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        if checkout == nil {
            try files.createDirectory(at: cwd, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        }
        defer { if checkout == nil { try? files.removeItem(at: cwd) } }

        var isolatedProfileTempDir: URL?
        defer { if let dir = isolatedProfileTempDir { try? files.removeItem(at: dir) } }
        var isolatedFXHome: URL?

        let process = Process()
        process.executableURL = URL(fileURLWithPath: resolved.path)
        process.arguments = arguments
        process.currentDirectoryURL = cwd
        if let endpoint {
            // Only this HTTP endpoint is visible to fx during preview inspection and ask.
            let profile = cwd.appendingPathComponent(".fx")
            isolatedFXHome = profile
            try files.createDirectory(at: profile, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            if prompt != nil {
                populateIsolatedFXHome(
                    at: profile,
                    resolved: resolved,
                    includeMCPCredentials: false,
                    disabledBuiltInTools: disabledBuiltInTools
                )
            }
            var env = runtime.processEnvironment(for: resolved, isolatedProfilePath: profile.path)
            var server: [String: Any] = ["type": "http", "url": endpoint.absoluteString, "startup_timeout_ms": 4500]
            var headers: [String: String] = [:]
            for header in extraHeaders {
                headers[header.name] = header.value
            }
            if let validatedAuth {
                switch validatedAuth {
                case .bearer(let token):
                    server["bearer_token_env"] = "REVIEW_NINJA_MCP_TOKEN"
                    env["REVIEW_NINJA_MCP_TOKEN"] = token
                case .header(let name, let value):
                    headers[name] = value
                }
            }
            if !headers.isEmpty {
                server["headers"] = headers
            }
            let config = try JSONSerialization.data(withJSONObject: ["mcp": ["preview": server]])
            let configURL = profile.appendingPathComponent("mcp.json")
            try config.write(to: configURL)
            try? files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: configURL.path)
            if prompt == nil {
                env["HOME"] = cwd.path
            }
            process.environment = env
        } else if let scopedServer, prompt != nil {
            // Isolate configured-server asks to only the selected MCP server and disable built-in tools.
            let tempRoot = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            isolatedProfileTempDir = tempRoot
            let profile = tempRoot.appendingPathComponent(".fx")
            isolatedFXHome = profile
            try files.createDirectory(at: profile, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            populateIsolatedFXHome(
                at: profile,
                resolved: resolved,
                includeMCPCredentials: true,
                disabledBuiltInTools: disabledBuiltInTools
            )
            try writeScopedProfileMCPConfig(for: scopedServer, to: profile, resolved: resolved)
            process.environment = runtime.processEnvironment(for: resolved, isolatedProfilePath: profile.path)
        } else {
            process.environment = runtime.processEnvironment(for: resolved)
        }
        if prompt != nil, onEvent != nil {
            var env = process.environment ?? runtime.processEnvironment(for: resolved)
            env["FX_TRACE"] = "1"
            env["FX_TRACE_STDERR"] = "1"
            env["FX_TRACE_SCOPES"] = "sse"
            process.environment = env
        }
        let input = Pipe(), output = Pipe(), errPipe = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errPipe
        // Drain stderr asynchronously into a bounded buffer so a chatty CLI can never block on pipe backpressure.
        // Also parses FX_TRACE SSE phase markers into live StreamEvent.status updates without polluting error text.
        final class StderrBox: @unchecked Sendable {
            private let lock = NSLock()
            private var data = Data()
            private var pendingLine = ""
            private var lastStatus: String?
            private let onStatus: (@Sendable (String) -> Void)?

            init(onStatus: (@Sendable (String) -> Void)?) {
                self.onStatus = onStatus
            }

            private static func parseSSETrace(_ line: String) -> (isTrace: Bool, status: String?, reset: Bool) {
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let marker = trimmed.range(of: " [sse] event type=") else {
                    return (false, nil, false)
                }
                let prefix = trimmed[..<marker.lowerBound]
                guard !prefix.isEmpty, prefix.allSatisfy(\.isNumber) else {
                    return (false, nil, false)
                }
                let rest = trimmed[marker.upperBound...]
                let eventType = String(rest.prefix { !$0.isWhitespace })
                switch eventType {
                case "reasoning-start", "reasoning-delta", "reasoning", "thinking":
                    return (true, "Thinking…", false)
                case "tool-input-start", "tool-input-delta", "tool-call":
                    return (true, "Preparing tool call…", false)
                case "text-start", "text-delta":
                    return (true, "Generating…", false)
                case "finish":
                    return (true, nil, true)
                default:
                    return (true, nil, false)
                }
            }

            private func handleLineLocked(_ line: String) -> String? {
                let parsed = Self.parseSSETrace(line)
                if parsed.isTrace {
                    if parsed.reset {
                        lastStatus = nil
                        return nil
                    }
                    if let status = parsed.status, status != lastStatus {
                        lastStatus = status
                        return status
                    }
                    return nil
                }
                let withNewline = Data((data.isEmpty ? line : "\n" + line).utf8)
                let remaining = 16_384 - data.count
                if remaining > 0 { data.append(withNewline.prefix(remaining)) }
                return nil
            }

            func append(_ chunk: Data) {
                guard let text = String(data: chunk, encoding: .utf8) else { return }
                var toEmit: [String] = []
                lock.lock()
                pendingLine.append(text)
                while let nl = pendingLine.firstIndex(of: "\n") {
                    let line = String(pendingLine[..<nl])
                    pendingLine.removeSubrange(...nl)
                    if let status = handleLineLocked(line) {
                        toEmit.append(status)
                    }
                }
                lock.unlock()
                if let onStatus {
                    for status in toEmit { onStatus(status) }
                }
            }

            func finish() {
                var toEmit: String?
                lock.lock()
                if !pendingLine.isEmpty {
                    let line = pendingLine
                    pendingLine = ""
                    toEmit = handleLineLocked(line)
                }
                lock.unlock()
                if let status = toEmit { onStatus?(status) }
            }

            var text: String {
                lock.lock()
                defer { lock.unlock() }
                return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            }
        }
        let onStatusCallback: (@Sendable (String) -> Void)? = onEvent.map { cb in
            let forward: @Sendable (String) -> Void = { status in cb(.status(status)) }
            return forward
        }
        let stderrBox = StderrBox(onStatus: onStatusCallback)
        let errReadDone = DispatchSemaphore(value: 0)
        // A fast probe can exit before the pipe reader runs. Observe termination
        // before launch instead of spinning a worker run loop in waitUntilExit().
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        try process.run()
        DispatchQueue.global(qos: .utility).async {
            let handle = errPipe.fileHandleForReading
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { break }
                stderrBox.append(chunk)
            }
            stderrBox.finish()
            errReadDone.signal()
        }
        let stop: @Sendable () -> Void = {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
        let login = arguments.starts(with: ["mcp", "login"])
        let timeoutSeconds: Int? = login ? 300 : prompt != nil ? nil : endpoint != nil ? 6 : 30
        let deadline: DispatchTime? = timeoutSeconds.map { DispatchTime.now() + .seconds($0) }
        let timeout: DispatchWorkItem? = deadline.map { dl in
            let item = DispatchWorkItem(block: stop)
            DispatchQueue.global().asyncAfter(deadline: dl, execute: item)
            return item
        }
        defer { timeout?.cancel() }

        let sessionHome = isolatedFXHome
        let data: Data = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    let writer = input.fileHandleForWriting
                    _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
                    do {
                        let data: Data
                        if let prompt {
                            try writer.write(contentsOf: Data(prompt.utf8))
                        }
                        try? writer.close()
                        if arguments.contains("--stream-events") {
                            data = try Self.streamAsk(
                                output: output.fileHandleForReading,
                                serverLabel: endpoint?.absoluteString ?? scopedServer ?? "fx",
                                systemPrompt: systemPrompt,
                                sessionHome: sessionHome,
                                onEvent: onEvent
                            )
                        } else {
                            var collected = Data()
                            while let chunk = try output.fileHandleForReading.read(upToCount: 65536), !chunk.isEmpty {
                                guard collected.count + chunk.count <= 32 * 1024 * 1024 else {
                                    throw Failure("fx returned too much output.")
                                }
                                collected.append(chunk)
                            }
                            data = collected
                        }
                        if let deadline {
                            guard exited.wait(timeout: deadline) == .success else {
                                throw Failure("fx timed out.")
                            }
                        } else {
                            exited.wait()
                        }
                        _ = errReadDone.wait(timeout: .now() + .milliseconds(250))
                        continuation.resume(returning: data)
                    } catch {
                        stop()
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: { stop() }
        try Task.checkCancellation()
        let stderrText = Self.sanitizeDiagnostic(stderrBox.text)
        guard process.terminationReason == .exit else {
            let detail = stderrText.isEmpty ? "" : " (\(stderrText))"
            throw Failure("fx timed out or stopped unexpectedly\(detail).")
        }
        if login {
            guard process.terminationStatus == 0 else {
                let detail = stderrText.isEmpty ? "Try again or check fx mcp login in Terminal." : stderrText
                throw Failure("fx sign-in did not complete: \(detail)")
            }
            return Data()
        }
        struct Diagnostic: Decodable { let error, status: String? }
        let diagnostic = try? JSONDecoder().decode(Diagnostic.self, from: data)
        // fx exits nonzero for HTTP 401 even though it returned a usable sign-in challenge.
        if arguments.starts(with: ["mcp", "show"]), diagnostic?.status == "needs_login" { return data }
        if diagnostic?.error == "MissingCredentials" { throw Failure("Sign in to fx in Settings → Logins, then try again.") }
        if diagnostic?.error?.contains("initialize request") == true {
            let rawErr = diagnostic?.error.map(Self.sanitizeDiagnostic) ?? ""
            let detail = !rawErr.isEmpty ? rawErr : stderrText
            let suffix = detail.isEmpty ? "" : " (\(detail))"
            throw Failure("The server refused or did not answer fx’s MCP initialize request\(suffix).")
        }
        guard process.terminationStatus == 0, diagnostic?.error == nil else {
            let rawErr = diagnostic?.error.map(Self.sanitizeDiagnostic) ?? ""
            let detail = !rawErr.isEmpty ? rawErr : stderrText
            if !detail.isEmpty {
                Logger.preview.error("fx exited with \(process.terminationStatus): \(detail, privacy: .public)")
                throw Failure("fx failed (exit \(process.terminationStatus)): \(detail)")
            }
            throw Failure(prompt == nil ? "fx exited with code \(process.terminationStatus). Check fx mcp list and server sign-in." : "fx exited with code \(process.terminationStatus). Check fx doctor.")
        }
        return data
    }
}
