import Darwin
import Foundation

/// A live dev server registered with `portless` (`~/.portless/routes.json`).
public struct PortlessSession: Equatable, Hashable, Sendable {
    public let hostname: String
    public let url: URL
    public let label: String
    public let port: Int
    public let pid: Int32
    public let cwd: String?
    public let repoRoot: String?
    public let branch: String?
    public let repos: [String]

    public init(
        hostname: String,
        url: URL,
        label: String,
        port: Int,
        pid: Int32,
        cwd: String? = nil,
        repoRoot: String? = nil,
        branch: String? = nil,
        repos: [String] = []
    ) {
        self.hostname = hostname
        self.url = url
        self.label = label
        self.port = port
        self.pid = pid
        self.cwd = cwd
        self.repoRoot = repoRoot
        self.branch = branch
        self.repos = repos
    }

    public var previewPage: PreviewPage {
        PreviewPage(label: label, url: url)
    }
}

private struct RawPortlessRoute: Decodable {
    let hostname: String
    let port: Int
    let pid: Int32
}

/// Discovers running `portless` dev servers on this Mac and matches them to git checkouts and branches.
public enum PortlessStore {
    /// Default state directories checked when `PORTLESS_STATE_DIR` is not set.
    public static func defaultStateDirectory() -> URL {
        if let custom = ProcessInfo.processInfo.environment["PORTLESS_STATE_DIR"], !custom.isEmpty {
            return URL(fileURLWithPath: custom)
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".portless")
        if FileManager.default.fileExists(atPath: home.appendingPathComponent("routes.json").path) {
            return home
        }
        let tmp = URL(fileURLWithPath: "/tmp/portless")
        if FileManager.default.fileExists(atPath: tmp.appendingPathComponent("routes.json").path) {
            return tmp
        }
        return home
    }

    /// Whether a process ID currently exists. `EPERM` means the process exists (e.g. elevated root proxy).
    public static func isProcessAlive(_ pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        if Darwin.kill(pid, 0) == 0 { return true }
        return errno == EPERM
    }

    /// Reads the working directory of a local process via `proc_pidinfo(PROC_PIDVNODEPATHINFO)`.
    public static func workingDirectory(of pid: Int32) -> String? {
        guard pid > 0 else { return nil }
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.stride)
        let bytes = proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size)
        guard bytes == size else { return nil }
        let path = withUnsafePointer(to: &info.pvi_cdir.vip_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) {
                String(cString: $0)
            }
        }
        return path.isEmpty ? nil : URL(fileURLWithPath: path).standardizedFileURL.path
    }

    /// Walks up from `folder` to the nearest directory containing a `.git` file or directory.
    public static func findGitRoot(from folder: String) -> String? {
        let fm = FileManager.default
        var current = URL(fileURLWithPath: folder).standardizedFileURL
        while true {
            let dotGit = current.appendingPathComponent(".git").path
            if fm.fileExists(atPath: dotGit) {
                return current.path
            }
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path { return nil }
            current = parent
        }
    }

    /// Builds a friendly chip label from a portless hostname, e.g. `6075da.research.localhost` -> `Local · research`.
    public static func appLabel(for hostname: String) -> String {
        let lower = hostname.lowercased()
        let stripped: String
        if lower.hasSuffix(".localhost") {
            stripped = String(lower.dropLast(".localhost".count))
        } else if lower.hasSuffix(".local") {
            stripped = String(lower.dropLast(".local".count))
        } else {
            stripped = lower
        }
        let segments = stripped.split(separator: ".").map(String.init).filter { !$0.isEmpty }
        guard let app = segments.last else { return "Local" }
        return "Local · \(app)"
    }

    /// Builds the browser URL for a portless route given proxy TLS/port settings.
    public static func routeURL(hostname: String, tls: Bool, proxyPort: Int) -> URL? {
        let scheme = tls ? "https" : "http"
        let isDefaultPort = (tls && proxyPort == 443) || (!tls && proxyPort == 80)
        let raw = isDefaultPort ? "\(scheme)://\(hostname)/" : "\(scheme)://\(hostname):\(proxyPort)/"
        return URL(string: raw)
    }

    /// Reads all live `portless` sessions from `stateDirectory`.
    public static func activeSessions(
        in stateDirectory: URL = defaultStateDirectory(),
        isAlive: (Int32) -> Bool = isProcessAlive,
        cwdForPID: (Int32) -> String? = workingDirectory(of:)
    ) -> [PortlessSession] {
        let fm = FileManager.default
        let routesFile = stateDirectory.appendingPathComponent("routes.json")
        guard fm.fileExists(atPath: routesFile.path) else { return [] }

        // Require the portless proxy itself to be running so stale routes.json entries aren't surfaced.
        if let pidText = try? String(contentsOf: stateDirectory.appendingPathComponent("proxy.pid"), encoding: .utf8),
           let proxyPID = Int32(pidText.trimmingCharacters(in: .whitespacesAndNewlines)),
           !isAlive(proxyPID)
        {
            return []
        }

        let portText = (try? String(contentsOf: stateDirectory.appendingPathComponent("proxy.port"), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let tlsText = (try? String(contentsOf: stateDirectory.appendingPathComponent("proxy.tls"), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let parsedPort = portText.flatMap(Int.init)
        let tls = tlsText == "1" || (tlsText == nil && parsedPort == 443)
        let proxyPort = parsedPort ?? (tls ? 443 : 80)

        guard let data = try? Data(contentsOf: routesFile),
              let routes = try? JSONDecoder().decode([RawPortlessRoute].self, from: data)
        else {
            return []
        }

        var gitCache: [String: (root: String?, branch: String?, repos: [String])] = [:]
        var sessions: [PortlessSession] = []

        for route in routes where route.pid > 0 && isAlive(route.pid) {
            guard let url = routeURL(hostname: route.hostname, tls: tls, proxyPort: proxyPort) else { continue }
            let cwd = cwdForPID(route.pid).map { URL(fileURLWithPath: $0).standardizedFileURL.path }
            let meta: (root: String?, branch: String?, repos: [String])
            if let cwd {
                if let cached = gitCache[cwd] {
                    meta = cached
                } else if let root = findGitRoot(from: cwd) {
                    let info = gitMetadata(in: root)
                    meta = (root, info.branch, info.repos)
                    gitCache[cwd] = meta
                } else {
                    meta = (nil, nil, [])
                    gitCache[cwd] = meta
                }
            } else {
                meta = (nil, nil, [])
            }

            sessions.append(
                PortlessSession(
                    hostname: route.hostname,
                    url: url,
                    label: appLabel(for: route.hostname),
                    port: route.port,
                    pid: route.pid,
                    cwd: cwd,
                    repoRoot: meta.root,
                    branch: meta.branch,
                    repos: meta.repos
                )
            )
        }

        return sessions
    }

    /// Matches live `portless` sessions to a local checkout folder and/or GitHub `(owner/repo, branch)`.
    public static func matching(
        _ sessions: [PortlessSession],
        folder: String? = nil,
        repo: String? = nil,
        repos: [String] = [],
        branch: String? = nil
    ) -> [PortlessSession] {
        let normalizedFolder = folder.map {
            let p = URL(fileURLWithPath: $0).standardizedFileURL.path
            return p.hasSuffix("/") && p.count > 1 ? String(p.dropLast()) : p
        }
        var normalizedRepos = Set(repos.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty })
        if let repo = repo?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !repo.isEmpty {
            normalizedRepos.insert(repo)
        }
        let normalizedBranch = branch?.trimmingCharacters(in: .whitespacesAndNewlines)

        var seenURLs: Set<URL> = []
        var matched: [PortlessSession] = []

        for session in sessions {
            let folderMatches: Bool = {
                guard let normalizedFolder else { return false }
                if let root = session.repoRoot, root == normalizedFolder { return true }
                if let cwd = session.cwd, cwd == normalizedFolder || cwd.hasPrefix(normalizedFolder + "/") {
                    return true
                }
                return false
            }()

            let branchMatches: Bool = {
                guard !normalizedRepos.isEmpty,
                      let normalizedBranch, !normalizedBranch.isEmpty,
                      let sessionBranch = session.branch
                else {
                    return false
                }
                return sessionBranch == normalizedBranch && session.repos.contains(where: { normalizedRepos.contains($0) })
            }()

            guard folderMatches || branchMatches else { continue }
            guard seenURLs.insert(session.url).inserted else { continue }
            matched.append(session)
        }

        return matched.sorted {
            if $0.label != $1.label { return $0.label.localizedCaseInsensitiveCompare($1.label) == .orderedAscending }
            return $0.hostname < $1.hostname
        }
    }

    /// Convenience helper returning `PreviewPage` entries for any live `portless` dev servers matching the branch/folder.
    public static func previewPages(
        folder: String? = nil,
        repo: String? = nil,
        repos: [String] = [],
        branch: String? = nil,
        in stateDirectory: URL = defaultStateDirectory()
    ) -> [PreviewPage] {
        let active = activeSessions(in: stateDirectory)
        return matching(active, folder: folder, repo: repo, repos: repos, branch: branch).map(\.previewPage)
    }
}
