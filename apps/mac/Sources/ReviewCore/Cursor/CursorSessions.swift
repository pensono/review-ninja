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

/// A row of Cursor's `composerHeaders` table, which holds a summary of each session.
struct HeaderRow {
    var id: String
    var archived: Bool
    /// Milliseconds since the epoch.
    var updatedAt: Double?
    /// The summary itself, as JSON.
    var value: String
}

private struct Header: Decodable {
    struct Workspace: Decodable {
        struct Location: Decodable { var fsPath: String? }
        var uri: Location?
    }
    struct Repo: Decodable {
        struct Branch: Decodable {
            var branchName: String?
            var lastInteractionAt: Double?
        }
        var repoPath: String?
        var branches: [Branch]?
    }
    var name: String?
    var workspaceIdentifier: Workspace?
    var trackedGitRepos: [Repo]?
}

/// The session ids in Cursor's `cursor/pinnedComposers` setting, in the order pinned.
func parsePins(_ value: String?) -> [String] {
    guard let data = value?.data(using: .utf8), let parsed = try? JSONSerialization.jsonObject(with: data) as? [Any]
    else { return [] }
    return parsed.compactMap { $0 as? String }
}

/// The first line of a session's unsent prompt, which names a draft that has no name of its own yet.
func draftTitle(_ composerData: String?) -> String? {
    guard let data = composerData?.data(using: .utf8),
        let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let text = object["text"] as? String,
        let line = text.split(separator: "\n").map({ $0.trimmingCharacters(in: .whitespaces) }).first(where: {
            !$0.isEmpty
        })
    else { return nil }
    return line.count > 80 ? "\(line.prefix(79))…" : line
}

/// The repository a folder is a checkout of: the one a Cursor worktree was made from, else the folder's name.
func projectOf(_ folder: String) -> String {
    let parts = folder.split(whereSeparator: { $0 == "/" || $0 == "\\" }).map(String.init)
    if let at = parts.lastIndex(of: "worktrees"), at > 0, parts[at - 1] == ".cursor", parts.count > at + 2 {
        return parts[at + 1]
    }
    return parts.last ?? folder
}

/// A pinned session as its summary describes it. Nil when it is archived. A session with no summary on this
/// computer, such as a cloud agent, is listed without a folder. `draft` is asked only for a session with no name.
func readSession(id: String, row: HeaderRow?, draft: () -> String?) -> CursorSession? {
    guard let row else {
        return CursorSession(id: id, name: id.hasPrefix("bc-") ? "Cloud agent" : "Session")
    }
    if row.archived { return nil }
    let header = row.value.data(using: .utf8).flatMap { try? JSONDecoder().decode(Header.self, from: $0) }
    let repos = header?.trackedGitRepos ?? []
    let workspace = header?.workspaceIdentifier?.uri?.fsPath
    let repo = repos.first { $0.repoPath == workspace } ?? repos.first
    let folder = workspace ?? repo?.repoPath
    let latest = (repo?.branches ?? []).reduce(nil as Header.Repo.Branch?) { best, branch in
        (branch.lastInteractionAt ?? 0) >= (best?.lastInteractionAt ?? 0) ? branch : best
    }
    let named = header?.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return CursorSession(
        id: id,
        name: named.isEmpty ? draft() ?? "New Agent" : named,
        folder: folder,
        project: folder.map(projectOf),
        branch: latest?.branchName,
        updatedAt: row.updatedAt.map { Date(timeIntervalSince1970: $0 / 1000) })
}

/// Most recently updated first, as Cursor lists them; those it knows nothing about last.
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
    /// Where Cursor keeps its settings and sessions; `CURSOR_USER_DIR` points elsewhere.
    public static var userDirectory: URL {
        if let custom = ProcessInfo.processInfo.environment["CURSOR_USER_DIR"] {
            return URL(fileURLWithPath: custom)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Cursor/User")
    }

    /// Whether Cursor's local `state.vscdb` database exists on this Mac.
    public static func hasLocalDatabase(in directory: URL = userDirectory) -> Bool {
        FileManager.default.fileExists(
            atPath: directory.appendingPathComponent("globalStorage/state.vscdb").path
        )
    }

    /// The sessions pinned in Cursor's agents window, leaving out archived ones. The window keeps its pins in the
    /// storage of a window with no folder open, rather than with the rest of Cursor's settings.
    public static func pinnedSessions(in directory: URL = userDirectory) -> [CursorSession] {
        let pinsFile = directory.appendingPathComponent("workspaceStorage/empty-window/state.vscdb").path
        let pins = parsePins(ReadOnlyDatabase(path: pinsFile)?.item("ItemTable", "cursor/pinnedComposers"))
        guard !pins.isEmpty,
            let db = ReadOnlyDatabase(path: directory.appendingPathComponent("globalStorage/state.vscdb").path)
        else { return [] }
        let placeholders = Array(repeating: "?", count: pins.count).joined(separator: ", ")
        let rows = db.rows(
            """
            SELECT composerId, isArchived, lastUpdatedAt, value FROM composerHeaders
            WHERE composerId IN (\(placeholders))
            """, pins)
        var byID: [String: HeaderRow] = [:]
        for row in rows {
            guard let id = row[0] else { continue }
            byID[id] = HeaderRow(
                id: id, archived: row[1] == "1", updatedAt: row[2].flatMap(Double.init), value: row[3] ?? "")
        }
        return pins.compactMap { id -> CursorSession? in
            guard var session = readSession(id: id, row: byID[id], draft: {
                draftTitle(db.item("cursorDiskKV", "composerData:\(id)"))
            }) else { return nil }
            if let folder = session.folder {
                let meta = gitMetadata(in: folder)
                if let liveBranch = meta.branch { session.branch = liveBranch }
                session.repos = meta.repos
            }
            return session
        }
        .sorted(by: bySessionUpdate)
    }
}
