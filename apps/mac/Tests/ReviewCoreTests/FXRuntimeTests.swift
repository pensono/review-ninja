import Foundation
import Testing

@testable import ReviewCore

@Suite("fx runtime & provider auth")
struct FXRuntimeTests {
    private func makeFakeExecutable(at url: URL, script: String = "#!/bin/sh\necho 0.0.20\n") throws {
        let files = FileManager.default
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try script.write(to: url, atomically: true, encoding: .utf8)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    @Test("Auto prefers local fx and falls back to embedded when local is missing")
    func autoPrefersLocalThenFallsBackToEmbedded() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }

        let localBin = root.appendingPathComponent("home/.local/bin/fx")
        let bundledBin = root.appendingPathComponent("bundle/Contents/Helpers/fx")
        let managedBin = root.appendingPathComponent("app-support/bin/fx")
        let fxHome = root.appendingPathComponent("app-support/fx-home").path

        try makeFakeExecutable(at: bundledBin)
        try makeFakeExecutable(at: managedBin)

        // With only embedded present, Auto selects bundled embedded.
        let envWithoutLocal = ["HOME": root.appendingPathComponent("home").path, "PATH": "/nonexistent"]
        let configEmbeddedOnly = FXRuntimeConfiguration(
            method: .auto,
            bundledBinaryPath: bundledBin.path,
            managedBinaryPath: managedBin.path,
            embeddedHomePath: fxHome,
            environment: envWithoutLocal
        )
        let fallback = configEmbeddedOnly.resolveBinary()
        #expect(fallback == FXResolvedBinary(path: bundledBin.path, source: .embedded, isBundled: true))

        // Once local fx exists, Auto prefers local over embedded.
        try makeFakeExecutable(at: localBin)
        let preferred = configEmbeddedOnly.resolveBinary()
        #expect(preferred == FXResolvedBinary(path: localBin.path, source: .local, isBundled: false))

        // Explicit .embeddedOAuth and .embeddedAPIKey pick bundled embedded even when local exists.
        var configEmbedded = configEmbeddedOnly
        configEmbedded.method = .embeddedOAuth
        #expect(configEmbedded.resolveBinary() == FXResolvedBinary(path: bundledBin.path, source: .embedded, isBundled: true))
        configEmbedded.method = .embeddedAPIKey
        #expect(configEmbedded.resolveBinary() == FXResolvedBinary(path: bundledBin.path, source: .embedded, isBundled: true))

        // Legacy stored "embedded" migrates to .embeddedOAuth.
        #expect(FXRuntimeMethod(storedValue: "embedded") == .embeddedOAuth)

        // Explicit .local returns nil when local is removed.
        try files.removeItem(at: localBin)
        var configLocal = configEmbeddedOnly
        configLocal.method = .local
        #expect(configLocal.resolveBinary() == nil)
    }

    @Test("Embedded environment isolates FX_HOME, separates Sign In vs API Key modes, and preserves local")
    func processEnvironmentIsolationAndApiKeys() {
        let config = FXRuntimeConfiguration(
            method: .embeddedAPIKey,
            apiKeyProvider: .vercel,
            apiKey: "vck_secret_123",
            bundledBinaryPath: "/app/Contents/Helpers/fx",
            managedBinaryPath: "/support/bin/fx",
            embeddedHomePath: "/support/fx-home",
            environment: ["HOME": "/Users/test", "PATH": "/usr/bin"]
        )
        let embedded = FXResolvedBinary(path: "/app/Contents/Helpers/fx", source: .embedded, isBundled: true)
        let env = config.processEnvironment(for: embedded)
        #expect(env["FX_AUTO_UPGRADE"] == "0")
        #expect(env["FX_DISABLE_KEYCHAIN"] == "1")
        #expect(env["FX_HOME"] == "/support/fx-home")
        #expect(env["FX_PROVIDER"] == "gateway")
        #expect(env["AI_GATEWAY_API_KEY"] == "vck_secret_123")

        // Embedded - Sign In never injects a saved API key.
        var oauthConfig = config
        oauthConfig.method = .embeddedOAuth
        let oauthEnv = oauthConfig.processEnvironment(for: embedded)
        #expect(oauthEnv["FX_HOME"] == "/support/fx-home")
        #expect(oauthEnv["FX_PROVIDER"] == nil)
        #expect(oauthEnv["AI_GATEWAY_API_KEY"] == nil)

        // Isolated MCP inspection overrides FX_HOME so embedded profile is not exposed.
        let isolatedEnv = config.processEnvironment(for: embedded, isolatedProfilePath: "/tmp/iso/.fx")
        #expect(isolatedEnv["FX_HOME"] == "/tmp/iso/.fx")

        // OAuth login omits API key injection.
        let loginEnv = config.processEnvironment(for: embedded, includeAPIKey: false)
        #expect(loginEnv["AI_GATEWAY_API_KEY"] == nil)
        #expect(loginEnv["FX_PROVIDER"] == nil)

        // Local binary does not force embedded FX_HOME, disable keychain, or inject embedded API keys.
        let local = FXResolvedBinary(path: "/Users/test/.local/bin/fx", source: .local, isBundled: false)
        let localEnv = config.processEnvironment(for: local)
        #expect(localEnv["FX_HOME"] == nil)
        #expect(localEnv["FX_DISABLE_KEYCHAIN"] == nil)
        #expect(localEnv["FX_PROVIDER"] == nil)
        #expect(localEnv["AI_GATEWAY_API_KEY"] == nil)
    }

    @Test("Parses authorize URL, device verification code, and fx status JSON")
    func parsesLoginOutputAndStatus() {
        let vercelOut = """
            Open https://vercel.com/oauth/device?user_code=JPLM-HMFM
            Code: JPLM-HMFM

            Waiting for authentication...
            """
        #expect(FXRuntimeManager.extractAuthorizeURL(from: vercelOut)?.absoluteString == "https://vercel.com/oauth/device?user_code=JPLM-HMFM")
        #expect(FXRuntimeManager.extractUserCode(from: vercelOut) == "JPLM-HMFM")

        let googleOut = """
            Open this URL to sign in with Google:
            https://accounts.google.com/o/oauth2/v2/auth?client_id=123&redirect_uri=http%3A%2F%2F127.0.0.1%3A51087%2Foauth2callback
            """
        #expect(FXRuntimeManager.extractAuthorizeURL(from: googleOut)?.host == "accounts.google.com")
        #expect(FXRuntimeManager.extractUserCode(from: googleOut) == nil)

        let signedInData = Data("""
            {"kind":"status","model":"google/gemini-4-neon","auth":"fx login","auth_refreshable":true,"team":"regbase","fx_home":"/Users/test/.fx"}
            """.utf8)
        let signedIn = FXRuntimeManager.parseStatusJSON(signedInData)
        #expect(signedIn?.authenticated == true)
        #expect(signedIn?.team == "regbase")
        #expect(signedIn?.model == "google/gemini-4-neon")

        let missingData = Data("""
            {"kind":"status","model":"google/gemini-4-neon","auth":"missing","auth_refreshable":false,"auth_help":"Run fx login"}
            """.utf8)
        let missing = FXRuntimeManager.parseStatusJSON(missingData)
        #expect(missing?.authenticated == false)
        #expect(missing?.auth == "missing")
    }

    @Test("In-app provider login drives fx login with FX_NO_OPEN_BROWSER=1 and captures URL + code")
    func providerLoginSessionFlow() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }

        let embeddedBin = root.appendingPathComponent("bin/fx")
        let fxHome = root.appendingPathComponent("fx-home").path
        try makeFakeExecutable(at: embeddedBin, script: """
            #!/bin/sh
            if [ "$1" = "login" ] && [ "$2" = "vercel" ]; then
              test "$FX_NO_OPEN_BROWSER" = "1" || exit 2
              test "$FX_AUTO_UPGRADE" = "0" || exit 3
              test "$FX_DISABLE_KEYCHAIN" = "1" || exit 4
              test "$FX_HOME" = "\(fxHome)" || exit 5
              echo "Open https://vercel.com/oauth/device?user_code=ABCD-1234"
              echo "Code: ABCD-1234"
              echo ""
              echo "Waiting for authentication..."
              sleep 0.1
              exit 0
            fi
            exit 1
            """)

        let config = FXRuntimeConfiguration(
            method: .embeddedOAuth,
            bundledBinaryPath: nil,
            managedBinaryPath: embeddedBin.path,
            embeddedHomePath: fxHome,
            environment: ["HOME": root.path, "PATH": "/nonexistent"]
        )

        let session = try await FXRuntimeManager.startProviderLogin(provider: .vercel, configuration: config)
        #expect(session.provider == .vercel)
        #expect(session.authorizeURL.absoluteString == "https://vercel.com/oauth/device?user_code=ABCD-1234")
        #expect(session.userCode == "ABCD-1234")
        try await session.waitForCompletion()
    }

    @Test("In-app provider login surfaces Vercel team selection prompt and sends chosen team on stdin")
    func providerLoginTeamSelectionPrompt() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }

        let embeddedBin = root.appendingPathComponent("bin/fx")
        let fxHome = root.appendingPathComponent("fx-home").path
        try makeFakeExecutable(at: embeddedBin, script: """
            #!/bin/sh
            echo "Open https://vercel.com/oauth/device?user_code=TEAM-9999"
            echo "Code: TEAM-9999"
            echo ""
            echo "Waiting for authentication..."
            sleep 0.05
            echo ""
            echo "Select a Vercel team for AI Gateway:"
            echo "Model requests will use the selected team."
            echo ""
            echo "  1. Regbase (regbase) (default)"
            echo "  2. Personal (personal)"
            printf "Team [1]: "
            read choice
            test "$choice" = "2" || exit 9
            echo "Selected Vercel team: Personal (personal)."
            exit 0
            """)

        let config = FXRuntimeConfiguration(
            method: .embeddedOAuth,
            bundledBinaryPath: nil,
            managedBinaryPath: embeddedBin.path,
            embeddedHomePath: fxHome,
            environment: ["HOME": root.path, "PATH": "/nonexistent"]
        )

        let session = try await FXRuntimeManager.startProviderLogin(provider: .vercel, configuration: config)
        let receivedPrompt: FXLoginChoicePrompt = await withCheckedContinuation { cont in
            final class Once: @unchecked Sendable {
                let lock = NSLock()
                var resumed = false
            }
            let once = Once()
            session.observePrompt { prompt in
                guard let prompt else { return }
                once.lock.lock()
                let shouldResume = !once.resumed
                once.resumed = true
                once.lock.unlock()
                if shouldResume {
                    cont.resume(returning: prompt)
                }
            }
        }
        #expect(receivedPrompt.title == "Select a Vercel team for AI Gateway")
        #expect(receivedPrompt.choices == [
            FXLoginChoice(value: "1", label: "Regbase (regbase)", isDefault: true),
            FXLoginChoice(value: "2", label: "Personal (personal)", isDefault: false),
        ])
        session.selectChoice("2")
        try await session.waitForCompletion()
    }

    @Test("FXPreview uses embedded runtime when Auto has no local fx")
    func fxPreviewUsesEmbeddedFallback() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }

        let embeddedBin = root.appendingPathComponent("bin/fx")
        let fxHome = root.appendingPathComponent("fx-home").path
        try makeFakeExecutable(at: embeddedBin, script: """
            #!/bin/sh
            test "$FX_AUTO_UPGRADE" = "0" || exit 2
            test "$FX_HOME" = "\(fxHome)" || exit 3
            echo '{"servers":[{"name":"embedded-srv","source":"profile","transport":"stdio","status":"not_started"}]}'
            """)

        let config = FXRuntimeConfiguration(
            method: .auto,
            bundledBinaryPath: nil,
            managedBinaryPath: embeddedBin.path,
            embeddedHomePath: fxHome,
            environment: ["HOME": root.path, "PATH": "/nonexistent"]
        )

        let servers = try await FXPreview(folder: nil, runtime: config).servers()
        #expect(servers.map(\.name) == ["embedded-srv"])
    }
}
