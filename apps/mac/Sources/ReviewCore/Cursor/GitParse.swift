import Foundation

/// A line of `git status --porcelain=v1 -z`: a path and how it differs in the index and in the working tree.
struct StatusEntry: Equatable {
    var path: String
    /// Git's letter for the index compared with HEAD; a space when they agree.
    var index: Character
    /// Git's letter for the working tree compared with the index; `?` for an untracked file.
    var worktree: Character

    var isStaged: Bool { index != " " && index != "?" && index != "!" }
    var isUnstaged: Bool { worktree != " " && worktree != "!" }
}

/// Splits on a byte rather than on characters, since Swift reads "\r\n" as one character.
private func fields(_ text: String, _ separator: Unicode.Scalar) -> [String] {
    text.unicodeScalars.split(separator: separator, omittingEmptySubsequences: false).map { String(Substring($0)) }
}

func parseStatus(_ output: String) -> [StatusEntry] {
    let parts = fields(output, "\0")
    var entries: [StatusEntry] = []
    var i = 0
    while i < parts.count {
        let part = Array(parts[i].unicodeScalars)
        i += 1
        guard part.count >= 4 else { continue }
        let index = Character(part[0])
        entries.append(
            StatusEntry(path: String(String.UnicodeScalarView(part[3...])), index: index, worktree: Character(part[1])))
        // A rename or copy in the index is followed by the path it came from.
        if index == "R" || index == "C" { i += 1 }
    }
    return entries
}

/// Whether a file has nothing left to stage, which the file tree shows as viewed.
func isFullyStaged(_ entry: StatusEntry?) -> Bool {
    guard let entry else { return true }
    return !entry.isUnstaged
}

struct NumstatEntry: Equatable {
    var path: String
    var previousPath: String?
    var additions: Int
    var deletions: Int
}

/// Parses `git diff --numstat -z`, where a rename's two paths follow its counts as fields of their own.
func parseNumstat(_ output: String) -> [NumstatEntry] {
    let parts = fields(output, "\0")
    var entries: [NumstatEntry] = []
    var i = 0
    while i < parts.count {
        let columns = fields(parts[i], "\t")
        i += 1
        guard columns.count >= 3 else { continue }
        let count = { (text: String) in Int(text) ?? 0 }
        let path = columns[2...].joined(separator: "\t")
        if path.isEmpty {
            let previous = i < parts.count ? parts[i] : nil
            let current = i + 1 < parts.count ? parts[i + 1] : ""
            entries.append(
                NumstatEntry(
                    path: current, previousPath: previous, additions: count(columns[0]), deletions: count(columns[1])))
            i += 2
        } else {
            entries.append(
                NumstatEntry(path: path, previousPath: nil, additions: count(columns[0]), deletions: count(columns[1])))
        }
    }
    return entries
}

struct PatchSection: Equatable {
    var status: String
    /// The hunks, from the first `@@`, as GitHub gives them; nil for binary files and changes of mode alone.
    var patch: String?
}

/// Splits `git diff` output into its files, in the order git lists them.
func splitPatch(_ output: String) -> [PatchSection] {
    var sections: [PatchSection] = []
    var header: [String] = []
    var hunks: [String]?
    func finish() {
        let markers = [
            ("new file mode", "added"), ("deleted file mode", "removed"), ("rename from", "renamed"),
            ("copy from", "copied"),
        ]
        let status = markers.first { marker in header.contains { $0.hasPrefix(marker.0) } }?.1 ?? "modified"
        // Combined diffs, of files with conflicts, have hunks of a kind the diff view does not read.
        let combined = header.first.map { $0.hasPrefix("diff --cc") || $0.hasPrefix("diff --combined") } ?? false
        sections.append(PatchSection(status: status, patch: combined ? nil : hunks?.joined(separator: "\n")))
    }
    for line in fields(output, "\n") {
        if line.hasPrefix("diff --git ") || line.hasPrefix("diff --cc ") || line.hasPrefix("diff --combined ") {
            if !header.isEmpty { finish() }
            header = [line]
            hunks = nil
        } else if hunks != nil {
            hunks?.append(line)
        } else if line.hasPrefix("@@") {
            hunks = [line]
        } else if !header.isEmpty {
            header.append(line)
        }
    }
    if !header.isEmpty { finish() }
    // The output ends with a newline, which is not a line of the last hunk.
    for index in sections.indices where sections[index].patch?.unicodeScalars.last == "\n" {
        sections[index].patch?.unicodeScalars.removeLast()
    }
    return sections
}

/// The format `parseLog` reads: each commit's fields split by NUL, and the commits by a record separator.
let logFormat = "--format=%H%x00%P%x00%s%x00%an%x00%at%x1e"

/// Parses `git log` in `logFormat`, newest first as git lists them, into commits oldest first.
func parseLog(_ output: String) -> [PullCommit] {
    fields(output, "\u{1e}").compactMap { record -> PullCommit? in
        let parts = fields(record.hasPrefix("\n") ? String(record.dropFirst()) : record, "\0")
        guard parts.count >= 5, !parts[0].isEmpty, let seconds = TimeInterval(parts[4]) else { return nil }
        return PullCommit(
            oid: parts[0], shortOid: String(parts[0].prefix(7)), headline: parts[2],
            date: Date(timeIntervalSince1970: seconds), author: parts[3].isEmpty ? nil : Actor(login: parts[3]),
            parentOid: parts[1].split(separator: " ").first.map(String.init))
    }
    .reversed()
}

func countLines(_ data: Data) -> Int {
    guard !data.isEmpty else { return 0 }
    let newlines = data.reduce(0) { $1 == 10 ? $0 + 1 : $0 }
    return data.last == 10 ? newlines : newlines + 1
}

/// The GitHub repository a remote's URL names, as "owner/repo" in lower case; nil for a remote elsewhere.
func githubRepo(ofRemote url: String) -> String? {
    let pattern = /github\.com[:\/]([^\/\s]+)\/([^\/\s]+?)(?:\.git)?\/?$/.ignoresCase()
    guard let match = url.trimmingCharacters(in: .whitespaces).firstMatch(of: pattern) else { return nil }
    return "\(match.1)/\(match.2)".lowercased()
}

/// A path relative to the checkout that stays inside it. Pathspec magic is turned off where paths are used.
public func isSafePath(_ path: String) -> Bool {
    guard !path.isEmpty, !path.contains("\0"), !path.hasPrefix("/"), path.firstMatch(of: /^[A-Za-z]:/) == nil else {
        return false
    }
    return !path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).contains("..")
}
