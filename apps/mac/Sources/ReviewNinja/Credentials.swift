import AppKit
import Foundation
import ReviewCore
import Security

/// Where the GitHub token in use came from.
enum TokenSource: String {
    /// The `GITHUB_TOKEN` environment variable.
    case environment
    /// The GitHub CLI's signed-in account.
    case cli
    /// A token the user pasted, kept in the Keychain.
    case keychain

    var label: String {
        switch self {
        case .environment: "GITHUB_TOKEN"
        case .cli: "GitHub CLI"
        case .keychain: "Personal Access Token"
        }
    }
}

/// How Review Ninja chooses a GitHub login credential.
enum GitHubLoginMethod: String, CaseIterable, Sendable {
    case auto
    case cli
    case token
    case environment

    var label: String {
        switch self {
        case .auto: "Auto"
        case .cli: "GitHub CLI"
        case .token: "Personal Access Token"
        case .environment: "GITHUB_TOKEN"
        }
    }
}

/// Snapshot of which GitHub login methods are currently available on this Mac.
struct DetectedGitHubLogins: Equatable, Sendable {
    var hasEnvironmentToken: Bool
    var cliInstalled: Bool
    var cliAuthenticated: Bool
    var hasKeychainToken: Bool

    static let empty = DetectedGitHubLogins(
        hasEnvironmentToken: false,
        cliInstalled: false,
        cliAuthenticated: false,
        hasKeychainToken: false
    )

    var autoMethod: GitHubLoginMethod? {
        if hasEnvironmentToken { return .environment }
        if cliAuthenticated { return .cli }
        if hasKeychainToken { return .token }
        return nil
    }

    var autoLabel: String {
        "Auto (\(autoMethod?.label ?? "None"))"
    }
}

/// How Review Ninja chooses a Cursor Cloud Agents API key.
enum CursorLoginMethod: String, CaseIterable, Sendable {
    case auto
    case keychain
    case environment

    var label: String {
        switch self {
        case .auto: "Auto"
        case .keychain: "API Key"
        case .environment: "CURSOR_API_KEY"
        }
    }
}

/// Snapshot of which Cursor credentials and local connections are currently available.
struct DetectedCursorLogins: Equatable, Sendable {
    var hasKeychainKey: Bool
    var hasEnvironmentKey: Bool
    var hasLocalDatabase: Bool = false
    var hasDesktopBridge: Bool = false

    var autoMethod: CursorLoginMethod? {
        if hasKeychainKey { return .keychain }
        if hasEnvironmentKey { return .environment }
        return nil
    }

    var autoLabel: String {
        "Auto (\(autoMethod?.label ?? "None"))"
    }

    var localLabel: String {
        switch (hasLocalDatabase, hasDesktopBridge) {
        case (true, true): "Read from filesystem & Desktop Bridge"
        case (true, false): "Read from filesystem"
        case (false, true): "Desktop Bridge"
        case (false, false): "Not Detected"
        }
    }
}

enum Credentials {
    static let githubTokenCreateURL = URL(
        string: "https://github.com/settings/tokens/new?scopes=repo,read:org&description=Review%20Ninja"
    )!
    static let githubCLIInstallURL = URL(string: "https://cli.github.com")!

    private static let service = "dev.review-ninja.github"
    private static let account = "token"
    private static let cursorService = "dev.review-ninja.cursor"
    private static let cursorAccount = "api-key"
    private static let fxService = "dev.review-ninja.fx"

    static var environmentToken: String? {
        if let token = UserDefaults.standard.string(forKey: "githubToken")?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !token.isEmpty
        {
            return token
        }
        guard let token = ProcessInfo.processInfo.environment["GITHUB_TOKEN"], !token.isEmpty else { return nil }
        return token
    }

    /// Overrides the GitHub API base URL when `-githubAPIURL` or `GITHUB_API_URL` is set (for example, to an emulator).
    static var githubAPIURL: URL {
        let configured =
            UserDefaults.standard.string(forKey: "githubAPIURL")
            ?? ProcessInfo.processInfo.environment["GITHUB_API_URL"]
        guard let raw = configured?.trimmingCharacters(in: .whitespacesAndNewlines),
            !raw.isEmpty,
            let url = URL(string: raw.hasSuffix("/") ? String(raw.dropLast()) : raw)
        else {
            return GitHubClient.defaultAPI
        }
        return url
    }

    static var cursorEnvironmentKey: String? {
        guard let key = ProcessInfo.processInfo.environment["CURSOR_API_KEY"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !key.isEmpty
        else { return nil }
        return key
    }

    private static var keychainQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    private static var cursorKeychainQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: cursorService,
            kSecAttrAccount as String: cursorAccount,
        ]
    }

    static func keychainToken() -> String? {
        var query = keychainQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    static func saveToKeychain(_ token: String) -> Bool {
        SecItemDelete(keychainQuery as CFDictionary)
        var item = keychainQuery
        item[kSecValueData as String] = Data(token.utf8)
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    static func deleteFromKeychain() {
        SecItemDelete(keychainQuery as CFDictionary)
    }

    static func cursorKeychainKey() -> String? {
        var query = cursorKeychainQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else {
            return nil
        }
        let key = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return key?.isEmpty == false ? key : nil
    }

    static func saveCursorKeyToKeychain(_ key: String) -> Bool {
        SecItemDelete(cursorKeychainQuery as CFDictionary)
        var item = cursorKeychainQuery
        item[kSecValueData as String] = Data(key.utf8)
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    static func deleteCursorKeyFromKeychain() {
        SecItemDelete(cursorKeychainQuery as CFDictionary)
    }

    private static func fxKeychainQuery(for provider: FXProvider) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: fxService,
            kSecAttrAccount as String: "api-key.\(provider.rawValue)",
        ]
    }

    static func fxKeychainAPIKey(for provider: FXProvider) -> String? {
        var query = fxKeychainQuery(for: provider)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else {
            return nil
        }
        let key = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return key?.isEmpty == false ? key : nil
    }

    static func saveFXAPIKeyToKeychain(_ key: String, for provider: FXProvider) -> Bool {
        let query = fxKeychainQuery(for: provider)
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData as String] = Data(key.utf8)
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    static func deleteFXAPIKeyFromKeychain(for provider: FXProvider? = nil) {
        if let provider {
            SecItemDelete(fxKeychainQuery(for: provider) as CFDictionary)
        } else {
            for target in FXProvider.allCases {
                SecItemDelete(fxKeychainQuery(for: target) as CFDictionary)
            }
        }
    }

    /// The GitHub CLI, if installed. Apps launched from Finder do not inherit the
    /// shell's PATH, so the usual install locations are checked directly.
    static var cliPath: String? {
        let candidates =
            ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh"]
            + (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map { "\($0)/gh" }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Asks the GitHub CLI for the token of its signed-in account.
    static func cliToken() async -> String? {
        guard let path = cliPath else { return nil }
        return await withCheckedContinuation { continuation in
            let process = Process()
            let output = Pipe()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = ["auth", "token"]
            process.standardOutput = output
            process.standardError = Pipe()
            process.terminationHandler = { process in
                let data = output.fileHandleForReading.readDataToEndOfFile()
                let token = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let usable = process.terminationStatus == 0 && token?.isEmpty == false
                continuation.resume(returning: usable ? token : nil)
            }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(returning: nil)
            }
        }
    }

    /// Detects which GitHub login methods currently have credentials available.
    static func detectGitHubLogins(cliTokenResult: String? = nil, probeCLI: Bool = true) async -> DetectedGitHubLogins {
        let installed = cliPath != nil
        let cliAuth: Bool
        if let cliTokenResult {
            cliAuth = !cliTokenResult.isEmpty
        } else if probeCLI && installed {
            cliAuth = await cliToken() != nil
        } else {
            cliAuth = false
        }
        return DetectedGitHubLogins(
            hasEnvironmentToken: environmentToken != nil,
            cliInstalled: installed,
            cliAuthenticated: cliAuth,
            hasKeychainToken: keychainToken() != nil
        )
    }

    /// Opens Terminal to run `gh auth login` (or opens the GitHub CLI install page if `gh` is missing).
    @MainActor
    static func startCLILoginFlow() {
        guard let path = cliPath else {
            NSWorkspace.shared.open(githubCLIInstallURL)
            return
        }
        let escaped = path.replacingOccurrences(of: "'", with: "'\\''")
        let script = """
            tell application "Terminal"
                activate
                do script "'\(escaped)' auth login"
            end tell
            """
        var error: NSDictionary?
        NSAppleScript(source: script)?.executeAndReturnError(&error)
        if error != nil {
            // Fallback: open Terminal without AppleEvents if Automation permission is denied.
            if let terminalURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") {
                NSWorkspace.shared.openApplication(at: terminalURL, configuration: .init())
            }
        }
    }
}
