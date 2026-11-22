public struct HunkLine: Equatable, Sendable {
    public enum Kind: Sendable { case context, add, del }

    public var kind: Kind
    public var text: String
    /// The line is the last in its file and has no trailing newline.
    public var noEol = false

    public init(kind: Kind, text: String, noEol: Bool = false) {
        self.kind = kind
        self.text = text
        self.noEol = noEol
    }
}

public struct Hunk: Equatable, Sendable {
    public var oldStart: Int
    public var oldCount: Int
    public var newStart: Int
    public var newCount: Int
    public var lines: [HunkLine] = []
}

private let newline = UInt8(ascii: "\n")
private let carriageReturn = UInt8(ascii: "\r")

/// Splits on line feeds only. `String.split` cannot be used here: Swift treats
/// "\r\n" as a single character, so it would never split a CRLF file.
private func rawLines(_ text: String) -> [Substring.UTF8View] {
    text.utf8.split(separator: newline, omittingEmptySubsequences: false).map { Substring($0).utf8 }
}

private func string(_ bytes: Substring.UTF8View.SubSequence) -> String {
    var bytes = bytes
    if bytes.last == carriageReturn { bytes = bytes.dropLast() }
    return String(Substring(bytes))
}

/// Splits file content into lines the way a diff counts them: a final newline
/// terminates the last line rather than starting an empty one.
public func splitLines(_ text: String) -> [String] {
    if text.isEmpty { return [] }
    var lines = rawLines(text)
    if lines.last?.isEmpty == true { lines.removeLast() }
    return lines.map { string($0[...]) }
}

/// Reads `@@ -a[,b] +c[,d] @@`. A missing count means one line.
private func parseHeader(_ line: Substring.UTF8View) -> Hunk? {
    var index = line.startIndex

    func eat(_ literal: String) -> Bool {
        var cursor = index
        for byte in literal.utf8 {
            guard cursor < line.endIndex, line[cursor] == byte else { return false }
            cursor = line.index(after: cursor)
        }
        index = cursor
        return true
    }
    func number() -> Int? {
        var value = 0
        var digits = 0
        while index < line.endIndex, line[index] >= 48, line[index] <= 57, digits < 12 {
            value = value * 10 + Int(line[index] - 48)
            index = line.index(after: index)
            digits += 1
        }
        return digits > 0 ? value : nil
    }
    func range() -> (start: Int, count: Int)? {
        guard let start = number() else { return nil }
        guard eat(",") else { return (start, 1) }
        guard let count = number() else { return nil }
        return (start, count)
    }

    guard eat("@@ -"), let old = range(), eat(" +"), let new = range(), eat(" @@") else { return nil }
    return Hunk(oldStart: old.start, oldCount: old.count, newStart: new.start, newCount: new.count)
}

/// Parses the hunks of a unified diff for a single file, as returned in the
/// `patch` field of GitHub's pull request files API. Returns nil if the text
/// is not a well-formed patch, which callers treat as "no usable patch".
public func parsePatch(_ patch: String) -> [Hunk]? {
    let lines = rawLines(patch)
    var hunks: [Hunk] = []
    var i = 0

    func markNoEol(_ hunk: inout Hunk) {
        if !hunk.lines.isEmpty { hunk.lines[hunk.lines.count - 1].noEol = true }
    }

    while i < lines.count {
        guard var hunk = parseHeader(lines[i]) else {
            // Tolerate a trailing blank line; anything else outside a hunk is malformed.
            if lines[i].isEmpty && i == lines.count - 1 { break }
            return nil
        }
        i += 1
        var oldSeen = 0
        var newSeen = 0

        // The header's line counts, not the next "@@", decide where a hunk ends: a
        // changed line may itself begin with "@@".
        while i < lines.count && (oldSeen < hunk.oldCount || newSeen < hunk.newCount) {
            let line = lines[i]
            let marker = line.first
            if marker == UInt8(ascii: "+") {
                hunk.lines.append(HunkLine(kind: .add, text: string(line.dropFirst())))
                newSeen += 1
            } else if marker == UInt8(ascii: "-") {
                hunk.lines.append(HunkLine(kind: .del, text: string(line.dropFirst())))
                oldSeen += 1
            } else if marker == UInt8(ascii: " ") || marker == nil {
                // Some tools strip the single space that marks an empty context line.
                hunk.lines.append(HunkLine(kind: .context, text: string(line.dropFirst())))
                oldSeen += 1
                newSeen += 1
            } else if marker == UInt8(ascii: "\\") {
                markNoEol(&hunk)
            } else {
                return nil
            }
            i += 1
        }
        // A "no newline" marker can follow the final counted line.
        if i < lines.count && lines[i].first == UInt8(ascii: "\\") {
            markNoEol(&hunk)
            i += 1
        }
        if oldSeen != hunk.oldCount || newSeen != hunk.newCount { return nil }
        hunks.append(hunk)
    }

    return hunks.isEmpty ? nil : hunks
}
