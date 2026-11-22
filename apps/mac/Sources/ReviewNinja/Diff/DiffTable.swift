import AppKit
import ReviewCore
import SwiftUI

/// The diff of one file: every line of it, in a table that only builds the rows on screen.
struct DiffTable: NSViewRepresentable {
    let model: PullModel
    let path: String
    let diff: FileDiff
    let layout: DiffLayout
    let layoutVersion: Int
    let mode: ViewMode
    let selection: LineSelection?
    let highlight: DiffHighlight?
    let scrollRequest: ScrollRequest?

    func makeCoordinator() -> DiffCoordinator {
        DiffCoordinator(self)
    }

    func makeNSView(context: Context) -> NSView {
        context.coordinator.container
    }

    func updateNSView(_ view: NSView, context: Context) {
        context.coordinator.update(self)
    }

    static func dismantleNSView(_ view: NSView, coordinator: DiffCoordinator) {
        coordinator.teardown()
    }
}

/// Columns a line occupies, counting a tab as up to the tab size.
private func visualLength(_ text: String) -> Int {
    var columns = 0
    for unit in text.utf16 {
        columns += unit == 9 ? Theme.tabColumns - (columns % Theme.tabColumns) : 1
    }
    return columns
}

@MainActor
final class DiffCoordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, DiffNavigating {
    private var parent: DiffTable
    let container = DiffContainerView()
    private let scrollView = DiffScrollView()
    private let tableView = NSTableView()
    private let scrollBar = HorizontalScrollBar()
    private let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("diff"))

    private var items: [DisplayItem] = []
    /// How far the code is scrolled sideways. The gutter stays put.
    private(set) var hOffset: CGFloat = 0
    private let maxColumns: Int
    private var heights: [String: CGFloat] = [:]
    private var texts: [Int: NSAttributedString] = [:]

    private var appliedLayoutVersion: Int?
    private var appliedHighlight: ObjectIdentifier?
    private var appliedSelection: LineSelection?
    private var appliedScrollRequest: Int?
    private var lastWidth: CGFloat = 0
    private var positioned = false
    private var hadComposer = false
    /// The first item of the change last jumped to, marked in the gutter.
    private(set) var activeItem: Int?
    /// The change last jumped to. It is trusted only until the user scrolls by
    /// hand; after that the next jump is worked out from what is on screen.
    private var changeCursor: Int?
    private var widthSettled: DispatchWorkItem?

    private static let codeID = NSUserInterfaceItemIdentifier("code")
    private static let hostedID = NSUserInterfaceItemIdentifier("hosted")

    private let paragraphStyle: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.tabStops = []
        style.defaultTabInterval = Theme.charWidth * CGFloat(Theme.tabColumns)
        style.lineBreakMode = .byClipping
        return style
    }()

    init(_ parent: DiffTable) {
        self.parent = parent
        // Very long lines are usually generated; scrolling to their end is not worth the width.
        maxColumns = min(2000, parent.diff.rows.reduce(0) { max($0, visualLength($1.text)) })
        super.init()

        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.style = .plain
        tableView.intercellSpacing = .zero
        tableView.selectionHighlightStyle = .none
        tableView.allowsTypeSelect = false
        tableView.focusRingType = .none
        tableView.rowSizeStyle = .custom
        tableView.usesAutomaticRowHeights = false
        tableView.columnAutoresizingStyle = .noColumnAutoresizing
        tableView.backgroundColor = Theme.background
        tableView.gridStyleMask = []
        tableView.dataSource = self
        tableView.delegate = self

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = Theme.background
        scrollView.automaticallyAdjustsContentInsets = false
        // Keeps the last line clear of the sideways scroll bar.
        scrollView.contentInsets.bottom = HorizontalScrollBar.height
        scrollView.onUserScroll = { [weak self] in self?.changeCursor = nil }
        scrollView.onHorizontalScroll = { [weak self] delta in self?.scrollSideways(by: delta) ?? false }
        scrollBar.onScroll = { [weak self] offset in self?.setHOffset(offset) }

        container.elementsOnScreen = { [weak self] in self?.elementsOnScreen() ?? [] }
        container.scrollView = scrollView
        container.scrollBar = scrollBar
        container.addSubview(scrollView)
        container.addSubview(scrollBar)

        let clip = scrollView.contentView
        clip.postsBoundsChangedNotifications = true
        clip.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(clipBoundsChanged), name: NSView.boundsDidChangeNotification, object: clip)
        NotificationCenter.default.addObserver(
            self, selector: #selector(clipFrameChanged), name: NSView.frameDidChangeNotification, object: clip)
        parent.model.diffNavigator = self
    }

    func teardown() {
        NotificationCenter.default.removeObserver(self)
        widthSettled?.cancel()
        if parent.model.diffNavigator === self { parent.model.diffNavigator = nil }
    }

    private var clip: NSClipView { scrollView.contentView }
    private var viewportWidth: CGFloat { clip.bounds.width }
    var model: PullModel { parent.model }
    var mode: ViewMode { parent.mode }

    // MARK: Updates

    func update(_ new: DiffTable) {
        let modeChanged = new.mode != parent.mode
        parent = new
        model.diffNavigator = self

        let highlightID = new.highlight.map(ObjectIdentifier.init)
        if highlightID != appliedHighlight {
            appliedHighlight = highlightID
            texts.removeAll()
            redrawVisibleRows()
        }
        if appliedLayoutVersion != new.layoutVersion {
            appliedLayoutVersion = new.layoutVersion
            applyLayout()
        }
        if modeChanged { setHOffset(hOffset) }
        if appliedSelection != new.selection {
            appliedSelection = new.selection
            redrawVisibleRows()
        }
        positionIfNeeded()
        if let request = new.scrollRequest, request.id != appliedScrollRequest {
            appliedScrollRequest = request.id
            changeCursor = nil
            switch request.target {
            case .top: scroll(toY: 0)
            case .item(let index): if items.indices.contains(index) { scroll(toItem: index, centered: true) }
            }
        }
    }

    private func applyLayout() {
        let anchor = positioned ? captureAnchor() : nil
        items = parent.layout.items
        // Conversations may have changed, so their measured heights cannot be trusted.
        heights.removeAll()
        activeItem = nil
        updateColumnWidth()
        tableView.reloadData()
        if let anchor { restore(anchor) }

        let composer = items.firstIndex { if case .composer = $0 { true } else { false } }
        if let composer, !hadComposer, positioned {
            // Give the new comment box room, so it is not opened half off screen.
            let rect = tableView.rect(ofRow: composer)
            if rect.maxY > clip.bounds.maxY - 8 {
                scroll(toY: rect.maxY - clip.bounds.height + 24)
            } else if rect.minY < clip.bounds.minY {
                scroll(toY: rect.minY - Theme.scrollPadding)
            }
        }
        hadComposer = composer != nil
        updateScrollBar()
    }

    /// The first code row on screen and how far below the top edge it sits.
    private func captureAnchor() -> (row: Int, offset: CGFloat)? {
        let visible = tableView.rows(in: clip.bounds)
        guard visible.length > 0 else { return nil }
        for index in visible.location..<min(items.count, NSMaxRange(visible)) {
            let row: Int? =
                switch items[index] {
                case .line(let cell): cell.index
                case .pair(let left, let right): (left ?? right)?.index
                default: nil
                }
            if let row { return (row, tableView.rect(ofRow: index).minY - clip.bounds.minY) }
        }
        return nil
    }

    private func restore(_ anchor: (row: Int, offset: CGFloat)) {
        let rowToItem = parent.layout.rowToItem
        // The anchor row may now be folded away; the next visible one stands in.
        guard let row = (anchor.row..<rowToItem.count).first(where: { rowToItem[$0] != -1 }) else { return }
        scroll(toY: tableView.rect(ofRow: rowToItem[row]).minY - anchor.offset)
    }

    /// Positions the view once per file: at a requested conversation or change,
    /// else where the user left it, else at the first change if it is out of sight.
    private func positionIfNeeded() {
        guard !positioned, clip.bounds.height > 0, appliedLayoutVersion != nil else { return }
        positioned = true
        let position = model.initialPosition
        model.initialPosition = .automatic
        if position != .automatic {
            show(position)
        } else if let remembered = model.scrollMemory[parent.path] {
            scroll(toY: remembered)
        } else if let first = parent.layout.changeItems.first {
            let top = tableView.rect(ofRow: first).minY
            if top > clip.bounds.height * 0.6 {
                scroll(toY: top - (clip.bounds.height / 3).rounded())
                changeCursor = 0
            }
        }
    }

    // MARK: Navigation

    func show(_ position: InitialPosition) {
        let changes = parent.layout.changeItems
        switch position {
        case .automatic:
            break
        case .firstChange:
            if !changes.isEmpty { jump(to: 0) }
        case .lastChange:
            if !changes.isEmpty { jump(to: changes.count - 1) }
        case .thread(let id):
            let index = items.firstIndex { if case .thread(let thread, _) = $0 { thread.id == id } else { false } }
            if let index { scroll(toItem: index, centered: true) }
        }
    }

    private func jump(to change: Int) {
        let item = parent.layout.changeItems[change]
        scroll(toItem: item, centered: false)
        changeCursor = change
        activeItem = item
        redrawVisibleRows()
    }

    func goToChange(_ direction: Int) -> Bool {
        let changes = parent.layout.changeItems
        guard !changes.isEmpty else { return false }

        var target: Int
        if let cursor = changeCursor {
            target = cursor + direction
        } else {
            let line = clip.bounds.minY + Theme.scrollPadding
            let top = { (item: Int) in self.tableView.rect(ofRow: item).minY }
            if direction > 0 {
                target = changes.firstIndex { top($0) > line + 1 } ?? changes.count
            } else {
                target = changes.lastIndex { top($0) < line - 1 } ?? -1
            }
        }
        guard changes.indices.contains(target) else { return false }
        jump(to: target)
        return true
    }

    private func scroll(toY y: CGFloat) {
        let limit = max(0, tableView.frame.height + scrollView.contentInsets.bottom - clip.bounds.height)
        clip.scroll(to: NSPoint(x: 0, y: min(max(0, y.rounded()), limit)))
        scrollView.reflectScrolledClipView(clip)
    }

    private func scroll(toItem index: Int, centered: Bool) {
        let rect = tableView.rect(ofRow: index)
        scroll(toY: centered ? rect.midY - clip.bounds.height / 2 : rect.minY - Theme.scrollPadding)
    }

    @objc private func clipBoundsChanged() {
        if positioned { model.scrollMemory[parent.path] = clip.bounds.minY }
    }

    @objc private func clipFrameChanged() {
        let width = viewportWidth
        if width != lastWidth {
            lastWidth = width
            updateColumnWidth()
            setHOffset(hOffset)
            updateScrollBar()
            redrawVisibleRows()
            // Conversations wrap differently at a new width. Those on screen report
            // their own height; the rest are measured again once resizing settles.
            widthSettled?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.remeasureHostedRows() }
            widthSettled = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
        }
        positionIfNeeded()
    }

    private func updateColumnWidth() {
        let width = max(viewportWidth, 100)
        if column.width != width { column.width = width }
    }

    private func remeasureHostedRows() {
        var hosted = IndexSet()
        for (index, item) in items.enumerated() {
            switch item {
            case .thread, .composer: hosted.insert(index)
            default: break
            }
        }
        guard !hosted.isEmpty else { return }
        heights.removeAll()
        let anchor = captureAnchor()
        noteHeights(hosted)
        if let anchor { restore(anchor) }
    }

    private func noteHeights(_ rows: IndexSet) {
        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0
        tableView.noteHeightOfRows(withIndexesChanged: rows)
        NSAnimationContext.endGrouping()
    }

    // MARK: Sideways scrolling

    /// How much wider the longest line is than the space for code.
    private var overflow: CGFloat {
        let cell = mode == .split ? viewportWidth / 2 : viewportWidth
        let codeWidth = cell - Theme.gutterWidth(mode) - Theme.codePadding * 2
        return max(0, (CGFloat(maxColumns) * Theme.charWidth).rounded(.up) - codeWidth)
    }

    /// Returns false when there is nothing to scroll, so the event can be handled normally.
    private func scrollSideways(by delta: CGFloat) -> Bool {
        guard overflow > 0 else { return false }
        setHOffset(hOffset + delta)
        return true
    }

    private func setHOffset(_ value: CGFloat) {
        let clamped = min(max(0, value), overflow)
        if clamped != hOffset {
            hOffset = clamped
            redrawVisibleRows()
        }
        updateScrollBar()
    }

    private func updateScrollBar() {
        scrollBar.update(offset: hOffset, overflow: overflow, viewport: viewportWidth)
    }

    private func redrawVisibleRows() {
        let visible = tableView.rows(in: tableView.visibleRect)
        guard visible.length > 0 else { return }
        for row in visible.location..<NSMaxRange(visible) {
            tableView.view(atColumn: 0, row: row, makeIfNecessary: false)?.needsDisplay = true
        }
    }

    // MARK: Rows

    func isSelected(_ rowIndex: Int, side: DiffSide) -> Bool {
        model.isSelected(rowIndex, side: side, in: parent.diff)
    }

    func select(_ rowIndex: Int, side: DiffSide, extend: Bool) {
        model.selectLine(rowIndex, side: side, extend: extend, in: parent.diff)
    }

    func comment(_ rowIndex: Int, side: DiffSide) {
        model.openComposer(at: rowIndex, side: side)
    }

    /// A line of code with its syntax colors and the parts that changed marked.
    func text(for rowIndex: Int) -> NSAttributedString {
        if let cached = texts[rowIndex] { return cached }
        let row = parent.diff.rows[rowIndex]
        let text = NSMutableAttributedString(
            string: row.text,
            attributes: [.font: Theme.codeFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraphStyle])
        let length = text.length
        if let runs = parent.highlight?.rows[rowIndex] {
            for run in runs where NSMaxRange(run.range) <= length {
                text.addAttribute(.foregroundColor, value: run.color, range: run.range)
            }
        }
        if !row.changed.isEmpty {
            let emphasis = row.kind == .del ? Theme.delEmphasis : Theme.addEmphasis
            for range in row.changed where range.upperBound <= length {
                text.addAttribute(
                    .backgroundColor, value: emphasis, range: NSRange(location: range.lowerBound, length: range.count))
            }
        }
        // Cached text for rows scrolled far away is cheap to rebuild; keep the cache bounded.
        if texts.count > 4000 { texts.removeAll(keepingCapacity: true) }
        texts[rowIndex] = text
        return text
    }

    private func isHosted(_ item: DisplayItem) -> Bool {
        switch item {
        case .line, .pair: false
        default: true
        }
    }

    private func content(for item: DisplayItem) -> HostedRowContent {
        HostedRowContent(item: item, model: model, mode: mode, diff: parent.diff)
    }

    private func measure(_ item: DisplayItem) -> CGFloat {
        let width = viewportWidth
        // Before the first layout there is no width to measure against.
        guard width > 0 else { return 120 }
        let controller = NSHostingController(rootView: content(for: item).frame(width: width))
        let height = controller.sizeThatFits(in: CGSize(width: width, height: 100_000)).height.rounded(.up)
        heights[item.key] = height
        return height
    }

    private func heightChanged(_ key: String, _ height: CGFloat) {
        let height = height.rounded(.up)
        guard height > 0, abs((heights[key] ?? 0) - height) > 0.5 else { return }
        heights[key] = height
        // Changing row heights from inside a layout pass is not allowed; wait for the next turn.
        DispatchQueue.main.async { [weak self] in
            guard let self, let row = self.items.firstIndex(where: { $0.key == key }) else { return }
            self.noteHeights(IndexSet(integer: row))
        }
    }

    /// What assistive apps read: the lines, threads, and composer on screen.
    private func elementsOnScreen() -> [Any] {
        let visible = tableView.rows(in: tableView.visibleRect)
        return (visible.location..<NSMaxRange(visible)).flatMap { row -> [Any] in
            guard let view = tableView.view(atColumn: 0, row: row, makeIfNecessary: false) else { return [] }
            // A code row describes its lines itself; the rest are views.
            return (view as? CodeRowView)?.accessibilityChildren() ?? NSAccessibility.unignoredChildren(from: [view])
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        items.count
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        let item = items[row]
        switch item {
        case .line, .pair: return Theme.lineHeight
        case .fold, .gap: return Theme.bandHeight
        case .thread, .composer: return heights[item.key] ?? measure(item)
        }
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        false
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let item = items[row]
        guard isHosted(item) else {
            let view =
                tableView.makeView(withIdentifier: Self.codeID, owner: nil) as? CodeRowView
                ?? {
                    let view = CodeRowView()
                    view.identifier = Self.codeID
                    return view
                }()
            view.configure(item: item, index: row, coordinator: self)
            return view
        }

        let view =
            tableView.makeView(withIdentifier: Self.hostedID, owner: nil) as? HostedRowView
            ?? {
                let view = HostedRowView()
                view.identifier = Self.hostedID
                return view
            }()
        let key = item.key
        view.show(
            AnyView(
                content(for: item)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { [weak self] height in
                        self?.heightChanged(key, height)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)))
        return view
    }
}

// MARK: - Views

/// Holds the scrolling diff and the bar for scrolling it sideways.
///
/// To assistive apps it is a list of the lines and threads on screen. The
/// table underneath is left out: AppKit describes every row of the file, off
/// screen included, and reading one screen of it takes seconds.
final class DiffContainerView: NSView {
    weak var scrollView: NSScrollView?
    weak var scrollBar: NSView?
    var elementsOnScreen: (() -> [Any])?

    override var isFlipped: Bool { true }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .list }
    override func accessibilityLabel() -> String? { "Diff" }
    override func accessibilityChildren() -> [Any]? { elementsOnScreen?() ?? [] }

    override func layout() {
        super.layout()
        scrollView?.frame = bounds
        let height = HorizontalScrollBar.height
        scrollBar?.frame = NSRect(x: 0, y: bounds.height - height, width: max(0, bounds.width - 16), height: height)
    }
}

final class DiffScrollView: NSScrollView {
    var onUserScroll: (() -> Void)?
    /// Receives sideways movement. Returns whether it was used.
    var onHorizontalScroll: ((CGFloat) -> Bool)?

    override func scrollWheel(with event: NSEvent) {
        onUserScroll?()
        var dx = event.scrollingDeltaX
        if !event.hasPreciseScrollingDeltas { dx *= 12 }
        // The code scrolls sideways under a fixed gutter, which the scroll view
        // itself cannot do, so mostly-horizontal movement is handled here.
        if abs(dx) > abs(event.scrollingDeltaY), onHorizontalScroll?(-dx) == true { return }
        super.scrollWheel(with: event)
    }
}

/// A slim bar showing, and controlling, how far the code is scrolled sideways.
final class HorizontalScrollBar: NSView {
    static let height: CGFloat = 12
    var onScroll: ((CGFloat) -> Void)?
    private var offset: CGFloat = 0
    private var overflow: CGFloat = 0
    private var viewport: CGFloat = 0
    private var dragStart: (x: CGFloat, offset: CGFloat)?

    func update(offset: CGFloat, overflow: CGFloat, viewport: CGFloat) {
        self.offset = offset
        self.overflow = overflow
        self.viewport = viewport
        isHidden = overflow <= 0
        needsDisplay = true
    }

    private var knob: NSRect {
        let track = bounds.insetBy(dx: 4, dy: 0)
        let width = max(36, track.width * viewport / (viewport + overflow))
        let x = track.minX + (track.width - width) * (overflow > 0 ? offset / overflow : 0)
        return NSRect(x: x, y: 3, width: width, height: 6)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.labelColor.withAlphaComponent(dragStart == nil ? 0.28 : 0.5).setFill()
        NSBezierPath(roundedRect: knob, xRadius: 3, yRadius: 3).fill()
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if !knob.insetBy(dx: 0, dy: -3).contains(point) {
            // A click in the track brings the knob under the pointer.
            let track = bounds.insetBy(dx: 4, dy: 0)
            let travel = track.width - knob.width
            if travel > 0 { onScroll?((point.x - track.minX - knob.width / 2) / travel * overflow) }
        }
        dragStart = (point.x, offset)
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let dragStart else { return }
        let point = convert(event.locationInWindow, from: nil)
        let travel = bounds.insetBy(dx: 4, dy: 0).width - knob.width
        guard travel > 0 else { return }
        onScroll?(dragStart.offset + (point.x - dragStart.x) / travel * overflow)
    }

    override func mouseUp(with event: NSEvent) {
        dragStart = nil
        needsDisplay = true
    }
}

/// A table row whose content is a SwiftUI view: a conversation, a comment box, or a fold.
final class HostedRowView: NSView {
    private var hosting: NSHostingView<AnyView>?

    override var isFlipped: Bool { true }

    func show(_ view: AnyView) {
        if let hosting {
            hosting.rootView = view
            return
        }
        let hosting = NSHostingView(rootView: view)
        // The table decides this row's size; the hosting view must not push back.
        hosting.sizingOptions = []
        hosting.frame = bounds
        hosting.autoresizingMask = [.width, .height]
        addSubview(hosting)
        self.hosting = hosting
    }
}
