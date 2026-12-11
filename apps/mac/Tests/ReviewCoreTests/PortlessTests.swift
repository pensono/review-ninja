import Foundation
import Testing

@testable import ReviewCore

@Suite("PortlessStore")
struct PortlessTests {
    @Test("formats app labels and route URLs cleanly")
    func labelsAndURLs() {
        #expect(PortlessStore.appLabel(for: "6075da.research.localhost") == "Local · research")
        #expect(PortlessStore.appLabel(for: "admin.localhost") == "Local · admin")
        #expect(PortlessStore.appLabel(for: "keyset-partial-loading-count.admin.localhost") == "Local · admin")

        #expect(
            PortlessStore.routeURL(hostname: "6075da.research.localhost", tls: true, proxyPort: 443)?.absoluteString
                == "https://6075da.research.localhost/"
        )
        #expect(
            PortlessStore.routeURL(hostname: "app.localhost", tls: false, proxyPort: 1355)?.absoluteString
                == "http://app.localhost:1355/"
        )
    }

    @Test("discovers live routes from state dir and resolves monorepo git worktrees")
    func discoversAndMatchesRoutes() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("portless-test-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }

        let stateDir = root.appendingPathComponent("state")
        let repoDir = root.appendingPathComponent("worktree-a")
        let appSubdir = repoDir.appendingPathComponent("apps/research")
        let dotGit = repoDir.appendingPathComponent(".git")

        try fm.createDirectory(at: stateDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: appSubdir, withIntermediateDirectories: true)
        try fm.createDirectory(at: dotGit, withIntermediateDirectories: true)

        try "ref: refs/heads/cursor/6075da\n".write(
            to: dotGit.appendingPathComponent("HEAD"), atomically: true, encoding: .utf8)
        try "[remote \"origin\"]\n\turl = git@github.com:regbase/regbase-research.git\n".write(
            to: dotGit.appendingPathComponent("config"), atomically: true, encoding: .utf8)

        try "100\n".write(to: stateDir.appendingPathComponent("proxy.pid"), atomically: true, encoding: .utf8)
        try "443\n".write(to: stateDir.appendingPathComponent("proxy.port"), atomically: true, encoding: .utf8)
        try "1\n".write(to: stateDir.appendingPathComponent("proxy.tls"), atomically: true, encoding: .utf8)
        try """
        [
          { "hostname": "6075da.research.localhost", "port": 4747, "pid": 200 },
          { "hostname": "dead.research.localhost", "port": 4748, "pid": 300 }
        ]
        """.write(to: stateDir.appendingPathComponent("routes.json"), atomically: true, encoding: .utf8)

        let sessions = PortlessStore.activeSessions(
            in: stateDir,
            isAlive: { $0 == 100 || $0 == 200 },
            cwdForPID: { $0 == 200 ? appSubdir.path : nil }
        )

        #expect(sessions.count == 1)
        #expect(sessions[0].hostname == "6075da.research.localhost")
        #expect(sessions[0].url.absoluteString == "https://6075da.research.localhost/")
        #expect(sessions[0].label == "Local · research")
        #expect(sessions[0].branch == "cursor/6075da")
        #expect(sessions[0].repos == ["regbase/regbase-research"])

        let byBranch = PortlessStore.matching(
            sessions,
            repo: "Regbase/regbase-research",
            branch: "cursor/6075da"
        )
        #expect(byBranch.count == 1)

        let wrongBranch = PortlessStore.matching(
            sessions,
            repo: "regbase/regbase-research",
            branch: "main"
        )
        #expect(wrongBranch.isEmpty)

        let byFolder = PortlessStore.matching(sessions, folder: repoDir.path)
        #expect(byFolder.count == 1)
    }

    @Test("returns nothing when the portless proxy pid is dead")
    func deadProxyReturnsEmpty() throws {
        let fm = FileManager.default
        let stateDir = fm.temporaryDirectory.appendingPathComponent("portless-dead-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: stateDir) }
        try fm.createDirectory(at: stateDir, withIntermediateDirectories: true)

        try "999\n".write(to: stateDir.appendingPathComponent("proxy.pid"), atomically: true, encoding: .utf8)
        try """
        [{ "hostname": "app.localhost", "port": 4000, "pid": 200 }]
        """.write(to: stateDir.appendingPathComponent("routes.json"), atomically: true, encoding: .utf8)

        let sessions = PortlessStore.activeSessions(
            in: stateDir,
            isAlive: { $0 == 200 },
            cwdForPID: { _ in nil }
        )
        #expect(sessions.isEmpty)
    }
}
