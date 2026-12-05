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
        case .keychain: "Keychain"
        }
    }
}

enum Credentials {
    private static let service = "dev.review-ninja.github"
    private static let account = "token"
    private static let cursorService = "dev.review-ninja.cursor"
    private static let cursorAccount = "api-key"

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
}
