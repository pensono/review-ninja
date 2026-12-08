import Foundation

/// A session pinned in Cursor's agents window.
public struct CursorSession: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var name: String
    /// The folder the agent works in; nil for cloud agents and chats without one.
    public var folder: String?
    /// The repository the folder is a checkout of, to tell sessions in different ones apart.
    public var project: String?
    /// The branch it last worked on, as Cursor recorded it or as checked out in `folder`.
    public var branch: String?
    /// Nil when Cursor keeps nothing about the session on this computer, as for cloud agents.
    public var updatedAt: Date?
    /// GitHub repositories (`"owner/repo"` in lower case) configured as remotes of `folder`.
    public var repos: [String]

    public init(
        id: String, name: String, folder: String? = nil, project: String? = nil, branch: String? = nil,
        updatedAt: Date? = nil, repos: [String] = []
    ) {
        self.id = id
        self.name = name
        self.folder = folder
        self.project = project
        self.branch = branch
        self.updatedAt = updatedAt
        self.repos = repos
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, folder, project, branch, updatedAt, repos
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        folder = try container.decodeIfPresent(String.self, forKey: .folder)
        project = try container.decodeIfPresent(String.self, forKey: .project)
        branch = try container.decodeIfPresent(String.self, forKey: .branch)
        updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt)
        repos = try container.decodeIfPresent([String].self, forKey: .repos) ?? []
    }

    /// Cursor names cloud agents with this prefix.
    public var isCloud: Bool { id.hasPrefix("bc-") }

    /// The id used when pinning or remembering this session alongside pull requests.
    public var savedID: String { Self.savedID(for: id) }

    public static func savedID(for id: String) -> String { "session:\(id)" }

    /// Whether this session is working on `pull`'s open branch.
    public func matches(_ pull: PullSummary) -> Bool {
        guard pull.state == .open, let branch, !branch.isEmpty, pull.headRefName == branch else { return false }
        let full = "\(pull.ref.owner)/\(pull.ref.repo)".lowercased()
        if !repos.isEmpty { return repos.contains(full) }
        return project?.lowercased() == pull.ref.repo.lowercased()
    }
}

/// The first Cursor session working on `pull`, if any.
public func session(for pull: PullSummary, in sessions: [CursorSession]) -> CursorSession? {
    sessions.first { $0.matches(pull) }
}

/// Sessions that do not match any open pull request in `pulls`.
public func sessionsWithoutPull(_ sessions: [CursorSession], pulls: [PullSummary]) -> [CursorSession] {
    let open = pulls.filter { $0.state == .open && $0.headRefName != nil }
    guard !open.isEmpty else { return sessions }
    return sessions.filter { session in !open.contains { session.matches($0) } }
}

/// Metadata stored by Grok Build in `~/.grok/agent-host-daemon/sessions/<sessionId>/meta.json`.
struct SessionMeta: Decodable {
    var sessionId: String?
    var title: String?
    var isArchived: Bool?
    var pinnedAtMs: Double?
    var updatedAtMs: Double?
    var createdAtMs: Double?
    var workspacePaths: [String]?
    var latestRootBlobIdHex: String?
}

/// The repository a folder is a checkout of: the one a Grok Build or Cursor worktree was made from, else the
/// folder's name.
func projectOf(_ folder: String) -> String {
    let parts = folder.split(whereSeparator: { $0 == "/" || $0 == "\\" }).map(String.init)
    if let at = parts.lastIndex(of: "worktrees"), parts.count > at + 2 {
        let isCursor = at > 0 && parts[at - 1] == ".cursor"
        let isGrokBuild = at > 1 && parts[at - 2] == ".grok" && parts[at - 1] == "build-desktop"
        if isCursor || isGrokBuild {
            return parts[at + 1]
        }
    }
    return parts.last ?? folder
}

/// Converts a Grok Build `meta.json` record into a `CursorSession` when it is pinned and not archived.
func readSession(fallbackID: String, meta: SessionMeta) -> CursorSession? {
    guard meta.isArchived != true else { return nil }
    guard let pinnedAt = meta.pinnedAtMs, pinnedAt.isFinite, pinnedAt > 0 else { return nil }
    let id = meta.sessionId?.trimmingCharacters(in: .whitespacesAndNewlines)
    let sessionID = (id?.isEmpty == false ? id! : fallbackID)
    guard !sessionID.isEmpty else { return nil }
    let folder = meta.workspacePaths?.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    let named = meta.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let timestampMs = meta.updatedAtMs ?? meta.createdAtMs
    return CursorSession(
        id: sessionID,
        name: named.isEmpty ? "New Agent" : named,
        folder: folder,
        project: folder.map(projectOf),
        branch: nil,
        updatedAt: timestampMs.map { Date(timeIntervalSince1970: $0 / 1000) }
    )
}

/// Most recently updated first; those without a timestamp last.
func bySessionUpdate(_ a: CursorSession, _ b: CursorSession) -> Bool {
    (a.updatedAt ?? .distantPast) > (b.updatedAt ?? .distantPast)
}

/// Reads the live branch and GitHub remotes (`"owner/repo"`) directly from a checkout's `.git` metadata.
func gitMetadata(in folder: String) -> (branch: String?, repos: [String]) {
    let fm = FileManager.default
    let folderURL = URL(fileURLWithPath: folder)
    let dotGit = folderURL.appendingPathComponent(".git")
    var isDir: ObjCBool = false
    guard fm.fileExists(atPath: dotGit.path, isDirectory: &isDir) else { return (nil, []) }

    let gitDir: URL
    if isDir.boolValue {
        gitDir = dotGit
    } else if let pointer = try? String(contentsOf: dotGit, encoding: .utf8) {
        let trimmed = pointer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("gitdir:") else { return (nil, []) }
        let target = trimmed.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
        gitDir = URL(fileURLWithPath: target, relativeTo: folderURL).standardizedFileURL
    } else {
        return (nil, [])
    }

    var branch: String?
    if let head = try? String(contentsOf: gitDir.appendingPathComponent("HEAD"), encoding: .utf8) {
        let trimmed = head.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("ref: refs/heads/") {
            branch = String(trimmed.dropFirst("ref: refs/heads/".count))
        }
    }

    let commonDir: URL
    if let common = try? String(contentsOf: gitDir.appendingPathComponent("commondir"), encoding: .utf8) {
        let target = common.trimmingCharacters(in: .whitespacesAndNewlines)
        commonDir = target.isEmpty ? gitDir : URL(fileURLWithPath: target, relativeTo: gitDir).standardizedFileURL
    } else {
        commonDir = gitDir
    }

    var repos: [String] = []
    if let config = try? String(contentsOf: commonDir.appendingPathComponent("config"), encoding: .utf8) {
        var inRemote = false
        for rawLine in config.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                inRemote = line.lowercased().hasPrefix("[remote ")
                continue
            }
            guard inRemote, let equals = line.firstIndex(of: "=") else { continue }
            let key = line[..<equals].trimmingCharacters(in: .whitespaces).lowercased()
            guard key == "url" else { continue }
            let value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            if let repo = githubRepo(ofRemote: value), !repos.contains(repo) {
                repos.append(repo)
            }
        }
    }
    return (branch, repos)
}

public enum CursorStore {
    /// Where Grok Build's local agent host daemon keeps sessions; `GROK_BUILD_DIR` points elsewhere.
    public static var userDirectory: URL {
        if let custom = ProcessInfo.processInfo.environment["GROK_BUILD_DIR"], !custom.isEmpty {
            return URL(fileURLWithPath: custom)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".grok/agent-host-daemon")
    }

    /// Whether Grok Build's local sessions directory exists on this Mac.
    public static func hasLocalDatabase(in directory: URL = userDirectory) -> Bool {
        var isDir: ObjCBool = false
        let sessionsPath = directory.appendingPathComponent("sessions").path
        return FileManager.default.fileExists(atPath: sessionsPath, isDirectory: &isDir) && isDir.boolValue
    }

    /// The sessions pinned in Grok Build, leaving out archived ones.
    public static func pinnedSessions(in directory: URL = userDirectory) -> [CursorSession] {
        let fm = FileManager.default
        let sessionsDir = directory.appendingPathComponent("sessions", isDirectory: true)
        guard let entries = try? fm.contentsOfDirectory(
            at: sessionsDir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let decoder = JSONDecoder()
        var sessions: [CursorSession] = []
        for entry in entries {
            let metaURL = entry.appendingPathComponent("meta.json")
            guard let data = try? Data(contentsOf: metaURL),
                let meta = try? decoder.decode(SessionMeta.self, from: data),
                var session = readSession(fallbackID: entry.lastPathComponent, meta: meta)
            else { continue }
            if let folder = session.folder {
                let metaGit = gitMetadata(in: folder)
                if let liveBranch = metaGit.branch { session.branch = liveBranch }
                session.repos = metaGit.repos
            }
            sessions.append(session)
        }
        return sessions.sorted(by: bySessionUpdate)
    }
}
