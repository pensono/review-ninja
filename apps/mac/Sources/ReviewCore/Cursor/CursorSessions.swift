import Foundation

/// A session pinned in Cursor's agents window.
public struct CursorSession: Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    /// The folder the agent works in; nil for cloud agents and chats without one.
    public var folder: String?
    /// The repository the folder is a checkout of, to tell sessions in different ones apart.
    public var project: String?
    /// The branch it last worked on, as Cursor recorded it.
    public var branch: String?
    /// Nil when Cursor keeps nothing about the session on this computer, as for cloud agents.
    public var updatedAt: Date?

    public init(
        id: String, name: String, folder: String? = nil, project: String? = nil, branch: String? = nil,
        updatedAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.folder = folder
        self.project = project
        self.branch = branch
        self.updatedAt = updatedAt
    }

    /// Cursor names cloud agents with this prefix.
    public var isCloud: Bool { id.hasPrefix("bc-") }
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

public enum CursorStore {
    /// Where Cursor keeps its settings and sessions; `CURSOR_USER_DIR` points elsewhere.
    public static var userDirectory: URL {
        if let custom = ProcessInfo.processInfo.environment["CURSOR_USER_DIR"] {
            return URL(fileURLWithPath: custom)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Cursor/User")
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
        return pins.compactMap { id in
            readSession(id: id, row: byID[id]) { draftTitle(db.item("cursorDiskKV", "composerData:\(id)")) }
        }
        .sorted(by: bySessionUpdate)
    }
}
