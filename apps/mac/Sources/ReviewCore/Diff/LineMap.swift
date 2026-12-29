/// Follows a file's lines through a patch, from the version before it to the version after, and back.
public struct LineMap: Sendable {
    private let hunks: [Hunk]

    /// The map of a file the patch leaves alone.
    public static let unchanged = LineMap(hunks: [])

    private init(hunks: [Hunk]) {
        self.hunks = hunks
    }

    /// Nil when the patch is not usable.
    public init?(patch: String) {
        guard let hunks = parsePatch(patch) else { return nil }
        self.hunks = hunks
    }

    /// Where a line before the patch is after it. Nil when the patch changes it.
    public func forward(_ line: Int) -> Int? {
        follow(line, forward: true)
    }

    /// Where a line after the patch was before it. Nil when the patch changes it.
    public func backward(_ line: Int) -> Int? {
        follow(line, forward: false)
    }

    /// Nearest line before the patch corresponding to a line after it, even when the patch added or changed it.
    public func backwardNearest(_ line: Int) -> Int {
        var shift = 0
        for hunk in hunks {
            var from = firstLine(hunk.newStart, hunk.newCount)
            var to = firstLine(hunk.oldStart, hunk.oldCount)
            if line < from { return max(1, line + shift) }
            for hunkLine in hunk.lines {
                if hunkLine.kind == .context {
                    if from == line { return max(1, to) }
                    from += 1
                    to += 1
                } else if hunkLine.kind == .add {
                    if from == line { return max(1, to) }
                    from += 1
                } else {
                    to += 1
                }
            }
            shift = to - from
        }
        return max(1, line + shift)
    }

    private func follow(_ line: Int, forward: Bool) -> Int? {
        var shift = 0
        for hunk in hunks {
            var from = forward ? firstLine(hunk.oldStart, hunk.oldCount) : firstLine(hunk.newStart, hunk.newCount)
            var to = forward ? firstLine(hunk.newStart, hunk.newCount) : firstLine(hunk.oldStart, hunk.oldCount)
            if line < from { return line + shift }
            for hunkLine in hunk.lines {
                if hunkLine.kind == .context {
                    if from == line { return to }
                    from += 1
                    to += 1
                } else if (hunkLine.kind == .del) == forward {
                    if from == line { return nil }
                    from += 1
                } else {
                    to += 1
                }
            }
            shift = to - from
        }
        return line + shift
    }
}

/// The lines of a file's head version that its patch in a pull request takes comments on.
public func commentableHeadLines(_ patch: String) -> Set<Int>? {
    guard let hunks = parsePatch(patch) else { return nil }
    var lines = Set<Int>()
    for hunk in hunks {
        var line = firstLine(hunk.newStart, hunk.newCount)
        for hunkLine in hunk.lines where hunkLine.kind != .del {
            lines.insert(line)
            line += 1
        }
    }
    return lines
}

/// Carries comments between a run of commits' diff of a file and the pull
/// request's. GitHub places every comment on the pull request's head, so a
/// new line of the run takes one only while later commits leave it alone, and
/// only where the pull request's diff reaches.
public struct RunLines: Sendable {
    /// The file's path at the pull request's head.
    public var headPath: String
    private var toHead: LineMap
    private var commentable: Set<Int>

    public init(headPath: String, toHead: LineMap, commentable: Set<Int>) {
        self.headPath = headPath
        self.toHead = toHead
        self.commentable = commentable
    }

    /// The pull request's head line that a line of the run's head is, when it takes comments.
    public func headLine(_ line: Int) -> Int? {
        guard let head = toHead.forward(line), commentable.contains(head) else { return nil }
        return head
    }

    /// A conversation moved onto the run's lines. Nil when its lines are not in the run's head.
    public func place(_ thread: ReviewThread) -> ReviewThread? {
        if thread.isFileLevel { return thread }
        guard thread.side == .right, let line = thread.line, let local = toHead.backward(line) else { return nil }
        var placed = thread
        placed.line = local
        placed.startLine = thread.startSide == .left ? nil : thread.startLine.flatMap(toHead.backward)
        return placed
    }

    /// A conversation moved onto the run's nearest lines so it stays visible even if later commits edited it.
    public func placeApproximate(_ thread: ReviewThread) -> ReviewThread {
        if thread.isFileLevel { return thread }
        guard thread.side == .right, let line = thread.line else { return thread }
        let local = toHead.backwardNearest(line)
        var placed = thread
        placed.line = local
        if thread.startSide == .left {
            placed.startLine = nil
        } else if let start = thread.startLine {
            let mappedStart = toHead.backwardNearest(start)
            placed.startLine = mappedStart <= local ? mappedStart : nil
        }
        return placed
    }
}

/// How a run of commits' version of a file lines up with the pull request's head.
///
/// - Parameters:
///   - later: The files changed after the run, up to the pull request's head;
///     nil when the run ends there.
///   - laterComplete: Whether `later` lists every changed file.
/// - Returns: Nil when the file is not at the head or its lines cannot be followed there.
public func runLines(path: String, pullFiles: [ChangedFile], later: [ChangedFile]?, laterComplete: Bool) -> RunLines? {
    var headPath = path
    var toHead = LineMap.unchanged
    if let later {
        if let changed = later.first(where: { $0.previousPath == path || ($0.path == path && $0.previousPath == nil) }) {
            guard changed.status != "removed" else { return nil }
            headPath = changed.path
            if let patch = changed.patch {
                guard let map = LineMap(patch: patch) else { return nil }
                toHead = map
            } else if changed.additions + changed.deletions > 0 {
                return nil
            }
        } else if !laterComplete {
            return nil
        }
    }
    guard let patch = pullFiles.first(where: { $0.path == headPath })?.patch,
        let commentable = commentableHeadLines(patch)
    else { return nil }
    return RunLines(headPath: headPath, toHead: toHead, commentable: commentable)
}
