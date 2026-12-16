import Darwin
import Foundation

/// How Review Ninja chooses which `fx` CLI executable and authentication mode to run.
public enum FXRuntimeMethod: String, CaseIterable, Sendable, Codable {
    /// Prefer a locally installed `fx` CLI, falling back to the embedded copy.
    case auto
    /// Use only a locally installed `fx` CLI from standard paths or `PATH`.
    case local
    /// Use Review Ninja's embedded `fx` binary with browser/device OAuth sign-in.
    case embeddedOAuth = "embedded-oauth"
    /// Use Review Ninja's embedded `fx` binary with a saved provider API key.
    case embeddedAPIKey = "embedded-api-key"

    /// Decodes a persisted value, migrating legacy `"embedded"` to `.embeddedOAuth`.
    public init?(storedValue: String) {
        if storedValue == "embedded" {
            self = .embeddedOAuth
            return
        }
        self.init(rawValue: storedValue)
    }

    public var label: String {
        switch self {
        case .auto: "Auto"
        case .local: "Local CLI"
        case .embeddedOAuth: "Embedded - Sign In"
        case .embeddedAPIKey: "Embedded - API Key"
        }
    }

    public var isEmbedded: Bool {
        self == .embeddedOAuth || self == .embeddedAPIKey
    }
}

/// Model token providers supported by `fx login`.
public enum FXProvider: String, CaseIterable, Sendable, Codable, Identifiable {
    case vercel
    case google
    case codex
    case grok

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .vercel: "Vercel AI Gateway"
        case .google: "Google"
        case .codex: "ChatGPT (Codex)"
        case .grok: "Grok"
        }
    }

    /// Subcommand argument passed to `fx login <cliName>` and `fx logout <cliName>`.
    public var cliName: String { rawValue }

    /// Value passed to `FX_PROVIDER` when injecting an API key.
    public var envProviderName: String {
        switch self {
        case .vercel: "gateway"
        case .google: "google"
        case .codex: "codex"
        case .grok: "grok"
        }
    }

    /// Environment variable for API-key authentication, when the provider supports it.
    public var apiKeyEnvName: String? {
        switch self {
        case .vercel: "AI_GATEWAY_API_KEY"
        case .google: "GEMINI_API_KEY"
        case .codex, .grok: nil
        }
    }

    public var supportsAPIKey: Bool { apiKeyEnvName != nil }

    public static let apiKeyProviders: [FXProvider] = allCases.filter(\.supportsAPIKey)

    public var apiKeyPlaceholder: String {
        switch self {
        case .vercel: "vck_…"
        case .google: "AIza…"
        case .codex, .grok: ""
        }
    }

    public var signInDescription: String {
        switch self {
        case .vercel: "Vercel AI Gateway (browser sign-in or API key)"
        case .google: "Google AI Ultra (browser sign-in) or Gemini API key"
        case .codex: "ChatGPT subscription (browser sign-in)"
        case .grok: "Grok subscription (browser sign-in)"
        }
    }
}

/// Which concrete binary source was selected at runtime.
public enum FXBinarySource: String, Sendable, Equatable, Codable {
    case local
    case embedded

    public var label: String {
        switch self {
        case .local: "Local CLI"
        case .embedded: "Embedded"
        }
    }
}

/// Resolved `fx` executable ready to spawn.
public struct FXResolvedBinary: Sendable, Equatable {
    public let path: String
    public let source: FXBinarySource
    public let isBundled: Bool

    public init(path: String, source: FXBinarySource, isBundled: Bool) {
        self.path = path
        self.source = source
        self.isBundled = isBundled
    }
}

/// Parsed subset of `fx status --json`.
public struct FXAuthStatus: Sendable, Equatable {
    public let authenticated: Bool
    public let auth: String
    public let authRefreshable: Bool
    public let authHelp: String?
    public let team: String?
    public let model: String?
    public let fxHome: String?

    public init(
        authenticated: Bool,
        auth: String,
        authRefreshable: Bool = false,
        authHelp: String? = nil,
        team: String? = nil,
        model: String? = nil,
        fxHome: String? = nil
    ) {
        self.authenticated = authenticated
        self.auth = auth
        self.authRefreshable = authRefreshable
        self.authHelp = authHelp
        self.team = team
        self.model = model
        self.fxHome = fxHome
    }
}

/// Snapshot of available `fx` binaries and authentication status.
public struct FXRuntimeSnapshot: Sendable, Equatable {
    public var localPath: String?
    public var localVersion: String?
    public var embeddedPath: String?
    public var embeddedVersion: String?
    public var embeddedIsBundled: Bool
    public var activeSource: FXBinarySource?
    public var status: FXAuthStatus?
    public var hasSavedAPIKey: Bool
    public var savedAPIKeyProvider: FXProvider?

    public static let empty = FXRuntimeSnapshot(
        localPath: nil,
        localVersion: nil,
        embeddedPath: nil,
        embeddedVersion: nil,
        embeddedIsBundled: false,
        activeSource: nil,
        status: nil,
        hasSavedAPIKey: false,
        savedAPIKeyProvider: nil
    )

    public init(
        localPath: String?,
        localVersion: String?,
        embeddedPath: String?,
        embeddedVersion: String?,
        embeddedIsBundled: Bool,
        activeSource: FXBinarySource?,
        status: FXAuthStatus?,
        hasSavedAPIKey: Bool,
        savedAPIKeyProvider: FXProvider?
    ) {
        self.localPath = localPath
        self.localVersion = localVersion
        self.embeddedPath = embeddedPath
        self.embeddedVersion = embeddedVersion
        self.embeddedIsBundled = embeddedIsBundled
        self.activeSource = activeSource
        self.status = status
        self.hasSavedAPIKey = hasSavedAPIKey
        self.savedAPIKeyProvider = savedAPIKeyProvider
    }

    /// What `Auto` chooses right now: prefers local, falls back to embedded (API key if saved, else Sign In).
    public var autoSource: FXBinarySource? {
        if localPath != nil { return .local }
        if embeddedPath != nil { return .embedded }
        return nil
    }

    public var autoMethod: FXRuntimeMethod? {
        if localPath != nil { return .local }
        if embeddedPath != nil { return hasSavedAPIKey ? .embeddedAPIKey : .embeddedOAuth }
        return nil
    }

    public var autoLabel: String {
        switch autoMethod {
        case .local: "Auto (Local CLI)"
        case .embeddedAPIKey: "Auto (Embedded - API Key)"
        case .embeddedOAuth: "Auto (Embedded - Sign In)"
        case .auto, nil: "Auto (None)"
        }
    }

    public var hasLocal: Bool { localPath != nil }
    public var hasEmbedded: Bool { embeddedPath != nil }
}

/// Runtime settings controlling how `fx` is located and invoked.
public struct FXRuntimeConfiguration: Sendable, Equatable {
    public var method: FXRuntimeMethod
    public var apiKeyProvider: FXProvider?
    public var apiKey: String?
    public var bundledBinaryPath: String?
    public var managedBinaryPath: String
    public var embeddedHomePath: String
    public var environment: [String: String]

    public init(
        method: FXRuntimeMethod = .auto,
        apiKeyProvider: FXProvider? = nil,
        apiKey: String? = nil,
        bundledBinaryPath: String? = FXRuntimeConfiguration.defaultBundledBinaryPath(),
        managedBinaryPath: String = FXRuntimeConfiguration.defaultManagedBinaryPath(),
        embeddedHomePath: String = FXRuntimeConfiguration.defaultEmbeddedHomePath(),
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        self.method = method
        self.apiKeyProvider = apiKeyProvider
        self.apiKey = apiKey
        self.bundledBinaryPath = bundledBinaryPath
        self.managedBinaryPath = managedBinaryPath
        self.embeddedHomePath = embeddedHomePath
        self.environment = environment
    }

    private final class SharedBox: @unchecked Sendable {
        let lock = NSLock()
        var value = FXRuntimeConfiguration()
    }

    private static let sharedBox = SharedBox()

    /// Process-wide configuration kept in sync with the user's Settings → Logins choices.
    public static var shared: FXRuntimeConfiguration {
        get {
            sharedBox.lock.lock()
            defer { sharedBox.lock.unlock() }
            return sharedBox.value
        }
        set {
            sharedBox.lock.lock()
            sharedBox.value = newValue
            sharedBox.lock.unlock()
        }
    }

    public static func defaultApplicationSupportDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Review Ninja", isDirectory: true)
    }

    public static func defaultBundledBinaryPath(bundle: Bundle = .main) -> String? {
        let helper = bundle.bundleURL.appendingPathComponent("Contents/Helpers/fx").path
        return helper
    }

    public static func defaultManagedBinaryPath() -> String {
        defaultApplicationSupportDirectory()
            .appendingPathComponent("bin", isDirectory: true)
            .appendingPathComponent("fx")
            .path
    }

    public static func defaultEmbeddedHomePath() -> String {
        defaultApplicationSupportDirectory()
            .appendingPathComponent("fx-home", isDirectory: true)
            .path
    }

    /// Standard PATH directories searched for a user-installed local `fx` binary.
    public func searchDirectories() -> [String] {
        let files = FileManager.default
        let home = environment["HOME"] ?? files.homeDirectoryForCurrentUser.path
        return ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"]
            + (environment["PATH"] ?? "").split(separator: ":").map(String.init)
    }

    /// Finds a locally installed `fx` binary on this Mac, if any.
    public func resolveLocalBinary() -> FXResolvedBinary? {
        let files = FileManager.default
        let excluded = Set([bundledBinaryPath, managedBinaryPath].compactMap { $0 })
        guard let bin = searchDirectories()
            .filter({ $0.hasPrefix("/") && !$0.contains("/node_modules/") })
            .map({ "\($0)/fx" })
            .first(where: { !excluded.contains($0) && files.isExecutableFile(atPath: $0) })
        else {
            return nil
        }
        return FXResolvedBinary(path: bin, source: .local, isBundled: false)
    }

    /// Finds Review Ninja's embedded `fx` binary (app bundle helper first, then app-managed download).
    public func resolveEmbeddedBinary() -> FXResolvedBinary? {
        let files = FileManager.default
        if let bundled = bundledBinaryPath, files.isExecutableFile(atPath: bundled) {
            return FXResolvedBinary(path: bundled, source: .embedded, isBundled: true)
        }
        if files.isExecutableFile(atPath: managedBinaryPath) {
            return FXResolvedBinary(path: managedBinaryPath, source: .embedded, isBundled: false)
        }
        return nil
    }

    /// Resolves the `fx` binary according to `method` (`auto` prefers local, falls back to embedded).
    public func resolveBinary() -> FXResolvedBinary? {
        switch method {
        case .auto:
            resolveLocalBinary() ?? resolveEmbeddedBinary()
        case .local:
            resolveLocalBinary()
        case .embeddedOAuth, .embeddedAPIKey:
            resolveEmbeddedBinary()
        }
    }

    /// Whether the saved provider API key should be injected for `binary` under the active `method`.
    public func shouldInjectAPIKey(for binary: FXResolvedBinary) -> Bool {
        guard binary.source == .embedded else { return false }
        switch method {
        case .embeddedAPIKey:
            return true
        case .auto:
            return !(apiKey?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        case .local, .embeddedOAuth:
            return false
        }
    }

    /// Builds the subprocess environment for running `binary`.
    ///
    /// - Parameters:
    ///   - binary: The resolved `fx` binary.
    ///   - isolatedProfilePath: When set (e.g. for isolated MCP endpoint inspection), overrides `FX_HOME`
    ///     so `fx` sees only that temporary profile.
    ///   - includeAPIKey: Whether to inject the saved provider API key (disable during OAuth login/logout).
    public func processEnvironment(
        for binary: FXResolvedBinary,
        isolatedProfilePath: String? = nil,
        includeAPIKey: Bool = true
    ) -> [String: String] {
        var env = environment
        env["PATH"] = searchDirectories().joined(separator: ":")

        if binary.source == .embedded {
            env["FX_AUTO_UPGRADE"] = "0"
            env["FX_DISABLE_KEYCHAIN"] = "1"
            if isolatedProfilePath == nil {
                env["FX_HOME"] = embeddedHomePath
            }
            if includeAPIKey,
               shouldInjectAPIKey(for: binary),
               let provider = apiKeyProvider,
               let envKey = provider.apiKeyEnvName,
               let trimmed = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines),
               !trimmed.isEmpty
            {
                env["FX_PROVIDER"] = provider.envProviderName
                env[envKey] = trimmed
            }
        }

        if let isolatedProfilePath {
            env["FX_HOME"] = isolatedProfilePath
        }

        return env
    }

    /// Ensures the embedded `FX_HOME` directory exists with `0700` permissions when using embedded `fx`.
    public func ensureEmbeddedHomeExists() throws {
        let files = FileManager.default
        if !files.fileExists(atPath: embeddedHomePath) {
            try files.createDirectory(
                atPath: embeddedHomePath,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        }
    }
}

/// A numbered interactive choice presented by `fx login` (e.g. selecting a Vercel team).
public struct FXLoginChoice: Sendable, Equatable, Identifiable {
    public let value: String
    public let label: String
    public let isDefault: Bool
    public var id: String { value }

    public init(value: String, label: String, isDefault: Bool) {
        self.value = value
        self.label = label
        self.isDefault = isDefault
    }
}

/// An interactive numbered prompt emitted by `fx login` after browser authorization.
public struct FXLoginChoicePrompt: Sendable, Equatable {
    public let title: String
    public let choices: [FXLoginChoice]

    public init(title: String, choices: [FXLoginChoice]) {
        self.title = title
        self.choices = choices
    }
}

/// Active `fx login <provider>` OAuth session driven from the app.
public final class FXProviderLoginSession: @unchecked Sendable {
    public let provider: FXProvider
    public let authorizeURL: URL
    public let userCode: String?
    public let acceptsManualInput: Bool
    private let lock = NSLock()
    private var outcome: Result<Void, Error>?
    private var waiters: [CheckedContinuation<Void, Error>] = []
    private var promptState: FXLoginChoicePrompt?
    private var promptObserver: (@Sendable (FXLoginChoicePrompt?) -> Void)?
    private let sendInputHandler: @Sendable (String) -> Void
    private let resetScanHandler: @Sendable () -> Void
    private let cancelProcess: @Sendable () -> Void

    init(
        provider: FXProvider,
        authorizeURL: URL,
        userCode: String?,
        acceptsManualInput: Bool,
        sendInput: @escaping @Sendable (String) -> Void,
        resetScan: @escaping @Sendable () -> Void = {},
        cancelProcess: @escaping @Sendable () -> Void
    ) {
        self.provider = provider
        self.authorizeURL = authorizeURL
        self.userCode = userCode
        self.acceptsManualInput = acceptsManualInput
        self.sendInputHandler = sendInput
        self.resetScanHandler = resetScan
        self.cancelProcess = cancelProcess
    }

    /// The active post-authorization choice prompt (such as Vercel team selection), if `fx` is waiting on one.
    public var currentPrompt: FXLoginChoicePrompt? {
        lock.lock()
        defer { lock.unlock() }
        return promptState
    }

    /// Registers a callback invoked whenever `fx` enters or clears an interactive choice prompt.
    public func observePrompt(_ handler: @escaping @Sendable (FXLoginChoicePrompt?) -> Void) {
        lock.lock()
        promptObserver = handler
        let current = promptState
        lock.unlock()
        handler(current)
    }

    /// Sends a chosen numbered option to `fx login` and clears the active prompt.
    public func selectChoice(_ value: String) {
        resetScanHandler()
        updatePrompt(nil)
        sendInputHandler(value)
    }

    /// Sends a pasted callback URL or verification code to the running `fx login` process.
    public func submitManualInput(_ value: String) {
        sendInputHandler(value)
    }

    /// Cancels the running `fx login` subprocess.
    public func cancel() {
        cancelProcess()
        resolve(.failure(FXPreview.Failure("Sign-in cancelled.")))
    }

    /// Suspends until the `fx login` process completes or fails.
    public func waitForCompletion() async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                lock.lock()
                if let outcome {
                    lock.unlock()
                    cont.resume(with: outcome)
                } else {
                    waiters.append(cont)
                    lock.unlock()
                }
            }
        } onCancel: {
            cancel()
        }
    }

    func updatePrompt(_ prompt: FXLoginChoicePrompt?) {
        lock.lock()
        if promptState == prompt {
            lock.unlock()
            return
        }
        promptState = prompt
        let observer = promptObserver
        lock.unlock()
        observer?(prompt)
    }

    func resolve(_ result: Result<Void, Error>) {
        lock.lock()
        guard outcome == nil else {
            lock.unlock()
            return
        }
        outcome = result
        promptState = nil
        let observer = promptObserver
        let pending = waiters
        waiters.removeAll()
        lock.unlock()
        observer?(nil)
        for waiter in pending {
            waiter.resume(with: result)
        }
    }
}

/// Manages detecting, installing, inspecting, and authenticating `fx` binaries.
public enum FXRuntimeManager {
    private static let latestVersionURL = URL(string: "https://releases.fx.sh/latest.txt")!

    /// Parses a device verification code (e.g. `Code: JPLM-HMFM`) from `fx login` output.
    public static func extractUserCode(from text: String) -> String? {
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.lowercased().hasPrefix("code:") else { continue }
            let rest = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if !rest.isEmpty, rest.count <= 32 {
                return rest
            }
        }
        return nil
    }

    /// Extracts an HTTPS authorization URL from `fx login` stdout.
    public static func extractAuthorizeURL(from text: String) -> URL? {
        for rawLine in text.split(whereSeparator: \.isNewline) {
            for rawToken in rawLine.split(whereSeparator: \.isWhitespace) {
                let token = rawToken.trimmingCharacters(in: CharacterSet(charactersIn: "<>\"'()[].,;"))
                guard token.hasPrefix("https://"),
                      let url = URL(string: token),
                      MCPOAuthDiscovery.isSafeOAuthURL(url, allowLoopback: false)
                else { continue }
                return url
            }
        }
        return nil
    }

    /// Parses a numbered interactive choice prompt (such as Vercel team selection) from `fx login` output.
    public static func extractChoicePrompt(from text: String) -> FXLoginChoicePrompt? {
        let lines = text.components(separatedBy: .newlines)
        guard !lines.isEmpty else { return nil }

        // Find the last non-empty prompt line like "Team [1]:" or "Model [1]:".
        var promptLineIndex: Int?
        var defaultValue: String?
        for idx in stride(from: lines.count - 1, through: 0, by: -1) {
            let trimmed = lines[idx].trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            if let match = trimmed.wholeMatch(of: /[A-Za-z][A-Za-z0-9 _-]*\[(\d+)\]:/) {
                promptLineIndex = idx
                defaultValue = String(match.1)
            }
            break
        }
        guard let promptIndex = promptLineIndex else { return nil }

        // Collect contiguous numbered options immediately preceding the prompt line.
        var choices: [FXLoginChoice] = []
        var cursor = promptIndex - 1
        while cursor >= 0 {
            let trimmed = lines[cursor].trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                if choices.isEmpty {
                    cursor -= 1
                    continue
                }
                break
            }
            if let match = trimmed.wholeMatch(of: /(\d+)\.\s+(.+)/) {
                let value = String(match.1)
                var label = String(match.2).trimmingCharacters(in: .whitespaces)
                var isDefault = (value == defaultValue)
                if label.hasSuffix(" (default)") {
                    label = String(label.dropLast(" (default)".count)).trimmingCharacters(in: .whitespaces)
                    isDefault = true
                }
                choices.append(FXLoginChoice(value: value, label: label, isDefault: isDefault))
                cursor -= 1
            } else {
                break
            }
        }
        guard !choices.isEmpty else { return nil }
        choices.reverse()

        // Find the heading line ending with ":" just above the options.
        var title = "Choose an option"
        var headingCursor = cursor
        while headingCursor >= 0 && headingCursor >= cursor - 5 {
            let trimmed = lines[headingCursor].trimmingCharacters(in: .whitespaces)
            if trimmed.hasSuffix(":"), trimmed.count > 1 {
                title = String(trimmed.dropLast()).trimmingCharacters(in: .whitespaces)
                break
            }
            headingCursor -= 1
        }

        return FXLoginChoicePrompt(title: title, choices: choices)
    }

    /// Parses `fx status --json` output into `FXAuthStatus`.
    public static func parseStatusJSON(_ data: Data) -> FXAuthStatus? {
        struct RawStatus: Decodable {
            let auth: String?
            let auth_refreshable: Bool?
            let auth_help: String?
            let team: String?
            let model: String?
            let fx_home: String?
        }
        guard let raw = try? JSONDecoder().decode(RawStatus.self, from: data),
              let auth = raw.auth, !auth.isEmpty
        else { return nil }
        let authenticated = auth.lowercased() != "missing"
        return FXAuthStatus(
            authenticated: authenticated,
            auth: auth,
            authRefreshable: raw.auth_refreshable ?? false,
            authHelp: raw.auth_help,
            team: raw.team,
            model: raw.model,
            fxHome: raw.fx_home
        )
    }

    /// Detects local & embedded `fx` binaries, their versions, and current auth status.
    public static func detect(configuration: FXRuntimeConfiguration) async -> FXRuntimeSnapshot {
        let local = configuration.resolveLocalBinary()
        let embedded = configuration.resolveEmbeddedBinary()
        let active = configuration.resolveBinary()

        async let localVersion: String? = readVersionIfPresent(binary: local, configuration: configuration)
        async let embeddedVersion: String? = readVersionIfPresent(binary: embedded, configuration: configuration)
        async let status: FXAuthStatus? = readStatusIfPresent(binary: active, configuration: configuration)

        let hasKey = !(configuration.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        return FXRuntimeSnapshot(
            localPath: local?.path,
            localVersion: await localVersion,
            embeddedPath: embedded?.path,
            embeddedVersion: await embeddedVersion,
            embeddedIsBundled: embedded?.isBundled ?? false,
            activeSource: active?.source,
            status: await status,
            hasSavedAPIKey: hasKey,
            savedAPIKeyProvider: hasKey ? configuration.apiKeyProvider : nil
        )
    }

    private static func readVersionIfPresent(
        binary: FXResolvedBinary?,
        configuration: FXRuntimeConfiguration
    ) async -> String? {
        guard let binary else { return nil }
        return await readVersion(binary: binary, configuration: configuration)
    }

    private static func readStatusIfPresent(
        binary: FXResolvedBinary?,
        configuration: FXRuntimeConfiguration
    ) async -> FXAuthStatus? {
        guard let binary else { return nil }
        return await readStatus(binary: binary, configuration: configuration)
    }

    /// Runs `<fx> --version` with a short timeout.
    public static func readVersion(binary: FXResolvedBinary, configuration: FXRuntimeConfiguration) async -> String? {
        guard let data = try? await runQuick(
            binary: binary,
            arguments: ["--version"],
            configuration: configuration,
            includeAPIKey: false,
            timeoutSeconds: 4
        ) else { return nil }
        let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !text.isEmpty else { return nil }
        return text.split(whereSeparator: \.isNewline).first.map(String.init)
    }

    /// Runs `<fx> status --json` to inspect current authentication and default model.
    public static func readStatus(binary: FXResolvedBinary, configuration: FXRuntimeConfiguration) async -> FXAuthStatus? {
        if binary.source == .embedded {
            try? configuration.ensureEmbeddedHomeExists()
        }
        guard let data = try? await runQuick(
            binary: binary,
            arguments: ["status", "--json"],
            configuration: configuration,
            includeAPIKey: true,
            timeoutSeconds: 6
        ) else { return nil }
        return parseStatusJSON(data)
    }

    /// Downloads the latest official `fx` binary for macOS into `destinationPath`.
    public static func installEmbedded(
        to destinationPath: String = FXRuntimeConfiguration.defaultManagedBinaryPath(),
        session: URLSession = .shared
    ) async throws -> String {
        let (versionData, versionResponse) = try await session.data(from: latestVersionURL)
        guard let http = versionResponse as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw FXPreview.Failure("Could not check the latest fx release from releases.fx.sh.")
        }
        let version = String(data: versionData, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard version.hasPrefix("v"),
              version.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" })
        else {
            throw FXPreview.Failure("Received an invalid fx release version.")
        }

        #if arch(arm64)
        let arch = "aarch64"
        #elseif arch(x86_64)
        let arch = "x86_64"
        #else
        throw FXPreview.Failure("Unsupported CPU architecture for embedded fx.")
        #endif

        guard let archiveURL = URL(string: "https://releases.fx.sh/\(version)/fx-macos-\(arch).tar.gz") else {
            throw FXPreview.Failure("Could not build fx download URL.")
        }

        let (archiveData, archiveResponse) = try await session.data(from: archiveURL)
        guard let archiveHTTP = archiveResponse as? HTTPURLResponse, (200..<300).contains(archiveHTTP.statusCode) else {
            throw FXPreview.Failure("Could not download embedded fx \(version).")
        }

        let files = FileManager.default
        let staging = files.temporaryDirectory.appendingPathComponent("review-ninja-fx-\(UUID().uuidString)")
        try files.createDirectory(at: staging, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: staging) }

        let archiveFile = staging.appendingPathComponent("fx.tar.gz")
        try archiveData.write(to: archiveFile)

        try await extractTarGz(archiveFile: archiveFile, into: staging)

        let extracted = staging.appendingPathComponent("fx")
        guard files.fileExists(atPath: extracted.path) else {
            throw FXPreview.Failure("Downloaded fx archive did not contain an executable.")
        }
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: extracted.path)

        let destinationURL = URL(fileURLWithPath: destinationPath)
        let parentDir = destinationURL.deletingLastPathComponent()
        try files.createDirectory(at: parentDir, withIntermediateDirectories: true)

        let tempDest = parentDir.appendingPathComponent(".fx.\(UUID().uuidString)")
        try files.moveItem(at: extracted, to: tempDest)
        if files.fileExists(atPath: destinationURL.path) {
            _ = try files.replaceItemAt(destinationURL, withItemAt: tempDest)
        } else {
            try files.moveItem(at: tempDest, to: destinationURL)
        }

        return version
    }

    /// Starts an interactive browser/device OAuth login through `fx login <provider>` with `FX_NO_OPEN_BROWSER=1`.
    public static func startProviderLogin(
        provider: FXProvider,
        configuration: FXRuntimeConfiguration
    ) async throws -> FXProviderLoginSession {
        guard let binary = configuration.resolveBinary() else {
            throw FXPreview.Failure("No fx runtime is available. Install fx or download Embedded fx first.")
        }
        if binary.source == .embedded {
            try configuration.ensureEmbeddedHomeExists()
        }

        let files = FileManager.default
        let cwd = files.temporaryDirectory.appendingPathComponent("review-ninja-fx-login-\(UUID().uuidString)")
        try files.createDirectory(at: cwd, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])

        var env = configuration.processEnvironment(for: binary, includeAPIKey: false)
        env["FX_NO_OPEN_BROWSER"] = "1"
        env["FX_AUTO_UPGRADE"] = "0"

        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary.path)
        process.arguments = ["login", provider.cliName]
        process.currentDirectoryURL = cwd
        process.environment = env

        let input = Pipe()
        let output = Pipe()
        let errorPipe = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errorPipe

        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do {
            try process.run()
        } catch {
            try? files.removeItem(at: cwd)
            throw error
        }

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
            try? input.fileHandleForWriting.close()
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
        let startupTimeout = TimerHandle(after: 15, action: stop)
        let overallTimeout = TimerHandle(after: 300, action: stop)

        final class StartState: @unchecked Sendable {
            let lock = NSLock()
            var startCont: CheckedContinuation<FXProviderLoginSession, Error>?
            var session: FXProviderLoginSession?
            var pendingCompletion: Result<Void, Error>?
            var scanOffset = 0
            var collectedCount = 0
            var stderrData = Data()
        }
        let state = StartState()

        // Drain stderr concurrently so a full stderr pipe can never block the child process.
        let stderrDone = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            let data = (try? errorPipe.fileHandleForReading.readToEnd()) ?? Data()
            state.lock.lock()
            state.stderrData = data
            state.lock.unlock()
            stderrDone.signal()
        }

        let sendInput: @Sendable (String) -> Void = { value in
            let writer = input.fileHandleForWriting
            _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
            if let data = "\(value)\n".data(using: .utf8) {
                try? writer.write(contentsOf: data)
            }
        }

        let resetScan: @Sendable () -> Void = {
            state.lock.lock()
            state.scanOffset = state.collectedCount
            state.lock.unlock()
        }

        return try await withTaskCancellationHandler {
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
                            state.lock.lock()
                            state.collectedCount = collected.count
                            state.lock.unlock()
                        }

                        if !foundURL, let text = String(data: collected, encoding: .utf8),
                           let url = Self.extractAuthorizeURL(from: text)
                        {
                            // For Vercel device flow, wait a beat if "Code:" hasn't arrived in the same chunk yet.
                            let code = Self.extractUserCode(from: text)
                            if provider == .vercel, code == nil, !text.contains("Waiting for") {
                                continue
                            }
                            foundURL = true
                            startupTimeout.cancel()
                            state.lock.lock()
                            state.scanOffset = collected.count
                            state.lock.unlock()
                            let created = FXProviderLoginSession(
                                provider: provider,
                                authorizeURL: url,
                                userCode: code,
                                acceptsManualInput: provider == .google || provider == .grok,
                                sendInput: sendInput,
                                resetScan: resetScan,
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
                        } else if foundURL {
                            state.lock.lock()
                            let offset = min(state.scanOffset, collected.count)
                            let activeSession = state.session
                            state.lock.unlock()
                            if let activeSession,
                               let tail = String(data: collected.subdata(in: offset..<collected.count), encoding: .utf8),
                               let prompt = Self.extractChoicePrompt(from: tail)
                            {
                                activeSession.updatePrompt(prompt)
                            }
                        }
                    }

                    _ = exited.wait(timeout: .now() + .seconds(5))
                    _ = stderrDone.wait(timeout: .now() + .seconds(2))
                    startupTimeout.cancel()
                    overallTimeout.cancel()
                    try? input.fileHandleForWriting.close()
                    try? FileManager.default.removeItem(at: cwd)

                    state.lock.lock()
                    let stderrData = state.stderrData
                    state.lock.unlock()

                    let completion: Result<Void, Error>
                    if process.terminationReason == .exit && process.terminationStatus == 0 {
                        completion = .success(())
                    } else {
                        let stderrText = String(data: stderrData, encoding: .utf8)?
                            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        let message = stderrText.isEmpty
                            ? "\(provider.label) sign-in did not complete. Try again."
                            : stderrText
                        completion = .failure(FXPreview.Failure(message))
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
                        if case .failure(let error) = completion {
                            startCont.resume(throwing: error)
                        } else {
                            startCont.resume(throwing: FXPreview.Failure("Could not start \(provider.label) sign-in."))
                        }
                    }
                }
            }
        } onCancel: {
            startupTimeout.cancel()
            overallTimeout.cancel()
            stop()
        }
    }

    /// Signs out of the specified provider (or all providers when `provider` is nil) in the active `fx` runtime.
    public static func logout(provider: FXProvider? = nil, configuration: FXRuntimeConfiguration) async {
        guard let binary = configuration.resolveBinary() else { return }
        if binary.source == .embedded {
            try? configuration.ensureEmbeddedHomeExists()
        }
        let targets: [FXProvider] = provider.map { [$0] } ?? FXProvider.allCases
        for target in targets {
            _ = try? await runQuick(
                binary: binary,
                arguments: ["logout", target.cliName],
                configuration: configuration,
                includeAPIKey: false,
                timeoutSeconds: 6
            )
        }
    }

    private static func runQuick(
        binary: FXResolvedBinary,
        arguments: [String],
        configuration: FXRuntimeConfiguration,
        includeAPIKey: Bool,
        timeoutSeconds: Int
    ) async throws -> Data {
        let files = FileManager.default
        let cwd = files.temporaryDirectory.appendingPathComponent("review-ninja-fx-\(UUID().uuidString)")
        try files.createDirectory(at: cwd, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: cwd) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary.path)
        process.arguments = arguments
        process.currentDirectoryURL = cwd
        process.environment = configuration.processEnvironment(for: binary, includeAPIKey: includeAPIKey)

        let output = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice

        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        try process.run()

        let stop: @Sendable () -> Void = {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
        let deadline = DispatchTime.now() + .seconds(timeoutSeconds)
        let timeout = DispatchWorkItem(block: stop)
        DispatchQueue.global().asyncAfter(deadline: deadline, execute: timeout)
        defer { timeout.cancel() }

        let data: Data = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        let collected = try output.fileHandleForReading.readToEnd() ?? Data()
                        guard exited.wait(timeout: deadline) == .success else {
                            throw FXPreview.Failure("fx timed out.")
                        }
                        cont.resume(returning: collected)
                    } catch {
                        stop()
                        cont.resume(throwing: error)
                    }
                }
            }
        } onCancel: { stop() }

        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            throw FXPreview.Failure("fx exited with status \(process.terminationStatus).")
        }
        return data
    }

    private static func extractTarGz(archiveFile: URL, into directory: URL) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
                process.arguments = ["-xzf", archiveFile.path, "-C", directory.path]
                process.standardInput = FileHandle.nullDevice
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                do {
                    try process.run()
                    process.waitUntilExit()
                    if process.terminationReason == .exit && process.terminationStatus == 0 {
                        cont.resume()
                    } else {
                        cont.resume(throwing: FXPreview.Failure("Could not extract downloaded fx archive."))
                    }
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }
}
