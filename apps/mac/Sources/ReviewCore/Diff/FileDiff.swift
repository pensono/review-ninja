public struct DiffRow: Equatable, Sendable {
    public enum Kind: Sendable { case context, add, del }

    public var kind: Kind
    /// Line number in the base file. Nil for added lines.
    public var oldLine: Int?
    /// Line number in the head file. Nil for deleted lines.
    public var newLine: Int?
    public var text: String
    /// GitHub accepts review comments only on lines inside a diff hunk. Lines of
    /// the file outside every hunk are shown but cannot be commented on.
    public var commentable: Bool
    /// Parts of the line that differ from the paired line on the other side.
    public var changed: [TextRange] = []
    public var noEol = false

    public init(
        kind: Kind, oldLine: Int?, newLine: Int?, text: String, commentable: Bool, noEol: Bool = false
    ) {
        self.kind = kind
        self.oldLine = oldLine
        self.newLine = newLine
        self.text = text
        self.commentable = commentable
        self.noEol = noEol
    }

    static func context(_ oldLine: Int, _ newLine: Int, _ text: String, commentable: Bool) -> DiffRow {
        DiffRow(kind: .context, oldLine: oldLine, newLine: newLine, text: text, commentable: commentable)
    }
}

/// A run of lines whose content is unknown because only the patch was available.
public struct DiffGap: Equatable, Sendable {
    /// Index in `rows` that the gap precedes; `rows.count` for a trailing gap.
    public var beforeRow: Int
    /// Number of hidden lines, or nil when it cannot be derived.
    public var count: Int?
}

public struct FileDiff: Equatable, Sendable {
    public enum Source: Sendable {
        /// The whole file, with changes placed by GitHub's patch.
        case patch
        /// The whole file, diffed locally because GitHub sent no usable patch.
        case computed
        /// Only the patch's hunks; the rest of the file could not be loaded.
        case hunks
        /// The whole file with no change information, because GitHub sent no
        /// patch and the versions were too different to diff locally in time.
        case content
    }

    public var rows: [DiffRow]
    public var source: Source
    public var gaps: [DiffGap]
    /// Row index of the first line of each contiguous block of changes.
    public var changes: [Int]

    /// A file with nothing to show: empty, or renamed without a content change.
    public static let empty = FileDiff(rows: [], source: .patch, gaps: [], changes: [])
}

/// Lines of context GitHub includes around each change.
private let contextLines = 3
/// Longest a local diff may run before the file is shown without change markers.
private let computeTimeout: Duration = .milliseconds(1500)

/// Builds the full-file view of a changed file.
///
/// The preferred path overlays GitHub's own patch onto the head file. That
/// keeps the result consistent with what GitHub shows and, importantly, with
/// the line positions it accepts for review comments. If the patch is missing
/// or disagrees with the file content, the diff is computed locally instead.
///
/// Returns nil when there is nothing to show (no patch and no content).
public func buildFileDiff(status: String, patch: String?, headText: String?, baseText: String?) -> FileDiff? {
    let hunks = patch.flatMap(parsePatch)
    let headLines = headText.map(splitLines)

    if let hunks, let headLines, let rows = overlay(hunks, onto: headLines) {
        return finish(rows, .patch, [])
    }

    if let hunks, status == "removed" {
        let (rows, gaps) = hunksOnly(hunks)
        // A deleted file's patch normally contains every line, making the view complete.
        return finish(rows, gaps.isEmpty ? .patch : .hunks, gaps)
    }

    let baseLines = baseText.map(splitLines)
    var computed: [DiffRow]?
    if let headLines, baseLines != nil || status == "added" {
        computed = compute(baseLines ?? [], headLines)
    } else if let baseLines, status == "removed" {
        computed = compute(baseLines, [])
    }
    if let computed { return finish(computed, .computed, []) }

    if let hunks {
        let (rows, gaps) = hunksOnly(hunks)
        return finish(rows, .hunks, gaps)
    }
    if let headLines {
        let rows = headLines.enumerated().map { DiffRow.context($0 + 1, $0 + 1, $1, commentable: false) }
        return finish(rows, .content, [])
    }
    return nil
}

/// Git numbers an empty side of a hunk by the line *before* it, so a hunk that
/// adds nothing (`+12,0`) sits after line 12 rather than at it.
func firstLine(_ start: Int, _ count: Int) -> Int {
    count == 0 ? start + 1 : start
}

/// Places hunks into the head file. Returns nil if the patch does not match the content.
private func overlay(_ hunks: [Hunk], onto headLines: [String]) -> [DiffRow]? {
    var rows: [DiffRow] = []
    rows.reserveCapacity(headLines.count + 16)
    var oldLine = 1
    var newLine = 1

    for hunk in hunks {
        let newStart = firstLine(hunk.newStart, hunk.newCount)
        let oldStart = firstLine(hunk.oldStart, hunk.oldCount)
        if newStart < newLine || newStart - 1 > headLines.count { return nil }

        while newLine < newStart {
            rows.append(.context(oldLine, newLine, headLines[newLine - 1], commentable: false))
            oldLine += 1
            newLine += 1
        }
        if oldLine != oldStart { return nil }

        for line in hunk.lines {
            if line.kind == .del {
                rows.append(
                    DiffRow(
                        kind: .del, oldLine: oldLine, newLine: nil, text: line.text, commentable: true,
                        noEol: line.noEol))
                oldLine += 1
                continue
            }
            guard newLine <= headLines.count, headLines[newLine - 1] == line.text else { return nil }
            if line.kind == .add {
                rows.append(
                    DiffRow(
                        kind: .add, oldLine: nil, newLine: newLine, text: line.text, commentable: true,
                        noEol: line.noEol))
                newLine += 1
            } else {
                rows.append(.context(oldLine, newLine, line.text, commentable: true))
                oldLine += 1
                newLine += 1
            }
        }
    }

    while newLine <= headLines.count {
        rows.append(.context(oldLine, newLine, headLines[newLine - 1], commentable: false))
        oldLine += 1
        newLine += 1
    }
    return rows
}

/// Lays out hunks alone, recording the unknown stretches between them as gaps.
private func hunksOnly(_ hunks: [Hunk]) -> (rows: [DiffRow], gaps: [DiffGap]) {
    var rows: [DiffRow] = []
    var gaps: [DiffGap] = []
    var nextOld = 1

    for hunk in hunks {
        var oldLine = firstLine(hunk.oldStart, hunk.oldCount)
        var newLine = firstLine(hunk.newStart, hunk.newCount)
        if oldLine > nextOld { gaps.append(DiffGap(beforeRow: rows.count, count: oldLine - nextOld)) }

        for line in hunk.lines {
            switch line.kind {
            case .del:
                rows.append(
                    DiffRow(
                        kind: .del, oldLine: oldLine, newLine: nil, text: line.text, commentable: true,
                        noEol: line.noEol))
                oldLine += 1
            case .add:
                rows.append(
                    DiffRow(
                        kind: .add, oldLine: nil, newLine: newLine, text: line.text, commentable: true,
                        noEol: line.noEol))
                newLine += 1
            case .context:
                rows.append(.context(oldLine, newLine, line.text, commentable: true))
                oldLine += 1
                newLine += 1
            }
        }
        nextOld = oldLine
    }

    // Whether lines follow the last hunk is unknowable from the patch alone,
    // unless the final line carries the end-of-file marker.
    let last = hunks.last?.lines.last
    if !rows.isEmpty, last?.noEol != true, !endsAtFileEnd(hunks) {
        gaps.append(DiffGap(beforeRow: rows.count, count: nil))
    }
    return (rows, gaps)
}

/// A hunk that ends with fewer than the usual trailing context lines has
/// reached the end of the file.
private func endsAtFileEnd(_ hunks: [Hunk]) -> Bool {
    guard let lines = hunks.last?.lines else { return true }
    var trailing = 0
    for line in lines.reversed() {
        if line.kind != .context { break }
        trailing += 1
    }
    return trailing < contextLines
}

/// Diffs two versions of a file line by line. Returns nil if the versions are
/// so different that the comparison does not finish in time.
private func compute(_ baseLines: [String], _ headLines: [String]) -> [DiffRow]? {
    guard let edits = diff(baseLines, headLines, deadline: .now + computeTimeout) else { return nil }

    var rows: [DiffRow] = []
    rows.reserveCapacity(max(baseLines.count, headLines.count))
    var oldLine = 1
    var newLine = 1
    for edit in edits {
        switch edit {
        case .equal(let count):
            for _ in 0..<count {
                rows.append(.context(oldLine, newLine, headLines[newLine - 1], commentable: false))
                oldLine += 1
                newLine += 1
            }
        case .change(let deleted, let inserted):
            for _ in 0..<deleted {
                rows.append(
                    DiffRow(
                        kind: .del, oldLine: oldLine, newLine: nil, text: baseLines[oldLine - 1],
                        commentable: true))
                oldLine += 1
            }
            for _ in 0..<inserted {
                rows.append(
                    DiffRow(
                        kind: .add, oldLine: nil, newLine: newLine, text: headLines[newLine - 1],
                        commentable: true))
                newLine += 1
            }
        }
    }

    // Without GitHub's hunks, assume the usual context around each change is commentable.
    var lastChange: Int?
    for i in rows.indices {
        if rows[i].kind != .context {
            lastChange = i
        } else if let lastChange, i - lastChange <= contextLines {
            rows[i].commentable = true
        }
    }
    var nextChange: Int?
    for i in rows.indices.reversed() {
        if rows[i].kind != .context {
            nextChange = i
        } else if let nextChange, nextChange - i <= contextLines {
            rows[i].commentable = true
        }
    }
    return rows
}

private func finish(_ rows: [DiffRow], _ source: FileDiff.Source, _ gaps: [DiffGap]) -> FileDiff {
    var rows = rows
    var changes: [Int] = []
    var i = 0
    while i < rows.count {
        if rows[i].kind == .context {
            i += 1
            continue
        }
        let start = i
        while i < rows.count, rows[i].kind != .context { i += 1 }
        changes.append(start)
        markIntraline(&rows, start, i)
    }
    return FileDiff(rows: rows, source: source, gaps: gaps, changes: changes)
}

/// Within one block of changes, compares all deleted and added lines together using
/// hunk-level token diffing so unchanged words that moved lines are not highlighted.
private func markIntraline(_ rows: inout [DiffRow], _ start: Int, _ end: Int) {
    let dels = (start..<end).filter { rows[$0].kind == .del }
    let adds = (start..<end).filter { rows[$0].kind == .add }
    guard !dels.isEmpty, !adds.isEmpty else { return }
    let ranges = intralineHunkRanges(dels.map { rows[$0].text }, adds.map { rows[$0].text })
    for (idx, rowIndex) in dels.enumerated() {
        rows[rowIndex].changed = ranges.old[idx]
    }
    for (idx, rowIndex) in adds.enumerated() {
        rows[rowIndex].changed = ranges.new[idx]
    }
}
