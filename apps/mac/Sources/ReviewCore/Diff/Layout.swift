public enum ViewMode: String, Sendable, CaseIterable {
    case unified
    case split
}

public enum CommentDisplayStyle: String, Sendable, CaseIterable {
    case floating
    case inline

    public var label: String {
        switch self {
        case .floating: "Floating windows"
        case .inline: "Inline"
        }
    }
}

/// An open review thread displayed as a floating window over the diff.
public struct FloatingThread: Equatable, Sendable {
    public var thread: ReviewThread
    /// Row index in `FileDiff.rows` that the thread is anchored to, or `nil` for outdated or file-level threads.
    public var rowIndex: Int?
    /// Start row index for a multi-line thread when available in the diff.
    public var startRowIndex: Int?
    public var side: DiffSide

    public init(thread: ReviewThread, rowIndex: Int?, startRowIndex: Int? = nil, side: DiffSide) {
        self.thread = thread
        self.rowIndex = rowIndex
        self.startRowIndex = startRowIndex
        self.side = side
    }
}

/// A row together with its index in `FileDiff.rows`.
public struct DiffCell: Equatable, Sendable {
    public var row: DiffRow
    public var index: Int
}

/// Where a new comment is being written: a line, or a range ending at it.
public struct ComposerAnchor: Equatable, Sendable {
    /// Row the composer sits under; the last line of the commented range.
    public var rowIndex: Int
    /// First row of a multi-line range. Equal to `rowIndex` for a single line.
    public var startRowIndex: Int
    public var side: DiffSide

    public init(rowIndex: Int, startRowIndex: Int, side: DiffSide) {
        self.rowIndex = rowIndex
        self.startRowIndex = startRowIndex
        self.side = side
    }
}

public enum ComposerPlacement: Equatable, Sendable {
    case line(ComposerAnchor)
    /// A comment about the whole file.
    case file
}

public enum DisplayItem: Equatable, Sendable {
    case line(DiffCell)
    case pair(left: DiffCell?, right: DiffCell?)
    case fold(id: Int, count: Int)
    case gap(beforeRow: Int, count: Int?)
    /// `detached` threads are not attached to a visible line: outdated, or about the whole file.
    case thread(ReviewThread, detached: Bool)
    case composer(ComposerPlacement)

    /// Stable identity, used to keep scroll position and row state across layouts.
    public var key: String {
        switch self {
        case .line(let cell): "row:\(cell.index)"
        case .pair(let left, let right): "row:\((left ?? right)?.index ?? -1)"
        case .fold(let id, _): "fold:\(id)"
        case .gap(let beforeRow, _): "gap:\(beforeRow)"
        case .thread(let thread, _): "thread:\(thread.id)"
        case .composer: "composer"
        }
    }
}

public struct DiffLayout: Equatable, Sendable {
    public var items: [DisplayItem] = []
    /// Index in `items` of the first line of each block of changes.
    public var changeItems: [Int] = []
    /// Index range in `items` (inclusive) covering each block of changes.
    public var changeBlocks: [ClosedRange<Int>] = []
    /// For each row, the index of the item showing it, or -1 while folded away.
    public var rowToItem: [Int] = []
    /// Threads that could not be placed on a line: outdated, or on the whole
    /// file. They are listed first in `items`, ahead of the code.
    public var unanchored: [ReviewThread] = []
    /// Collapsed threads on a line, by the row they belong to. They take no
    /// item of their own; the line shows a mark that opens them.
    public var collapsedThreads: [Int: [ReviewThread]] = [:]
    /// Expanded threads anchored to a line while floating comments are enabled.
    /// They take no inline row in `items`, but their line still shows a gutter mark and ruler tick.
    public var openRowThreads: [Int: [ReviewThread]] = [:]
    /// Expanded threads rendered as floating windows over the diff.
    public var floatingThreads: [FloatingThread] = []
    /// Active comment composer rendered as a floating window when floating comments are enabled.
    public var floatingComposer: ComposerPlacement? = nil

    public init() {}
}

/// Unchanged lines kept visible around each change when collapsing.
private let contextLines = 3
/// Folding fewer lines than this hides too little to be worth a click.
private let minFold = 4

struct RowIndex {
    var byOldLine: [Int: Int] = [:]
    var byNewLine: [Int: Int] = [:]

    init(_ diff: FileDiff) {
        byOldLine.reserveCapacity(diff.rows.count)
        byNewLine.reserveCapacity(diff.rows.count)
        for (i, row) in diff.rows.enumerated() {
            if let line = row.oldLine { byOldLine[line] = i }
            if let line = row.newLine { byNewLine[line] = i }
        }
    }

    func row(of thread: ReviewThread) -> Int? {
        guard let line = thread.line, !thread.isFileLevel else { return nil }
        return thread.side == .left ? byOldLine[line] : byNewLine[line]
    }

    func startRow(of thread: ReviewThread) -> Int? {
        guard let line = thread.startLine, !thread.isFileLevel else { return nil }
        let side = thread.startSide ?? thread.side
        return side == .left ? byOldLine[line] : byNewLine[line]
    }
}

/// Finds the row a thread's line refers to. Returns nil if it is not in the diff.
public func threadRow(_ diff: FileDiff, _ thread: ReviewThread) -> Int? {
    RowIndex(diff).row(of: thread)
}

/// A unit is what occupies one visual line: one row, or a left/right pair in split view.
private struct Unit {
    var left: DiffCell?
    var right: DiffCell?
    var context: Bool

    var first: DiffCell { (left ?? right)! }
}

private func units(_ rows: [DiffRow], _ mode: ViewMode) -> [Unit] {
    var out: [Unit] = []
    out.reserveCapacity(rows.count)
    var i = 0
    while i < rows.count {
        let row = rows[i]
        if row.kind == .context {
            let cell = DiffCell(row: row, index: i)
            out.append(Unit(left: cell, right: cell, context: true))
            i += 1
            continue
        }
        if mode == .unified {
            let cell = DiffCell(row: row, index: i)
            out.append(
                Unit(left: row.kind == .del ? cell : nil, right: row.kind == .add ? cell : nil, context: false))
            i += 1
            continue
        }
        // Split view: line up the block's deletions against its additions.
        var dels: [DiffCell] = []
        var adds: [DiffCell] = []
        while i < rows.count, rows[i].kind != .context {
            let cell = DiffCell(row: rows[i], index: i)
            if rows[i].kind == .del { dels.append(cell) } else { adds.append(cell) }
            i += 1
        }
        for k in 0..<max(dels.count, adds.count) {
            out.append(
                Unit(left: k < dels.count ? dels[k] : nil, right: k < adds.count ? adds[k] : nil, context: false))
        }
    }
    return out
}

/// Marks every row within `contextLines` rows of an interesting one.
private func keepAround(_ interesting: [Bool]) -> [Bool] {
    var keep = [Bool](repeating: false, count: interesting.count)
    var last: Int?
    for i in interesting.indices {
        if interesting[i] { last = i }
        if let last, i - last <= contextLines { keep[i] = true }
    }
    var next: Int?
    for i in interesting.indices.reversed() {
        if interesting[i] { next = i }
        if let next, next - i <= contextLines { keep[i] = true }
    }
    return keep
}

public func buildLayout(
    diff: FileDiff,
    mode: ViewMode,
    /// Hide long runs of unchanged lines behind expandable folds.
    collapseUnchanged: Bool,
    /// Folds the user has opened, identified by fold id.
    expandedFolds: Set<Int> = [],
    threads: [ReviewThread] = [],
    /// Ids of threads shown only as a mark on their line, until opened.
    collapsedThreads: Set<String> = [],
    composer: ComposerPlacement? = nil,
    /// Render open conversations and the comment composer as floating windows instead of inline rows.
    floatingComments: Bool = false
) -> DiffLayout {
    let rows = diff.rows
    var anchor: ComposerAnchor?
    if case .line(let value) = composer { anchor = value }

    // Group anchored threads by the row they follow. Only build the line-number index when threads exist.
    var threadsByRow: [Int: [ReviewThread]] = [:]
    var layout = DiffLayout()
    if !threads.isEmpty {
        let index = RowIndex(diff)
        for thread in threads {
            if let row = index.row(of: thread) {
                if collapsedThreads.contains(thread.id) {
                    layout.collapsedThreads[row, default: []].append(thread)
                } else if floatingComments {
                    layout.openRowThreads[row, default: []].append(thread)
                    layout.floatingThreads.append(
                        FloatingThread(
                            thread: thread, rowIndex: row, startRowIndex: index.startRow(of: thread),
                            side: thread.side))
                } else {
                    threadsByRow[row, default: []].append(thread)
                }
            } else {
                layout.unanchored.append(thread)
                if floatingComments && !collapsedThreads.contains(thread.id) {
                    layout.floatingThreads.append(
                        FloatingThread(thread: thread, rowIndex: nil, startRowIndex: nil, side: thread.side))
                }
            }
        }
    }

    if floatingComments {
        layout.floatingComposer = composer
    }

    // Rows that must stay visible when collapsing: changes and anything with a
    // conversation attached, plus a little context around each.
    var keep: [Bool]?
    if collapseUnchanged {
        var interesting = rows.map { $0.kind != .context }
        for row in threadsByRow.keys { interesting[row] = true }
        for row in layout.collapsedThreads.keys { interesting[row] = true }
        for row in layout.openRowThreads.keys { interesting[row] = true }
        if let anchor {
            for i in anchor.startRowIndex...anchor.rowIndex where interesting.indices.contains(i) {
                interesting[i] = true
            }
        }
        keep = keepAround(interesting)
    }

    var gapsBefore: [Int: DiffGap] = [:]
    for gap in diff.gaps { gapsBefore[gap.beforeRow] = gap }

    // In floating mode, collapsed unanchored threads still stay listed at the top so the user can reopen them;
    // expanded ones float instead of pushing code down.
    let inlineUnanchored =
        floatingComments
        ? layout.unanchored.filter { collapsedThreads.contains($0.id) }
        : layout.unanchored
    var items: [DisplayItem] = inlineUnanchored.map { .thread($0, detached: true) }
    if !floatingComments && composer == .file { items.append(.composer(.file)) }
    var rowToItem = [Int](repeating: -1, count: rows.count)
    let all = units(rows, mode)

    func pushGap(_ beforeRow: Int) {
        if let gap = gapsBefore[beforeRow] { items.append(.gap(beforeRow: beforeRow, count: gap.count)) }
    }

    func emit(_ unit: Unit) {
        let itemIndex = items.count
        if mode == .unified {
            items.append(.line(unit.first))
        } else {
            items.append(.pair(left: unit.left, right: unit.right))
        }

        // In split view a context row is one cell shown on both sides.
        let cells = unit.context ? [unit.left] : [unit.left, unit.right]
        for case let cell? in cells { rowToItem[cell.index] = itemIndex }
        if !floatingComments {
            for case let cell? in cells {
                for thread in threadsByRow[cell.index] ?? [] {
                    items.append(.thread(thread, detached: false))
                }
                if let anchor, anchor.rowIndex == cell.index {
                    items.append(.composer(.line(anchor)))
                }
            }
        }
    }

    var u = 0
    while u < all.count {
        let unit = all[u]
        let first = unit.first.index
        pushGap(first)

        guard let keep, unit.context, !keep[first] else {
            emit(unit)
            u += 1
            continue
        }

        // A run of unchanged rows that nothing requires to be visible.
        var end = u + 1
        while end < all.count, all[end].context, !keep[all[end].first.index],
            // A gap marks unknown content, so a fold must not run across it.
            gapsBefore[all[end].first.index] == nil
        {
            end += 1
        }
        if end - u >= minFold, !expandedFolds.contains(first) {
            items.append(.fold(id: first, count: end - u))
        } else {
            for k in u..<end { emit(all[k]) }
        }
        u = end
    }
    pushGap(rows.count)

    for changeIndex in diff.changes.indices {
        var first = Int.max
        var last = -1
        for row in diff.rows(ofChange: changeIndex) {
            let item = rowToItem[row]
            if item == -1 { continue }
            first = min(first, item)
            last = max(last, item)
        }
        guard last != -1 else { continue }
        if let previous = layout.changeBlocks.last, previous.lowerBound == first {
            layout.changeBlocks[layout.changeBlocks.count - 1] = first...max(previous.upperBound, last)
        } else {
            layout.changeItems.append(first)
            layout.changeBlocks.append(first...last)
        }
    }
    layout.items = items
    layout.rowToItem = rowToItem
    return layout
}

/// Vertical bounds of a change block in the diff scroll coordinate space.
public struct ChangeBlockBounds: Equatable, Sendable {
    public let top: Double
    public let bottom: Double

    public init(top: Double, bottom: Double) {
        self.top = top
        self.bottom = bottom
    }
}

/// Selected change block and target scroll offset for jumping between blocks.
public struct ChangeJumpTarget: Equatable, Sendable {
    public let index: Int
    public let scrollY: Double

    public init(index: Int, scrollY: Double) {
        self.index = index
        self.scrollY = scrollY
    }
}

/// Computes the target scroll offset for a change block:
/// - Centered in the viewport when the block fits within the middle half (`height <= viewportHeight / 2`).
/// - Top aligned a quarter of the way down the viewport (`top - viewportHeight / 4`) when it extends beyond the middle half.
public func scrollOffset(
    forBlock block: ChangeBlockBounds,
    viewportHeight: Double,
    maxScrollY: Double
) -> Double {
    let blockHeight = block.bottom - block.top
    let raw =
        blockHeight > viewportHeight * 0.5
        ? block.top - viewportHeight * 0.25
        : (block.top + block.bottom - viewportHeight) / 2
    return min(max(0, raw), max(0, maxScrollY))
}

/// Finds the next (`direction > 0`) or previous (`direction < 0`) change block that is not
/// fully contained inside the middle half `[viewportTop + H/4, viewportTop + 3H/4]` of the screen.
public func findChangeJump(
    blocks: [ChangeBlockBounds],
    viewportTop: Double,
    viewportHeight: Double,
    maxScrollY: Double,
    direction: Int
) -> ChangeJumpTarget? {
    guard !blocks.isEmpty, viewportHeight > 0, direction != 0 else { return nil }
    let eps = 1.0
    let middleTop = viewportTop + viewportHeight * 0.25
    let middleBottom = viewportTop + viewportHeight * 0.75

    if direction > 0 {
        for (index, block) in blocks.enumerated() {
            guard block.top > middleTop + eps, block.bottom > middleBottom + eps else { continue }
            let targetY = scrollOffset(forBlock: block, viewportHeight: viewportHeight, maxScrollY: maxScrollY)
            if targetY > viewportTop + eps {
                return ChangeJumpTarget(index: index, scrollY: targetY)
            }
        }
        return nil
    } else {
        for index in blocks.indices.reversed() {
            let block = blocks[index]
            guard block.top < middleTop - eps else { continue }
            let targetY = scrollOffset(forBlock: block, viewportHeight: viewportHeight, maxScrollY: maxScrollY)
            if targetY < viewportTop - eps {
                return ChangeJumpTarget(index: index, scrollY: targetY)
            }
        }
        return nil
    }
}
