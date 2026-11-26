import Foundation

public struct ExcerptLine: Hashable, Sendable {
    public enum Kind: Hashable, Sendable { case add, del, context }

    public var kind: Kind
    /// On the base for a removed line, on the head for an added one, and on the thread's side otherwise.
    public var number: Int?
    public var text: String
    /// Whether the thread is about this line, or only shows it as context.
    public var commented: Bool

    public init(kind: Kind, number: Int?, text: String, commented: Bool) {
        self.kind = kind
        self.number = number
        self.text = text
        self.commented = commented
    }
}

private struct ExcerptSource {
    var kind: ExcerptLine.Kind
    var old: Int?
    var new: Int?
    var text: String

    func number(on side: DiffSide) -> Int? { side == .left ? old : new }
}

private func parseHunk(_ hunk: String) -> [ExcerptSource] {
    var rows = hunk.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    if rows.last == "" { rows.removeLast() }
    guard let first = rows.first, let header = first.firstMatch(of: /^@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@/),
        var old = Int(header.1), var new = Int(header.2)
    else { return [] }
    var lines: [ExcerptSource] = []
    for raw in rows.dropFirst() where !raw.hasPrefix("\\") {
        let text = String(raw.dropFirst())
        if raw.hasPrefix("+") {
            lines.append(ExcerptSource(kind: .add, old: nil, new: new, text: text))
            new += 1
        } else if raw.hasPrefix("-") {
            lines.append(ExcerptSource(kind: .del, old: old, new: nil, text: text))
            old += 1
        } else {
            lines.append(ExcerptSource(kind: .context, old: old, new: new, text: text))
            old += 1
            new += 1
        }
    }
    return lines
}

/// The code a review thread was left on, from the diff GitHub keeps with its first comment: the commented lines,
/// which end the hunk, and a few before them. The line numbers are those of the commit the thread was started on.
public func threadExcerpt(
    hunk: String, side: DiffSide, startSide: DiffSide?, line: Int?, startLine: Int?
) -> [ExcerptLine] {
    let context = 3
    let most = 12
    let lines = parseHunk(hunk)
    guard !lines.isEmpty else { return [] }
    let end = line.flatMap { line in lines.lastIndex { $0.number(on: side) == line } } ?? lines.count - 1
    var start = end
    if let startLine,
        let from = lines[...end].lastIndex(where: { $0.number(on: startSide ?? side) == startLine })
    {
        start = from
    }
    let first = max(0, start - context, end + 1 - most)
    return (first...end).map { index in
        let each = lines[index]
        return ExcerptLine(
            kind: each.kind, number: each.kind == .context ? each.number(on: side) : (each.old ?? each.new),
            text: each.text, commented: index >= start)
    }
}
