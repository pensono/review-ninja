import Foundation

/// A direct child of a directory in a branch or working tree.
public struct DirectoryEntry: Hashable, Sendable, Codable {
    public enum Kind: String, Hashable, Sendable, Codable {
        case file
        case dir
    }

    public var name: String
    public var path: String
    public var kind: Kind

    public init(name: String, path: String, kind: Kind) {
        self.name = name
        self.path = path
        self.kind = kind
    }
}

public struct TreeNode: Identifiable, Hashable, Sendable {
    /// The full path, which is unique among both directories and files.
    public var id: String
    /// What to show: the last path component, or several for a collapsed chain of directories.
    public var name: String
    /// Set for files; nil for directories.
    public var file: ChangedFile?
    /// Set for directories; nil for files.
    public var children: [TreeNode]?
    /// True for directories added solely from unchanged branch entries.
    public var isUnchanged: Bool

    public init(
        id: String,
        name: String,
        file: ChangedFile?,
        children: [TreeNode]?,
        isUnchanged: Bool = false
    ) {
        self.id = id
        self.name = name
        self.file = file
        self.children = children
        self.isUnchanged = isUnchanged
    }

    public var path: String { id }
}

private final class Directory {
    var directories: [String: Directory] = [:]
    var files: [ChangedFile] = []
}

private func compareNames(_ a: String, _ b: String) -> Bool {
    a.compare(b, options: [.caseInsensitive, .numeric]) == .orderedAscending
}

/// Arranges changed files into a directory tree. Directories sort before files,
/// and a chain of directories with nothing else in them collapses into one row
/// (`src/lib/diff`), which keeps deep paths from wasting vertical space.
public func buildTree(_ files: [ChangedFile]) -> [TreeNode] {
    let root = Directory()
    for file in files {
        var directory = root
        for part in file.path.split(separator: "/").dropLast() {
            let name = String(part)
            if let next = directory.directories[name] {
                directory = next
            } else {
                let next = Directory()
                directory.directories[name] = next
                directory = next
            }
        }
        directory.files.append(file)
    }
    return nodes(root, prefix: "")
}

private func nodes(_ directory: Directory, prefix: String) -> [TreeNode] {
    var out: [TreeNode] = []
    for name in directory.directories.keys.sorted(by: compareNames) {
        var child = directory.directories[name]!
        var label = name
        var path = prefix + name
        while child.files.isEmpty, child.directories.count == 1, let only = child.directories.first {
            label += "/\(only.key)"
            path += "/\(only.key)"
            child = only.value
        }
        out.append(TreeNode(id: path, name: label, file: nil, children: nodes(child, prefix: path + "/")))
    }
    for file in directory.files.sorted(by: { compareNames($0.path, $1.path) }) {
        out.append(TreeNode(id: file.path, name: String(file.path.dropFirst(prefix.count)), file: file, children: nil))
    }
    return out
}

/// Merges direct unchanged entries into directories whose paths appear in `entriesByDir`,
/// without duplicating files or collapsed directory chains already present in `nodes`.
public func withUnchanged(_ nodes: [TreeNode], entriesByDir: [String: [DirectoryEntry]]) -> [TreeNode] {
    guard !entriesByDir.isEmpty else { return nodes }
    return nodes.map { mergeNode($0, entriesByDir: entriesByDir) }
}

private func mergeNode(_ node: TreeNode, entriesByDir: [String: [DirectoryEntry]]) -> TreeNode {
    guard node.file == nil else { return node }
    let existing = (node.children ?? []).map { mergeNode($0, entriesByDir: entriesByDir) }
    guard let entries = entriesByDir[node.path] else {
        var copy = node
        copy.children = existing
        return copy
    }

    let prefix = node.path.isEmpty ? "" : node.path + "/"
    var seenNames = Set<String>()
    for child in existing {
        let relative = child.path.hasPrefix(prefix) ? child.path.dropFirst(prefix.count) : Substring(child.name)
        if let first = relative.split(separator: "/", maxSplits: 1).first {
            seenNames.insert(String(first))
        }
    }

    var merged = existing
    for entry in entries where !seenNames.contains(entry.name) {
        seenNames.insert(entry.name)
        switch entry.kind {
        case .dir:
            let dirNode = TreeNode(id: entry.path, name: entry.name, file: nil, children: [], isUnchanged: true)
            merged.append(mergeNode(dirNode, entriesByDir: entriesByDir))
        case .file:
            let file = ChangedFile(path: entry.path, status: "unchanged")
            merged.append(TreeNode(id: entry.path, name: entry.name, file: file, children: nil))
        }
    }

    merged.sort { a, b in
        let aIsDir = a.file == nil
        let bIsDir = b.file == nil
        if aIsDir != bIsDir { return aIsDir }
        return compareNames(a.name, b.name)
    }

    var copy = node
    copy.children = merged
    return copy
}

/// A single visible row in a flattened file tree, ready for a non-nested list.
public struct FlatTreeRow: Identifiable, Hashable, Sendable {
    public var id: String { node.id }
    public var node: TreeNode
    public var depth: Int
    public var isExpanded: Bool

    public init(node: TreeNode, depth: Int, isExpanded: Bool) {
        self.node = node
        self.depth = depth
        self.isExpanded = isExpanded
    }
}

/// Flattens the visible portion of a file tree in display order, skipping children of collapsed directories.
public func flattenTree(_ nodes: [TreeNode], collapsed: Set<String>) -> [FlatTreeRow] {
    var out: [FlatTreeRow] = []
    func walk(_ list: [TreeNode], depth: Int) {
        for node in list {
            if node.file != nil {
                out.append(FlatTreeRow(node: node, depth: depth, isExpanded: false))
            } else {
                let expanded = !collapsed.contains(node.path)
                out.append(FlatTreeRow(node: node, depth: depth, isExpanded: expanded))
                if expanded, let children = node.children {
                    walk(children, depth: depth + 1)
                }
            }
        }
    }
    walk(nodes, depth: 0)
    return out
}

/// Every file in the order the tree displays them, which is the order navigation follows.
public func filesInTreeOrder(_ nodes: [TreeNode]) -> [ChangedFile] {
    var out: [ChangedFile] = []
    func walk(_ list: [TreeNode]) {
        for node in list {
            if let file = node.file { out.append(file) } else { walk(node.children ?? []) }
        }
    }
    walk(nodes)
    return out
}

/// Scores how well `query` matches `text` as a subsequence, favoring matches
/// at the start of words and in the file name. Returns nil when it does not match.
public func fuzzyScore(_ query: String, _ text: String) -> Int? {
    let needle = Array(query.lowercased().unicodeScalars.filter { $0 != " " })
    if needle.isEmpty { return 0 }
    let haystack = Array(text.lowercased().unicodeScalars)
    let nameStart = (haystack.lastIndex(of: "/") ?? -1) + 1

    var score = 0
    var position = 0
    var previousMatch = -2
    for scalar in needle {
        guard let found = haystack[position...].firstIndex(of: scalar) else { return nil }
        if found == previousMatch + 1 { score += 6 }
        if found == 0 || "/._- ".unicodeScalars.contains(haystack[found - 1]) { score += 4 }
        if found >= nameStart { score += 2 }
        score -= min(found - position, 4)
        previousMatch = found
        position = found + 1
    }
    return score
}
