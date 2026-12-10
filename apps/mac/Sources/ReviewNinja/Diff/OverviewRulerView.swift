import AppKit
import ReviewCore

/// A map of the whole file beside the scroller: where the changes and conversations are, however long the file is.
/// Marks sit where their rows are in the scroller's track, so they line up with its knob. Clicking jumps there.
final class OverviewRulerView: NSView {
    static let width: CGFloat = 12

    weak var tableView: NSTableView?
    weak var scrollView: NSScrollView?
    var onJump: ((Int) -> Void)?

    enum Mark { case add, del, both, thread }

    /// Runs of display items that share a mark, as item ranges.
    private var marks: [(items: Range<Int>, mark: Mark)] = []

    override var isFlipped: Bool { true }

    func update(
        items: [DisplayItem], hiddenThreads: [Int: [ReviewThread]], openThreads: [Int: [ReviewThread]] = [:]
    ) {
        marks = []
        for (index, item) in items.enumerated() {
            guard let mark = Self.mark(for: item, hiddenThreads: hiddenThreads, openThreads: openThreads) else {
                continue
            }
            if let last = marks.last, last.items.upperBound == index, last.mark == mark {
                marks[marks.count - 1].items = last.items.lowerBound..<index + 1
            } else {
                marks.append((index..<index + 1, mark))
            }
        }
        needsDisplay = true
    }

    private static func mark(
        for item: DisplayItem, hiddenThreads: [Int: [ReviewThread]], openThreads: [Int: [ReviewThread]]
    ) -> Mark? {
        let hasThread = { (row: Int) in hiddenThreads[row] != nil || openThreads[row] != nil }
        switch item {
        case .thread: return .thread
        case .line(let cell) where hasThread(cell.index): return .thread
        case .line(let cell): return cell.row.kind == .add ? .add : cell.row.kind == .del ? .del : nil
        case .pair(let left, let right):
            if [left, right].contains(where: { $0.map { hasThread($0.index) } ?? false }) { return .thread }
            if left?.index == right?.index { return nil }
            return left != nil && right != nil ? .both : left != nil ? .del : .add
        default: return nil
        }
    }

    /// The span of the ruler that stands for the whole file: the scroller's track, so a mark sits beside the knob
    /// whenever its rows are on screen.
    private var track: ClosedRange<CGFloat> {
        if let scroller = scrollView?.verticalScroller, !scroller.isHidden {
            let slot = convert(scroller.rect(for: .knobSlot), from: scroller)
            if slot.height > 0 { return slot.minY...slot.maxY }
        }
        return 0...max(0, bounds.height - (scrollView?.contentInsets.bottom ?? 0))
    }

    /// How tall the scroller takes the file to be, the space below the last row included.
    private var contentHeight: CGFloat {
        guard let tableView, let scrollView else { return 0 }
        return tableView.frame.height + scrollView.contentInsets.top + scrollView.contentInsets.bottom
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.panel.setFill()
        bounds.fill()
        Theme.separator.setFill()
        NSRect(x: 0, y: 0, width: 1, height: bounds.height).fill()

        guard let tableView, contentHeight > 0 else { return }
        let track = track
        let scale = (track.upperBound - track.lowerBound) / contentHeight
        let rows = tableView.numberOfRows
        // When a huge file has hundreds or thousands of changed runs, coalesce runs that fall on the same
        // pixel bucket so we don't query `tableView.rect(ofRow:)` or paint thousands of overlapping bars.
        let coalesce = marks.count > 400
        var lastPixelY: Int = Int.min
        var lastMark: Mark?
        for (items, mark) in marks where items.upperBound <= rows {
            if coalesce, mark != .thread {
                // Fast approximate check before querying CoreGraphics/AppKit row rects for dense runs.
                let approxY = Int((track.lowerBound + CGFloat(items.lowerBound) * Theme.lineHeight * scale).rounded(.down))
                if approxY == lastPixelY && mark == lastMark { continue }
            }
            let top = tableView.rect(ofRow: items.lowerBound).minY
            let bottom = tableView.rect(ofRow: items.upperBound - 1).maxY
            let y = track.lowerBound + top * scale
            let pixelY = Int(y.rounded(.down))
            if coalesce, mark != .thread, pixelY == lastPixelY, mark == lastMark { continue }
            lastPixelY = pixelY
            lastMark = mark
            let height = max(2, (bottom - top) * scale)
            let bar = NSRect(x: 3, y: y, width: bounds.width - 6, height: height)
            switch mark {
            case .add:
                Theme.addText.setFill()
                bar.fill()
            case .del:
                Theme.delText.setFill()
                bar.fill()
            case .both:
                let (left, right) = bar.divided(atDistance: bar.width / 2, from: .minXEdge)
                Theme.delText.setFill()
                left.fill()
                Theme.addText.setFill()
                right.fill()
            case .thread:
                NSColor.controlAccentColor.setFill()
                let rect = NSRect(x: 1, y: y, width: bounds.width - 2, height: max(3, height))
                NSBezierPath(roundedRect: rect, xRadius: 1.5, yRadius: 1.5).fill()
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard let tableView, tableView.numberOfRows > 0, contentHeight > 0 else { return }
        let track = track
        let y = convert(event.locationInWindow, from: nil).y
        let fraction = (y - track.lowerBound) / max(1, track.upperBound - track.lowerBound)
        let documentY = min(max(0, fraction * contentHeight), tableView.frame.height - 1)
        let row = tableView.row(at: NSPoint(x: 1, y: documentY))
        if row >= 0 { onJump?(row) }
    }

    override func isAccessibilityElement() -> Bool { false }
}
