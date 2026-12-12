import AppKit
import Testing

@testable import ReviewNinja

@MainActor
private final class WrappedRows: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let wrapped: Range<Int>

    init(wrapped: Range<Int>) {
        self.wrapped = wrapped
    }

    func numberOfRows(in tableView: NSTableView) -> Int { 1200 }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if row == 1199 { return 285 }  // Bottom overscroll
        return wrapped.contains(row) && row.isMultiple(of: 5) ? 40 : 20
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        NSView()
    }
}

@MainActor
@Suite struct DiffTableTests {
    @Test(arguments: [0..<200, 200..<270])
    func visibleRowsStayTogetherWhenEarlierHeightsAreResolved(wrapped: Range<Int>) throws {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 570), styleMask: .borderless,
            backing: .buffered, defer: false)
        let content = try #require(window.contentView)
        let scroll = NSScrollView(frame: content.bounds)
        let table = DiffRowsTableView()
        let rows = WrappedRows(wrapped: wrapped)
        defer { withExtendedLifetime(rows) {} }
        table.addTableColumn(NSTableColumn(identifier: .init("diff")))
        table.headerView = nil
        table.style = .plain
        table.intercellSpacing = .zero
        table.usesAutomaticRowHeights = false
        table.dataSource = rows
        table.delegate = rows
        scroll.documentView = table
        content.addSubview(scroll)
        table.reloadData()
        content.layoutSubtreeIfNeeded()

        // Jump to a change before AppKit has measured the entire prefix of the file.
        _ = table.rect(ofRow: 1198)
        let y = table.rect(ofRow: 374).midY - scroll.contentView.bounds.height / 2
        scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
        content.layoutSubtreeIfNeeded()

        // Looking up a sticky scope above the viewport refines those estimates. Existing
        // rows must agree with newly exposed ones without scrolling them out and back.
        _ = table.rect(ofRow: 210)
        for offset: CGFloat in [0, -100, -200, 100] {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: y + offset))
            content.layoutSubtreeIfNeeded()
            let visible = table.rows(in: table.visibleRect)
            try #require(visible.length > 1)
            for row in visible.location..<NSMaxRange(visible) {
                let view = try #require(table.rowView(atRow: row, makeIfNecessary: false))
                try #require(abs(view.frame.minY - table.rect(ofRow: row).minY) < 0.5)
            }
        }
    }
}
