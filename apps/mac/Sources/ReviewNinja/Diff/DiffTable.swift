import AppKit
import ReviewCore
import SwiftUI

/// The diff of one file: every line of it, in a table that only builds the rows on screen.
struct DiffTable: NSViewRepresentable, Equatable {
    let model: PullModel
    let path: String
    let diff: FileDiff
    let diffID: Int
    let isPreview: Bool
    let metrics: DiffMetrics
    let stickyScopes: StickyScopes
    let layout: DiffLayout
    let layoutVersion: Int
    let mode: ViewMode
    let wrap: Bool
    /// Whether the file opens past changes that only change imports.
    let skipImports: Bool
    /// Whether open comments and the composer float over the diff instead of splitting lines inline.
    let floatingComments: Bool
    /// Whether enclosing scopes stay pinned at the top while scrolling.
    let stickySignatures: Bool
    let stickyModel: StickyScrollModel
    let stickyMaxLines: Int
    let stickyScrollWithEditor: Bool
    let selection: LineSelection?
    let highlight: DiffHighlight?
    let syntax: SyntaxColors
    let scrollRequest: ScrollRequest?
    let find: FindState?
    let revealRequest: RevealRequest?
    let definitionHighlight: DefinitionHighlight?
    let definitionPicker: DefinitionPickerState?
    let splitRatio: CGFloat
    /// Called once the user finishes dragging the line between the halves of split view.
    let onSplitChange: (CGFloat) -> Void

    static func == (lhs: DiffTable, rhs: DiffTable) -> Bool {
        lhs.model === rhs.model
            && lhs.path == rhs.path
            && lhs.diffID == rhs.diffID
            && lhs.isPreview == rhs.isPreview
            && lhs.layoutVersion == rhs.layoutVersion
            && lhs.mode == rhs.mode
            && lhs.wrap == rhs.wrap
            && lhs.skipImports == rhs.skipImports
            && lhs.floatingComments == rhs.floatingComments
            && lhs.stickySignatures == rhs.stickySignatures
            && lhs.stickyModel == rhs.stickyModel
            && lhs.stickyMaxLines == rhs.stickyMaxLines
            && lhs.stickyScrollWithEditor == rhs.stickyScrollWithEditor
            && lhs.selection == rhs.selection
            && lhs.highlight === rhs.highlight
            && lhs.syntax == rhs.syntax
            && lhs.scrollRequest?.id == rhs.scrollRequest?.id
            && lhs.find == rhs.find
            && lhs.revealRequest?.id == rhs.revealRequest?.id
            && lhs.definitionHighlight == rhs.definitionHighlight
            && lhs.definitionPicker?.id == rhs.definitionPicker?.id
            && lhs.splitRatio == rhs.splitRatio
    }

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

/// A place in the diff's text: a row and a UTF-16 offset into it.
struct TextPoint: Comparable {
    var row: Int
    var offset: Int

    static func < (a: TextPoint, b: TextPoint) -> Bool {
        (a.row, a.offset) < (b.row, b.offset)
    }
}

struct TextSelection: Equatable {
    var side: DiffSide
    var anchor: TextPoint
    var head: TextPoint

    var start: TextPoint { min(anchor, head) }
    var end: TextPoint { max(anchor, head) }
}

/// The identifier currently underlined while holding Command over code.
struct CmdHover: Equatable {
    var row: Int
    var side: DiffSide
    var token: SymbolToken
}

@MainActor
final class DiffCoordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSPopoverDelegate, DiffNavigating {
    private var parent: DiffTable
    let container = DiffContainerView()
    private let scrollView = DiffScrollView()
    private let tableView = DiffRowsTableView()
    private let stickyView = StickyHeaderView()
    private let floatingOverlay = FloatingCommentsOverlayView()
    private let scrollBar = HorizontalScrollBar()
    private let splitHandle = SplitHandleView()
    private let ruler = OverviewRulerView()
    private let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("diff"))

    private var items: [DisplayItem] = []
    private var stickyScopes: StickyScopes
    private var allDeleted: Bool
    /// Populated only when the current layout contains folds; otherwise `parent.layout.rowToItem` is read directly.
    private var foldedRowToVisual: [(itemIndex: Int, folded: Bool)?]?
    private var pendingStickyJump: (row: Int, slotIndex: Int)?
    /// How far the code is scrolled sideways. The gutter stays put.
    private(set) var hOffset: CGFloat = 0
    private var maxColumns: Int
    private var heights: [String: CGFloat] = [:]
    private var texts: [Int: NSAttributedString] = [:]
    private var lines: [Int: CTLine] = [:]
    /// Conservative upper bound on displayed columns per row: any row whose bound fits the code width
    /// is guaranteed to occupy one line without invoking CoreText.
    private var upperColumns: [Int]
    private var wrapped: [WrapKey: [VisualLine]] = [:]
    /// Exact wrapped line counts discovered lazily when CoreText typesets visible rows.
    private var measuredLineCounts: [WrapKey: Int] = [:]
    private var pendingHeightItems = IndexSet()
    private var heightFlushScheduled = false

    private(set) var textSelection: TextSelection?
    /// What a double or triple click selected, which dragging then extends by words or lines.
    private var selectionUnit: (start: TextPoint, end: TextPoint, clicks: Int)?
    private var lineDrag: LineDrag?

    private struct LineDrag {
        var anchor: Int
        var side: DiffSide
        var comment: Bool
        var moved: Bool
    }
    private(set) var findHighlights: FindHighlights?
    /// Where the text selected within one line appears, by row.
    private(set) var sameText: [Int: [Range<Int>]] = [:]
    private(set) var cmdHover: CmdHover?
    private var flagsMonitor: Any?
    private var definitionPopover: NSPopover?
    private var appliedDefinitionHighlight: DefinitionHighlight?
    private var appliedDefinitionPickerID: Int?
    private var appliedFind: FindState?
    private var appliedReveal: Int?
    private var pendingReveal: RevealRequest?
    /// Followed live while the split is dragged, and saved when the drag ends.
    private(set) var splitRatio: CGFloat
    private var draggingSplit = false

    private var appliedDiffID: Int
    private var appliedLayoutVersion: Int?
    private var appliedHighlight: ObjectIdentifier?
    private var appliedSelection: LineSelection?
    private var appliedScrollRequest: Int?
    private var lastWidth: CGFloat = 0
    /// Empty space below the last row: always at least half a screen of overscroll, expanded further if a floating
    /// comment extends past the end of the file.
    private var bottomSpacerHeight: CGFloat = 1
    private var lastFloatingMaxBottom: CGFloat = 0
    private var pendingSpacerUpdate = false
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
    private static let spacerID = NSUserInterfaceItemIdentifier("spacer")

    private let paragraphStyle: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.tabStops = []
        style.defaultTabInterval = Theme.charWidth * CGFloat(Theme.tabColumns)
        style.lineBreakMode = .byClipping
        return style
    }()

    init(_ parent: DiffTable) {
        self.parent = parent
        appliedDiffID = parent.diffID
        splitRatio = parent.splitRatio
        maxColumns = parent.metrics.maxColumns
        upperColumns = parent.metrics.upperColumns
        stickyScopes = parent.stickyScopes
        allDeleted = parent.metrics.allDeleted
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
        scrollView.canScrollHorizontally = { [weak self] delta in self?.canScrollSideways(by: delta) ?? false }
        scrollBar.onScroll = { [weak self] offset in self?.setHOffset(offset) }

        container.elementsOnScreen = { [weak self] in self?.elementsOnScreen() ?? [] }
        container.copySelection = { [weak self] in self?.copySelection() ?? false }
        container.hasSelection = { [weak self] in self?.selectedString() != nil }
        container.selectAllText = { [weak self] in self?.selectAllText() }
        // The window records the new first responder only after asking it.
        container.focusChanged = { [weak self] in DispatchQueue.main.async { self?.redrawVisibleRows() } }
        container.splitPosition = { [weak self] in
            guard let self, self.mode == .split else { return nil }
            return self.splitX(self.viewportWidth)
        }
        splitHandle.scrollView = scrollView
        splitHandle.onDrag = { [weak self] x in self?.dragSplit(to: x) }
        splitHandle.onEnd = { [weak self] in self?.endSplitDrag() }
        splitHandle.onReset = { [weak self] in
            self?.setSplit(0.5)
            self?.parent.onSplitChange(0.5)
        }
        ruler.tableView = tableView
        ruler.scrollView = scrollView
        ruler.onJump = { [weak self] item in
            guard let self, !self.items.isEmpty else { return }
            self.changeCursor = nil
            self.scroll(toItem: min(item, self.items.count - 1), centered: true)
        }
        stickyView.coordinator = self
        stickyView.scrollView = scrollView
        stickyView.onSelectRow = { [weak self] row, slot in
            self?.jumpToStickyRow(row, slotIndex: slot)
        }
        floatingOverlay.coordinator = self
        floatingOverlay.scrollView = scrollView
        floatingOverlay.onMaxBottomChange = { [weak self] bottom in
            self?.updateBottomSpacer(floatingMaxBottom: bottom)
        }
        container.splitHandle = splitHandle
        container.scrollView = scrollView
        container.stickyView = stickyView
        container.floatingOverlay = floatingOverlay
        container.scrollBar = scrollBar
        container.ruler = ruler
        container.addSubview(scrollView)
        container.addSubview(stickyView)
        container.addSubview(floatingOverlay)
        container.addSubview(scrollBar)
        container.addSubview(splitHandle)
        container.addSubview(ruler)

        let clip = scrollView.contentView
        clip.postsBoundsChangedNotifications = true
        clip.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(clipBoundsChanged), name: NSView.boundsDidChangeNotification, object: clip)
        NotificationCenter.default.addObserver(
            self, selector: #selector(clipFrameChanged), name: NSView.frameDidChangeNotification, object: clip)
        // Rows change height as conversations are measured and lines wrap, which moves every mark below them.
        tableView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(tableFrameChanged), name: NSView.frameDidChangeNotification, object: tableView)
        parent.model.diffNavigator = self
        // A request made for whatever was showing before is not for this table.
        appliedReveal = parent.revealRequest?.id
        flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            MainActor.assumeIsolated { self?.refreshCmdHover() }
            return event
        }
    }

    func teardown() {
        NotificationCenter.default.removeObserver(self)
        if let flagsMonitor { NSEvent.removeMonitor(flagsMonitor) }
        flagsMonitor = nil
        definitionPopover?.close()
        definitionPopover = nil
        floatingOverlay.resetForDiffChange()
        widthSettled?.cancel()
        if parent.model.diffNavigator === self { parent.model.diffNavigator = nil }
    }

    private var clip: NSClipView { scrollView.contentView }
    private var viewportWidth: CGFloat { clip.bounds.width }
    var currentDiffID: Int { appliedDiffID }
    var model: PullModel { parent.model }
    var mode: ViewMode { parent.mode }
    var stickyScrollWithEditor: Bool { parent.stickyScrollWithEditor }

    // MARK: Updates

    func update(_ new: DiffTable) {
        let diffChanged = new.diffID != appliedDiffID
        let modeChanged = new.mode != parent.mode
        let wrapChanged = new.wrap != parent.wrap
        let floatingChanged = new.floatingComments != parent.floatingComments
        let syntaxChanged = new.syntax != parent.syntax
        let stickyModelChanged = new.stickyModel != parent.stickyModel
        let stickyScrollChanged = new.stickyScrollWithEditor != parent.stickyScrollWithEditor
        let stickyChanged =
            new.stickySignatures != parent.stickySignatures
            || stickyModelChanged
            || new.stickyMaxLines != parent.stickyMaxLines
        parent = new
        model.diffNavigator = self

        let highlightID = new.highlight.map(ObjectIdentifier.init)
        if diffChanged {
            // Reuse the table view and its row pool across files rather than tearing down AppKit views.
            appliedDiffID = new.diffID
            let live = tableView.rows(in: tableView.visibleRect)
            if live.length > 0 {
                for row in live.location..<NSMaxRange(live) {
                    (tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? CodeRowView)?
                        .invalidateForDiffChange()
                }
            }
            stickyView.update(mode: new.mode, unified: .empty, splitLeft: .empty, splitRight: .empty)
            floatingOverlay.resetForDiffChange()
            widthSettled?.cancel()
            widthSettled = nil
            maxColumns = new.metrics.maxColumns
            upperColumns = new.metrics.upperColumns
            allDeleted = new.metrics.allDeleted
            stickyScopes = new.stickyScopes
            pendingStickyJump = nil
            hOffset = 0
            texts.removeAll(keepingCapacity: true)
            lines.removeAll(keepingCapacity: true)
            wrapped.removeAll(keepingCapacity: true)
            measuredLineCounts.removeAll(keepingCapacity: true)
            pendingHeightItems.removeAll()
            heights.removeAll(keepingCapacity: true)
            textSelection = nil
            selectionUnit = nil
            lineDrag = nil
            findHighlights = nil
            sameText.removeAll(keepingCapacity: true)
            cmdHover = nil
            definitionPopover?.close()
            definitionPopover = nil
            appliedDefinitionPickerID = nil
            appliedFind = nil
            appliedReveal = new.revealRequest?.id
            pendingReveal = nil
            appliedLayoutVersion = nil
            appliedHighlight = highlightID
            appliedSelection = new.selection
            appliedScrollRequest = nil
            positioned = false
            hadComposer = false
            activeItem = nil
            changeCursor = nil
            lastFloatingMaxBottom = 0
        } else {
            stickyScopes = new.stickyScopes
            if highlightID != appliedHighlight || syntaxChanged {
                appliedHighlight = highlightID
                texts.removeAll(keepingCapacity: true)
                lines.removeAll(keepingCapacity: true)
                wrapped.removeAll(keepingCapacity: true)
                redrawVisibleRows()
                stickyView.needsDisplay = true
            }
        }
        if appliedLayoutVersion != new.layoutVersion {
            appliedLayoutVersion = new.layoutVersion
            applyLayout()
        }
        if !diffChanged, modeChanged {
            // Each side of a split view is selected separately, so a selection does not carry over.
            textSelection = nil
            textSelectionChanged()
            setHOffset(hOffset)
            container.needsLayout = true
            updateStickyHeader()
            syncFloatingOverlay()
        } else if modeChanged {
            container.needsLayout = true
        } else if !diffChanged, stickyChanged {
            updateStickyHeader()
        }
        if !diffChanged, floatingChanged {
            syncFloatingOverlay()
        }
        if stickyScrollChanged || diffChanged {
            stickyView.needsDisplay = true
        }
        if !diffChanged, wrapChanged || (modeChanged && new.wrap) {
            setHOffset(hOffset)
            rewrap()
        }
        if !draggingSplit, new.splitRatio != splitRatio { setSplit(new.splitRatio) }
        if !diffChanged, appliedSelection != new.selection {
            appliedSelection = new.selection
            redrawVisibleRows()
        }
        if appliedFind != new.find {
            appliedFind = new.find
            findHighlights = model.findHighlights()
            redrawVisibleRows()
        }
        if appliedDefinitionHighlight != new.definitionHighlight {
            appliedDefinitionHighlight = new.definitionHighlight
            redrawVisibleRows()
        }
        if appliedDefinitionPickerID != new.definitionPicker?.id {
            appliedDefinitionPickerID = new.definitionPicker?.id
            syncDefinitionPopover(new.definitionPicker)
        }
        positionIfNeeded()
        if let request = new.revealRequest, request.id != appliedReveal {
            appliedReveal = request.id
            pendingReveal = request
        }
        flushReveal()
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
        rebuildRowToVisual()
        // Conversations may have changed, so their measured heights cannot be trusted.
        heights.removeAll()
        activeItem = nil
        updateColumnWidth()
        bottomSpacerHeight = max(1, (clip.bounds.height / 2).rounded())
        tableView.reloadData()
        ruler.update(
            items: items, hiddenThreads: parent.layout.collapsedThreads,
            openThreads: parent.layout.openRowThreads)
        if let jump = pendingStickyJump, parent.layout.rowToItem.indices.contains(jump.row),
            parent.layout.rowToItem[jump.row] != -1
        {
            pendingStickyJump = nil
            jumpToStickyRow(jump.row, slotIndex: jump.slotIndex)
        } else if let anchor {
            restore(anchor)
        }

        let hasComposer: Bool
        if parent.floatingComments {
            hasComposer = parent.layout.floatingComposer != nil
            if let composer = parent.layout.floatingComposer, !hadComposer, positioned {
                switch composer {
                case .file:
                    scroll(toY: 0)
                case .line(let lineAnchor):
                    if parent.layout.rowToItem.indices.contains(lineAnchor.rowIndex) {
                        let itemIndex = parent.layout.rowToItem[lineAnchor.rowIndex]
                        if itemIndex != -1 {
                            let rect = tableView.rect(ofRow: itemIndex)
                            if rect.maxY > clip.bounds.maxY - 60 || rect.minY < clip.bounds.minY + 24 {
                                scroll(toItem: itemIndex, centered: true)
                            }
                        }
                    }
                }
            }
        } else {
            let composer =
                model.composer == nil ? nil : items.firstIndex { if case .composer = $0 { true } else { false } }
            hasComposer = composer != nil
            if let composer, !hadComposer, positioned {
                // Give the new comment box room, so it is not opened half off screen.
                let rect = tableView.rect(ofRow: composer)
                if rect.maxY > clip.bounds.maxY - 8 {
                    scroll(toY: rect.maxY - clip.bounds.height + 24)
                } else if rect.minY < clip.bounds.minY {
                    scroll(toY: rect.minY - Theme.scrollPadding)
                }
            }
        }
        hadComposer = hasComposer
        updateScrollBar()
        updateStickyHeader()
        syncFloatingOverlay()
        updateBottomSpacer()
    }

    private func desiredBottomSpacerHeight() -> CGFloat {
        let overscroll = (clip.bounds.height / 2).rounded()
        let contentEndY = items.isEmpty ? 0 : tableView.rect(ofRow: items.count - 1).maxY
        let floatingExtra = parent.floatingComments ? max(0, lastFloatingMaxBottom - contentEndY) : 0
        return max(1, max(overscroll, floatingExtra))
    }

    private func updateBottomSpacer(floatingMaxBottom: CGFloat? = nil) {
        if let floatingMaxBottom { lastFloatingMaxBottom = floatingMaxBottom }
        guard !items.isEmpty else { return }
        let target = desiredBottomSpacerHeight()
        guard abs(bottomSpacerHeight - target) > 1 else { return }
        bottomSpacerHeight = target
        guard !pendingSpacerUpdate else { return }
        pendingSpacerUpdate = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pendingSpacerUpdate = false
            let spacerRow = self.items.count
            guard self.tableView.numberOfRows > spacerRow else { return }
            self.noteHeights(IndexSet(integer: spacerRow))
            self.ruler.needsDisplay = true
        }
    }

    private func syncFloatingOverlay() {
        floatingOverlay.sync(
            enabled: parent.floatingComments,
            threads: parent.layout.floatingThreads,
            composer: parent.layout.floatingComposer,
            diff: parent.diff,
            rowToItem: parent.layout.rowToItem,
            mode: mode,
            splitRatio: splitRatio,
            scrollY: clip.bounds.minY,
            tableView: tableView)
    }

    private func rebuildRowToVisual() {
        let hasFolds = items.contains { if case .fold = $0 { true } else { false } }
        guard hasFolds else {
            foldedRowToVisual = nil
            return
        }
        let count = parent.diff.rows.count
        var mapping = [(itemIndex: Int, folded: Bool)?](repeating: nil, count: count)
        let rowToItem = parent.layout.rowToItem
        for row in 0..<min(count, rowToItem.count) where rowToItem[row] != -1 {
            mapping[row] = (rowToItem[row], false)
        }
        for (itemIndex, item) in items.enumerated() {
            guard case .fold(let id, let foldCount) = item else { continue }
            let end = min(count, id + foldCount)
            for row in id..<end where mapping[row] == nil {
                mapping[row] = (itemIndex, true)
            }
        }
        foldedRowToVisual = mapping
    }

    func diffRow(at index: Int) -> DiffRow? {
        parent.diff.rows.indices.contains(index) ? parent.diff.rows[index] : nil
    }

    private func updateStickyHeader() {
        guard parent.stickySignatures, !stickyScopes.new.isEmpty || !stickyScopes.old.isEmpty else {
            if stickyView.update(mode: mode, unified: .empty, splitLeft: .empty, splitRight: .empty) {
                container.needsLayout = true
            }
            return
        }
        let scrollTop = Double(clip.bounds.minY)
        let rowHeight = Double(Theme.lineHeight)
        let foldedMap = foldedRowToVisual
        let rowToItem = parent.layout.rowToItem
        let rectForRow: (Int) -> StickyRowRect? = { [self] row in
            let itemIndex: Int
            let folded: Bool
            if let foldedMap {
                guard foldedMap.indices.contains(row), let entry = foldedMap[row] else { return nil }
                itemIndex = entry.itemIndex
                folded = entry.folded
            } else {
                guard rowToItem.indices.contains(row) else { return nil }
                itemIndex = rowToItem[row]
                guard itemIndex != -1 else { return nil }
                folded = false
            }
            guard items.indices.contains(itemIndex) else { return nil }
            let rect = tableView.rect(ofRow: itemIndex)
            return StickyRowRect(
                top: Double(rect.minY), bottom: Double(rect.maxY), itemIndex: itemIndex, folded: folded)
        }

        let maxLines = clampStickyMaxLines(parent.stickyMaxLines)
        let unified: StickyHeaderState
        let splitLeft: StickyHeaderState
        let splitRight: StickyHeaderState
        switch mode {
        case .unified:
            unified = activeStickyHeader(
                scopes: allDeleted ? stickyScopes.old : stickyScopes.new,
                scrollTop: scrollTop,
                rowHeight: rowHeight,
                rectForRow: rectForRow,
                maxLines: maxLines)
            splitLeft = .empty
            splitRight = .empty
        case .split:
            unified = .empty
            splitLeft = activeStickyHeader(
                scopes: stickyScopes.old, scrollTop: scrollTop, rowHeight: rowHeight, rectForRow: rectForRow,
                maxLines: maxLines)
            splitRight = activeStickyHeader(
                scopes: stickyScopes.new, scrollTop: scrollTop, rowHeight: rowHeight, rectForRow: rectForRow,
                maxLines: maxLines)
        }

        if stickyView.update(mode: mode, unified: unified, splitLeft: splitLeft, splitRight: splitRight) {
            layoutStickyView()
        }
    }

    private func layoutStickyView() {
        let clipRect = container.convert(clip.bounds, from: clip)
        let width = clipRect.width > 0 ? clipRect.width : max(0, container.bounds.width - OverviewRulerView.width)
        let next = NSRect(x: clipRect.minX, y: 0, width: width, height: stickyView.totalHeight)
        if stickyView.frame != next {
            stickyView.frame = next
            stickyView.needsDisplay = true
        }
    }

    private func jumpToStickyRow(_ row: Int, slotIndex: Int) {
        let rowToItem = parent.layout.rowToItem
        guard rowToItem.indices.contains(row) else { return }
        let item = rowToItem[row]
        if item == -1 {
            let fold = items.lazy.compactMap { candidate -> Int? in
                guard case .fold(let id, let count) = candidate, id <= row, row < id + count else { return nil }
                return id
            }.first
            if let fold {
                pendingStickyJump = (row, slotIndex)
                DispatchQueue.main.async { [weak self] in self?.model.expandFold(fold) }
            }
            return
        }
        changeCursor = nil
        let targetY = tableView.rect(ofRow: item).minY - CGFloat(slotIndex) * Theme.lineHeight
        scroll(toY: targetY)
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
    /// else where the user left it, else with its first change in the middle.
    private func positionIfNeeded() {
        guard !positioned, clip.bounds.height > 0, appliedLayoutVersion != nil else { return }
        positioned = true
        let position = model.initialPosition
        model.initialPosition = .automatic
        if position != .automatic {
            show(position)
        } else if let remembered = model.scrollMemory[parent.path] {
            scroll(toY: remembered)
        } else if let change = parent.skipImports
            ? parent.metrics.firstNonImportChange
            : (parent.diff.changes.isEmpty ? nil : 0)
        {
            center(change: change)
        } else {
            scroll(toY: 0)
        }
    }

    /// Scrolls a block of changes, by its index in the diff's changes, to the middle of the view, or to the top
    /// when it is too tall to fit.
    private func center(change: Int) {
        let shown = parent.diff.rows(ofChange: change).map { parent.layout.rowToItem[$0] }.filter { $0 != -1 }
        guard let first = shown.min(), let last = shown.max() else { return }
        let top = tableView.rect(ofRow: first).minY
        let bottom = tableView.rect(ofRow: last).maxY
        let height = clip.bounds.height - HorizontalScrollBar.height
        if bottom - top > height - Theme.scrollPadding * 2 {
            scroll(toY: top - Theme.scrollPadding)
        } else {
            scroll(toY: (top + bottom - height) / 2)
        }
        changeCursor = parent.layout.changeItems.firstIndex(of: first)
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
            if parent.floatingComments {
                floatingOverlay.focus(id)
                if let entry = parent.layout.floatingThreads.first(where: { $0.thread.id == id }) {
                    if let row = entry.rowIndex, parent.layout.rowToItem.indices.contains(row),
                        parent.layout.rowToItem[row] != -1
                    {
                        scroll(toItem: parent.layout.rowToItem[row], centered: true)
                    } else {
                        scroll(toY: 0)
                    }
                    return
                }
                if let thread = model.threads(for: parent.path).first(where: { $0.id == id }),
                    let row = threadRow(parent.diff, thread),
                    parent.layout.rowToItem.indices.contains(row),
                    parent.layout.rowToItem[row] != -1
                {
                    scroll(toItem: parent.layout.rowToItem[row], centered: true)
                    return
                }
            }
            let index = items.firstIndex { if case .thread(let thread, _) = $0 { thread.id == id } else { false } }
            if let index { scroll(toItem: index, centered: true) }
        case .line(let number):
            guard let row = parent.diff.rows.firstIndex(where: { $0.newLine == number }) else { return }
            let current = findHighlights?.current
            pendingReveal = RevealRequest(
                id: 0, row: row, start: current?.line == row ? current?.range.lowerBound : nil)
            flushReveal()
        }
    }

    func topVisibleRow() -> Int? {
        captureAnchor()?.row
    }

    /// Room kept at the top for the find bar, which floats over the code.
    private static let findBarClearance: CGFloat = 44

    /// Brings the requested row into view, opening the fold it is in first.
    private func flushReveal() {
        guard let request = pendingReveal, positioned else { return }
        let rowToItem = parent.layout.rowToItem
        guard rowToItem.indices.contains(request.row) else {
            pendingReveal = nil
            return
        }
        let item = rowToItem[request.row]
        if item == -1 {
            let fold = items.lazy.compactMap { item -> Int? in
                guard case .fold(let id, let count) = item, id <= request.row, request.row < id + count else { return nil }
                return id
            }.first
            if let fold {
                // The table is laid out again with the fold open, and the reveal finishes then.
                // This can run during a SwiftUI update, which must not change state.
                DispatchQueue.main.async { [weak self] in self?.model.expandFold(fold) }
            } else {
                pendingReveal = nil
            }
            return
        }
        pendingReveal = nil
        let rect = tableView.rect(ofRow: item)
        let clearance = max(appliedFind == nil ? 0 : Self.findBarClearance, stickyView.contentHeight + 8)
        let top = clip.bounds.minY + clearance
        let bottom = clip.bounds.maxY - HorizontalScrollBar.height
        if rect.minY < top || rect.maxY > bottom {
            scroll(toY: rect.midY - clip.bounds.height / 2)
            changeCursor = nil
        }
        if let start = request.start { revealColumn(start, row: request.row) }
    }

    private func revealColumn(_ offset: Int, row: Int) {
        let codeWidth = cellWidth - Theme.gutterWidth(mode) - Theme.codePadding * 2
        let x = xOffset(offset, row: row)
        if x < hOffset || x > hOffset + codeWidth - 4 * Theme.charWidth {
            setHOffset(x - codeWidth / 3)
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
        if positioned, !parent.isPreview { model.scrollMemory[parent.path] = clip.bounds.minY }
        updateStickyHeader()
        floatingOverlay.updateScroll(scrollY: clip.bounds.minY, tableView: tableView)
        let visible = tableView.rows(in: tableView.visibleRect)
        for row in visible.location..<NSMaxRange(visible) {
            (tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? CodeRowView)?.refreshHover()
        }
        refreshCmdHover()
    }

    @objc private func tableFrameChanged() {
        // The table settles its row heights while the window draws, when asking for another draw does nothing.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.ruler.needsDisplay = true
            self.updateStickyHeader()
            self.floatingOverlay.updateScroll(scrollY: self.clip.bounds.minY, tableView: self.tableView)
            self.updateBottomSpacer()
        }
    }

    @objc private func clipFrameChanged() {
        let width = viewportWidth
        if width != lastWidth {
            lastWidth = width
            updateColumnWidth()
            setHOffset(hOffset)
            updateScrollBar()
            if parent.wrap { rewrap() }
            redrawVisibleRows()
            container.needsLayout = true
            // Conversations wrap differently at a new width. Those on screen report
            // their own height; the rest are measured again once resizing settles.
            widthSettled?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.remeasureHostedRows() }
            widthSettled = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
        }
        updateBottomSpacer()
        layoutStickyView()
        positionIfNeeded()
        flushReveal()
        updateStickyHeader()
        syncFloatingOverlay()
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

    /// Lines of code wrap to a new number of lines when their space changes.
    private func rewrap() {
        wrapped.removeAll(keepingCapacity: true)
        measuredLineCounts.removeAll(keepingCapacity: true)
        pendingHeightItems.removeAll()
        guard !items.isEmpty else { return }
        let anchor = positioned ? captureAnchor() : nil
        noteHeights(IndexSet(integersIn: 0..<items.count))
        if let anchor { restore(anchor) }
        redrawVisibleRows()
    }

    private func noteHeights(_ rows: IndexSet) {
        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0
        tableView.noteHeightOfRows(withIndexesChanged: rows)
        NSAnimationContext.endGrouping()
    }

    // MARK: Split

    /// Where the right half of split view begins, in a row of the given width.
    func splitX(_ width: CGFloat) -> CGFloat {
        (width * splitRatio).rounded(.down)
    }

    /// Width of a cell of code: the whole row, or the narrower half of split view.
    private var cellWidth: CGFloat {
        guard mode == .split else { return viewportWidth }
        let left = splitX(viewportWidth)
        return min(left, viewportWidth - left)
    }

    private func setSplit(_ ratio: CGFloat) {
        let ratio = AppModel.clampSplit(ratio)
        guard ratio != splitRatio else { return }
        splitRatio = ratio
        container.needsLayout = true
        setHOffset(hOffset)
        if parent.wrap && mode == .split { rewrap() }
        redrawVisibleRows()
        stickyView.needsDisplay = true
        syncFloatingOverlay()
        // Comment cards follow the split, and wrap to new heights.
        let visible = tableView.rows(in: tableView.visibleRect)
        let hosted = IndexSet(
            (visible.location..<NSMaxRange(visible)).filter { items.indices.contains($0) && isHosted(items[$0]) })
        if !hosted.isEmpty { tableView.reloadData(forRowIndexes: hosted, columnIndexes: [0]) }
        widthSettled?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.remeasureHostedRows() }
        widthSettled = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    private func dragSplit(to x: CGFloat) {
        guard viewportWidth > 0 else { return }
        draggingSplit = true
        setSplit(x / viewportWidth)
    }

    private func endSplitDrag() {
        guard draggingSplit else { return }
        draggingSplit = false
        parent.onSplitChange(splitRatio)
    }

    // MARK: Sideways scrolling

    /// How much wider the longest line is than the space for code.
    private var overflow: CGFloat {
        guard !parent.wrap else { return 0 }
        let codeWidth = cellWidth - Theme.gutterWidth(mode) - Theme.codePadding * 2
        return max(0, (CGFloat(maxColumns) * Theme.charWidth).rounded(.up) - codeWidth)
    }

    /// Whether the code can scroll any further in `delta`'s direction.
    private func canScrollSideways(by delta: CGFloat) -> Bool {
        guard overflow > 0 else { return false }
        if delta > 0 { return hOffset < overflow - 0.5 }
        if delta < 0 { return hOffset > 0.5 }
        return false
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
            if parent.stickyScrollWithEditor { stickyView.needsDisplay = true }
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

    /// Starts a drag over lines, from a line number or the comment button. A
    /// drag from the button comments on the lines it covers when it ends.
    func beginLineDrag(_ rowIndex: Int, side: DiffSide, comment: Bool) {
        var anchor = rowIndex
        // A shift-click extends the selection, so a drag from it moves the end that was clicked.
        if !comment, let selection = model.lineSelection, selection.side == side, selection.start != selection.end {
            anchor = rowIndex == selection.start ? selection.end : selection.start
        }
        lineDrag = LineDrag(anchor: anchor, side: side, comment: comment, moved: false)
    }

    func dragLines(_ event: NSEvent) {
        guard var drag = lineDrag else { return }
        tableView.autoscroll(with: event)
        let location = tableView.convert(event.locationInWindow, from: nil)
        let index = tableView.row(at: NSPoint(x: 1, y: location.y))
        guard index >= 0, let cell = cell(at: index, drag.side),
            drag.side == .left ? cell.row.kind != .add : cell.row.kind != .del
        else { return }
        // Until it leaves its line, a drag is a click, which keeps the selection it was on.
        guard drag.moved || cell.index != drag.anchor else { return }
        drag.moved = true
        lineDrag = drag
        model.dragLines(from: drag.anchor, to: cell.index, side: drag.side, in: parent.diff)
    }

    func endLineDrag() {
        guard let drag = lineDrag else { return }
        lineDrag = nil
        if drag.comment { model.openComposer(at: drag.anchor, side: drag.side) }
    }

    /// Collapsed conversations on a row, which its gutter marks.
    func collapsedThreads(_ rowIndex: Int) -> [ReviewThread] {
        parent.layout.collapsedThreads[rowIndex] ?? []
    }

    /// Open floating conversations anchored to a row, which its gutter also marks.
    func openRowThreads(_ rowIndex: Int) -> [ReviewThread] {
        parent.floatingComments ? (parent.layout.openRowThreads[rowIndex] ?? []) : []
    }

    func toggleThreads(_ threads: [ReviewThread], allOpenFloating: Bool) {
        if allOpenFloating {
            for thread in threads { model.threadExpanded[thread.id] = false }
        } else {
            for thread in threads { model.threadExpanded[thread.id] = true }
            if let first = threads.first { floatingOverlay.focus(first.id) }
        }
    }

    func isFloatingHighlighted(_ rowIndex: Int, side: DiffSide) -> Bool {
        guard parent.floatingComments, let highlight = floatingOverlay.activeHighlight else { return false }
        return highlight.side == side && rowIndex >= highlight.startRow && rowIndex <= highlight.endRow
    }

    func floatingHighlightChanged() {
        redrawVisibleRows()
    }

    /// A line of code with its syntax colors and the parts that changed marked.
    func text(for rowIndex: Int) -> NSAttributedString {
        if let cached = texts[rowIndex] { return cached }
        guard parent.diff.rows.indices.contains(rowIndex) else { return NSAttributedString() }
        let row = parent.diff.rows[rowIndex]
        let text = NSMutableAttributedString(
            string: row.text,
            attributes: [.font: Theme.codeFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraphStyle])
        let length = text.length
        if let highlight = parent.highlight, highlight.rows.indices.contains(rowIndex) {
            for run in highlight.rows[rowIndex] where NSMaxRange(run.range) <= length {
                guard let color = parent.syntax.color(run.kind) else { continue }
                text.addAttribute(.foregroundColor, value: color, range: run.range)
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

    private func line(for rowIndex: Int) -> CTLine {
        if let cached = lines[rowIndex] { return cached }
        let line = CTLineCreateWithAttributedString(text(for: rowIndex))
        if lines.count > 4000 { lines.removeAll(keepingCapacity: true) }
        lines[rowIndex] = line
        return line
    }

    /// How far into a row's code a UTF-16 offset is drawn.
    func xOffset(_ offset: Int, row: Int) -> CGFloat {
        CTLineGetOffsetForStringIndex(line(for: row), offset, nil)
    }

    private func length(_ row: Int) -> Int {
        guard parent.diff.rows.indices.contains(row) else { return 0 }
        return parent.diff.rows[row].text.utf16.count
    }

    // MARK: Wrapping

    /// Part of a row's code, drawn on a line of its own.
    struct VisualLine {
        var range: Range<Int>
        var line: CTLine
    }

    private struct WrapKey: Hashable {
        var row: Int
        var width: Int
    }

    /// Where a row's code wraps: across unified view, or within one half of split view.
    private func wrapWidth(_ half: DiffSide?) -> CGFloat {
        let width = column.width
        let cell =
            switch half {
            case nil: width
            case .left: splitX(width)
            case .right: width - splitX(width)
            }
        let gutter = Theme.gutterWidth(half == nil ? .unified : .split)
        return max(Theme.charWidth * 8, cell - gutter - Theme.codePadding * 2)
    }

    private func fits(_ row: Int, _ width: CGFloat) -> Bool {
        guard upperColumns.indices.contains(row) else { return true }
        return CGFloat(upperColumns[row]) * Theme.charWidth <= width
    }

    /// Fast pure-UTF8 monospace word-wrap line count used by `heightOfRow` for off-screen rows so opening
    /// large files never runs CoreText `CTTypesetter` across thousands of unseen lines.
    private static func estimateWrappedLineCount(_ text: String, maxColumns: Int, tabColumns: Int) -> Int {
        guard maxColumns > 0 else { return 1 }
        var lines = 1
        var col = 0
        var lastBreakCol = 0
        for byte in text.utf8 {
            let step: Int
            let breakAfter: Bool
            if byte < 0x80 {
                if byte == 9 {
                    step = tabColumns - (col % tabColumns)
                    breakAfter = true
                } else {
                    step = 1
                    breakAfter = byte == 32 || byte == 45 || byte == 47 || byte == 44 || byte == 59
                }
            } else if (byte & 0xC0) != 0x80 {
                step = 1
                breakAfter = false
            } else {
                continue
            }
            if col + step > maxColumns {
                lines += 1
                if lastBreakCol > 0 && lastBreakCol < col {
                    col = (col - lastBreakCol) + step
                } else {
                    col = step
                }
                lastBreakCol = 0
            } else {
                col += step
            }
            if breakAfter { lastBreakCol = col }
        }
        return lines
    }

    private func scheduleHeightCorrection(forDiffRow row: Int) {
        let rowToItem = parent.layout.rowToItem
        guard rowToItem.indices.contains(row) else { return }
        let itemIndex = rowToItem[row]
        guard itemIndex != -1 else { return }
        pendingHeightItems.insert(itemIndex)
        guard !heightFlushScheduled else { return }
        heightFlushScheduled = true
        let expectedDiffID = appliedDiffID
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.heightFlushScheduled = false
            guard self.appliedDiffID == expectedDiffID, !self.pendingHeightItems.isEmpty else {
                self.pendingHeightItems.removeAll()
                return
            }
            let changed = self.pendingHeightItems
            self.pendingHeightItems.removeAll()
            let valid = changed.filteredIndexSet { self.items.indices.contains($0) }
            guard !valid.isEmpty else { return }
            let anchor = self.positioned ? self.captureAnchor() : nil
            self.noteHeights(valid)
            if let anchor { self.restore(anchor) }
        }
    }

    /// A row's code as drawn: one line, or several when long lines wrap.
    func visualLines(_ row: Int, in half: DiffSide?) -> [VisualLine] {
        guard parent.diff.rows.indices.contains(row) else { return [] }
        let width = wrapWidth(half)
        guard parent.wrap, !fits(row, width) else {
            return [VisualLine(range: 0..<length(row), line: line(for: row))]
        }
        let key = WrapKey(row: row, width: Int(width))
        if let cached = wrapped[key] { return cached }
        let typesetter = CTTypesetterCreateWithAttributedString(text(for: row))
        let length = length(row)
        var result: [VisualLine] = []
        var start = 0
        repeat {
            let end = min(length, start + max(1, CTTypesetterSuggestLineBreak(typesetter, start, Double(width))))
            let line = CTTypesetterCreateLine(typesetter, CFRange(location: start, length: end - start))
            result.append(VisualLine(range: start..<end, line: line))
            start = end
        } while start < length
        let maxCols = max(8, Int(floor(width / Theme.charWidth)))
        let previous =
            measuredLineCounts[key]
            ?? Self.estimateWrappedLineCount(
                parent.diff.rows[row].text, maxColumns: maxCols, tabColumns: Theme.tabColumns)
        if measuredLineCounts.count > 8000 { measuredLineCounts.removeAll(keepingCapacity: true) }
        measuredLineCounts[key] = result.count
        if result.count != previous {
            scheduleHeightCorrection(forDiffRow: row)
        }
        if wrapped.count > 4000 { wrapped.removeAll(keepingCapacity: true) }
        wrapped[key] = result
        return result
    }

    private func lineCount(_ cell: DiffCell?, in half: DiffSide?) -> Int {
        guard parent.wrap, let cell, parent.diff.rows.indices.contains(cell.index) else { return 1 }
        let width = wrapWidth(half)
        if fits(cell.index, width) { return 1 }
        let key = WrapKey(row: cell.index, width: Int(width))
        if let measured = measuredLineCounts[key] { return measured }
        if let cached = wrapped[key] { return cached.count }
        let maxCols = max(8, Int(floor(width / Theme.charWidth)))
        return Self.estimateWrappedLineCount(
            parent.diff.rows[cell.index].text, maxColumns: maxCols, tabColumns: Theme.tabColumns)
    }

    // MARK: Text selection

    /// Unified view is one column of text; split view has two, selected separately.
    private func textSide(_ side: DiffSide) -> DiffSide {
        mode == .split ? side : .right
    }

    private func isOnTextSide(_ row: Int, _ side: DiffSide) -> Bool {
        guard mode == .split else { return true }
        let kind = parent.diff.rows[row].kind
        return side == .left ? kind != .add : kind != .del
    }

    /// The part of a row that is selected, and whether the selection continues past its end.
    func selectedRange(row: Int, side: DiffSide) -> (range: Range<Int>, continues: Bool)? {
        guard let selection = textSelection, selection.side == textSide(side),
            row >= selection.start.row, row <= selection.end.row, isOnTextSide(row, selection.side)
        else { return nil }
        let length = length(row)
        let lower = row == selection.start.row ? min(selection.start.offset, length) : 0
        let upper = row == selection.end.row ? min(selection.end.offset, length) : length
        let continues = row < selection.end.row
        guard lower < upper || continues else { return nil }
        return (lower..<max(lower, upper), continues)
    }

    var isFocused: Bool {
        guard let window = container.window else { return false }
        return window.isKeyWindow && window.firstResponder === container
    }

    private func cell(at item: Int, _ side: DiffSide) -> DiffCell? {
        guard items.indices.contains(item) else { return nil }
        switch items[item] {
        case .line(let cell): return cell
        case .pair(let left, let right): return side == .left ? left : right
        default: return nil
        }
    }

    /// The place in the text under a point of the table. Off the end of the
    /// text, or between lines, it snaps to the nearest line on the same side.
    private func textPoint(at point: NSPoint, side fixed: DiffSide?) -> (point: TextPoint, side: DiffSide)? {
        guard !items.isEmpty else { return nil }
        let half = splitX(column.width)
        let side = fixed ?? (mode == .split && point.x < half ? .left : .right)
        var index = tableView.row(at: NSPoint(x: 1, y: point.y))
        if index < 0 || index >= items.count { index = point.y < 0 ? 0 : items.count - 1 }

        if let cell = cell(at: index, side) {
            let origin = mode == .split && side == .right ? half : 0
            let x = point.x - origin - Theme.gutterWidth(mode) - Theme.codePadding + hOffset
            let lines = visualLines(cell.index, in: mode == .split ? side : nil)
            let number = Int((point.y - tableView.rect(ofRow: index).minY) / Theme.lineHeight)
            let line = lines[min(max(0, number), lines.count - 1)]
            var offset = line.range.lowerBound
            if x > 0 {
                let found = CTLineGetStringIndexForPosition(line.line, CGPoint(x: x, y: 0))
                if found != kCFNotFound { offset = min(max(line.range.lowerBound, found), line.range.upperBound) }
            }
            return (TextPoint(row: cell.index, offset: offset), side)
        }
        for item in stride(from: index - 1, through: 0, by: -1) {
            if let cell = cell(at: item, side) { return (TextPoint(row: cell.index, offset: length(cell.index)), side) }
        }
        for item in (index + 1)..<items.count {
            if let cell = cell(at: item, side) { return (TextPoint(row: cell.index, offset: 0), side) }
        }
        return nil
    }

    /// The word or line around a point, for double and triple clicks.
    private func unit(around point: TextPoint, clicks: Int) -> (start: TextPoint, end: TextPoint) {
        if clicks >= 3 {
            return (TextPoint(row: point.row, offset: 0), TextPoint(row: point.row, offset: length(point.row)))
        }
        let text = text(for: point.row)
        guard text.length > 0 else { return (point, point) }
        let word = text.doubleClick(at: min(point.offset, text.length - 1))
        return (TextPoint(row: point.row, offset: word.location), TextPoint(row: point.row, offset: NSMaxRange(word)))
    }

    func beginTextSelection(_ event: NSEvent) {
        let location = tableView.convert(event.locationInWindow, from: nil)
        container.window?.makeFirstResponder(container)
        guard let (point, side) = textPoint(at: location, side: nil) else { return }
        if event.modifierFlags.contains(.shift), var selection = textSelection, selection.side == side {
            selection.head = point
            textSelection = selection
            selectionUnit = nil
        } else if event.clickCount > 1 {
            let unit = unit(around: point, clicks: event.clickCount)
            selectionUnit = (unit.start, unit.end, event.clickCount)
            textSelection = TextSelection(side: side, anchor: unit.start, head: unit.end)
        } else {
            selectionUnit = nil
            textSelection = TextSelection(side: side, anchor: point, head: point)
        }
        textSelectionChanged()
    }

    func dragTextSelection(_ event: NSEvent) {
        guard var selection = textSelection else { return }
        tableView.autoscroll(with: event)
        let location = tableView.convert(event.locationInWindow, from: nil)
        guard let (point, _) = textPoint(at: location, side: selection.side) else { return }
        if let unit = selectionUnit {
            let around = self.unit(around: point, clicks: unit.clicks)
            if point < unit.start {
                selection.anchor = unit.end
                selection.head = around.start
            } else {
                selection.anchor = unit.start
                selection.head = max(around.end, unit.end)
            }
        } else {
            selection.head = point
        }
        guard selection != textSelection else { return }
        textSelection = selection
        textSelectionChanged()
    }

    private func selectAllText() {
        let side: DiffSide = .right
        guard let last = parent.diff.rows.indices.last(where: { isOnTextSide($0, side) }),
            let first = parent.diff.rows.indices.first(where: { isOnTextSide($0, side) })
        else { return }
        selectionUnit = nil
        textSelection = TextSelection(
            side: side, anchor: TextPoint(row: first, offset: 0), head: TextPoint(row: last, offset: length(last)))
        textSelectionChanged()
    }

    private func textSelectionChanged() {
        // Find and search start from a selection within one line, as in a text editor.
        if let selection = textSelection, selection.start.row == selection.end.row,
            let text = selectedString(), !text.trimmingCharacters(in: .whitespaces).isEmpty
        {
            model.selectedText = text
        } else {
            model.selectedText = nil
        }
        sameText = model.selectedText.map(occurrences) ?? [:]
        redrawVisibleRows()
    }

    private func occurrences(of text: String) -> [Int: [Range<Int>]] {
        guard (text as NSString).length <= 200 else { return [:] }
        var found: [Int: [Range<Int>]] = [:]
        for (index, row) in parent.diff.rows.enumerated() {
            let line = row.text as NSString
            var from = 0
            while from < line.length {
                let rest = NSRange(location: from, length: line.length - from)
                let match = line.range(of: text, options: .literal, range: rest)
                guard match.location != NSNotFound else { break }
                found[index, default: []].append(match.location..<NSMaxRange(match))
                from = NSMaxRange(match)
            }
        }
        return found
    }

    func selectedString() -> String? {
        guard let selection = textSelection, selection.start < selection.end else { return nil }
        var parts: [String] = []
        for row in selection.start.row...selection.end.row where isOnTextSide(row, selection.side) {
            guard let range = selectedRange(row: row, side: selection.side) else {
                parts.append("")
                continue
            }
            let text = parent.diff.rows[row].text as NSString
            parts.append(text.substring(with: NSRange(location: range.range.lowerBound, length: range.range.count)))
        }
        let joined = parts.joined(separator: "\n")
        return joined.isEmpty ? nil : joined
    }

    private func copySelection() -> Bool {
        guard let text = selectedString() else { return false }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        return true
    }

    // MARK: Go to Definition (Command-hover & Command-click)

    func definitionHighlightRange(row: Int, side: DiffSide) -> Range<Int>? {
        guard let highlight = parent.definitionHighlight,
            highlight.path == parent.path,
            side == .right,
            parent.diff.rows.indices.contains(row),
            parent.diff.rows[row].newLine == highlight.line
        else { return nil }
        let len = length(row)
        guard highlight.range.lowerBound >= 0, highlight.range.upperBound <= len, !highlight.range.isEmpty else {
            return nil
        }
        return highlight.range
    }

    private func codeSymbol(at tablePoint: NSPoint) -> (row: Int, side: DiffSide, token: SymbolToken, rect: NSRect)? {
        guard !items.isEmpty else { return nil }
        let itemIndex = tableView.row(at: tablePoint)
        guard itemIndex >= 0, items.indices.contains(itemIndex) else { return nil }

        let half = splitX(column.width)
        let side: DiffSide = mode == .split && tablePoint.x < half ? .left : .right
        guard let cell = cell(at: itemIndex, side) else { return nil }

        let origin = mode == .split && side == .right ? half : 0
        let codeStartX = origin + Theme.gutterWidth(mode)
        guard tablePoint.x >= codeStartX else { return nil }
        if mode == .split, side == .left, tablePoint.x >= half { return nil }

        let x = tablePoint.x - codeStartX - Theme.codePadding + hOffset
        guard x >= 0 else { return nil }

        let rowRect = tableView.rect(ofRow: itemIndex)
        let lines = visualLines(cell.index, in: mode == .split ? side : nil)
        let number = Int((tablePoint.y - rowRect.minY) / Theme.lineHeight)
        guard lines.indices.contains(number) else { return nil }
        let line = lines[number]
        let lineWidth = CGFloat(CTLineGetTypographicBounds(line.line, nil, nil, nil))
        guard x <= lineWidth else { return nil }

        var offset = CTLineGetStringIndexForPosition(line.line, CGPoint(x: x, y: 0))
        guard offset != kCFNotFound else { return nil }
        // CTLineGetStringIndexForPosition rounds to the nearest glyph boundary; step back when x lies left of offset.
        if offset > line.range.lowerBound {
            let boundaryX = CTLineGetOffsetForStringIndex(line.line, offset, nil)
            if x < boundaryX { offset -= 1 }
        }
        offset = min(max(line.range.lowerBound, offset), max(line.range.lowerBound, line.range.upperBound - 1))

        guard let token = symbolAt(line: cell.row.text, offset: offset) else { return nil }

        let tokStart = max(token.range.lowerBound, line.range.lowerBound)
        let tokEnd = min(token.range.upperBound, line.range.upperBound)
        let startX = codeStartX + Theme.codePadding - hOffset + CTLineGetOffsetForStringIndex(line.line, tokStart, nil)
        let endX = codeStartX + Theme.codePadding - hOffset + CTLineGetOffsetForStringIndex(line.line, tokEnd, nil)
        let rect = NSRect(
            x: startX,
            y: rowRect.minY + CGFloat(number) * Theme.lineHeight,
            width: max(8, endX - startX),
            height: Theme.lineHeight)
        return (cell.index, side, token, rect)
    }

    func updateCmdHover(windowPoint: NSPoint?) {
        let next: CmdHover?
        if let windowPoint,
            let window = container.window,
            window.isKeyWindow,
            window.attachedSheet == nil,
            lineDrag == nil,
            definitionPopover?.isShown != true,
            NSEvent.modifierFlags.contains(.command)
        {
            let tablePoint = tableView.convert(windowPoint, from: nil)
            if tableView.visibleRect.contains(tablePoint), let hit = codeSymbol(at: tablePoint) {
                next = CmdHover(row: hit.row, side: hit.side, token: hit.token)
            } else {
                next = nil
            }
        } else {
            next = nil
        }

        guard next != cmdHover else { return }
        let old = cmdHover
        cmdHover = next
        redrawRowsForCmdHover(old: old, new: next)
        if next != nil {
            NSCursor.pointingHand.set()
        } else if let window = container.window {
            let point = scrollView.convert(window.mouseLocationOutsideOfEventStream, from: nil)
            if scrollView.bounds.contains(point) {
                NSCursor.iBeam.set()
            }
        }
    }

    func refreshCmdHover() {
        guard let window = container.window, window.isKeyWindow else {
            updateCmdHover(windowPoint: nil)
            return
        }
        updateCmdHover(windowPoint: window.mouseLocationOutsideOfEventStream)
    }

    private func redrawRowsForCmdHover(old: CmdHover?, new: CmdHover?) {
        let live = tableView.rows(in: tableView.visibleRect)
        guard live.length > 0 else { return }
        var targetRows = Set<Int>()
        if let old { targetRows.insert(old.row) }
        if let new { targetRows.insert(new.row) }
        for itemIndex in live.location..<NSMaxRange(live) {
            guard items.indices.contains(itemIndex) else { continue }
            let matches: Bool =
                switch items[itemIndex] {
                case .line(let cell): targetRows.contains(cell.index)
                case .pair(let left, let right):
                    (left.map { targetRows.contains($0.index) } ?? false)
                        || (right.map { targetRows.contains($0.index) } ?? false)
                default: false
                }
            if matches, let view = tableView.view(atColumn: 0, row: itemIndex, makeIfNecessary: false) as? CodeRowView {
                view.needsDisplay = true
                container.window?.invalidateCursorRects(for: view)
            }
        }
    }

    func cmdClick(_ event: NSEvent) -> Bool {
        let location = tableView.convert(event.locationInWindow, from: nil)
        guard let hit = codeSymbol(at: location) else { return false }
        let old = cmdHover
        cmdHover = nil
        redrawRowsForCmdHover(old: old, new: nil)
        let line = parent.diff.rows.indices.contains(hit.row) ? parent.diff.rows[hit.row].newLine : nil
        model.goToDefinition(token: hit.token, in: parent.path, line: line, diff: parent.diff, anchorRect: hit.rect)
        return true
    }

    private func syncDefinitionPopover(_ picker: DefinitionPickerState?) {
        definitionPopover?.close()
        definitionPopover = nil
        guard let picker, tableView.window != nil else { return }

        let popover = NSPopover()
        popover.behavior = .transient
        popover.delegate = self
        popover.contentViewController = NSHostingController(
            rootView: DefinitionPickerView(
                picker: picker,
                onSelect: { [weak self] target in
                    self?.model.jumpToDefinition(target, fromPath: picker.fromPath, fromLine: picker.fromLine)
                },
                onDismiss: { [weak self] in
                    self?.model.dismissDefinitionPicker()
                }
            )
        )
        let rect = picker.anchorRect.intersection(tableView.visibleRect)
        let anchor = rect.isNull || rect.isEmpty ? NSRect(x: tableView.visibleRect.midX, y: tableView.visibleRect.midY, width: 1, height: 1) : rect
        popover.show(relativeTo: anchor, of: tableView, preferredEdge: .maxY)
        definitionPopover = popover
    }

    func popoverDidClose(_ notification: Notification) {
        if let popover = notification.object as? NSPopover, popover === definitionPopover {
            definitionPopover = nil
            if model.definitionPicker != nil {
                model.dismissDefinitionPicker()
            }
        }
    }

    private func isHosted(_ item: DisplayItem) -> Bool {
        switch item {
        case .line, .pair: false
        default: true
        }
    }

    private func content(for item: DisplayItem) -> HostedRowContent {
        HostedRowContent(item: item, model: model, mode: mode, split: splitRatio, diff: parent.diff)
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
            guard items.indices.contains(row),
                let view = tableView.view(atColumn: 0, row: row, makeIfNecessary: false)
            else { return [] }
            // A code row describes its lines itself; the rest are views.
            return (view as? CodeRowView)?.accessibilityChildren() ?? NSAccessibility.unignoredChildren(from: [view])
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        items.isEmpty ? 0 : items.count + 1
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if row == items.count { return bottomSpacerHeight }
        let item = items[row]
        switch item {
        case .line(let cell): return Theme.lineHeight * CGFloat(lineCount(cell, in: nil))
        case .pair(let left, let right):
            return Theme.lineHeight * CGFloat(max(lineCount(left, in: .left), lineCount(right, in: .right)))
        case .fold, .gap: return Theme.bandHeight
        case .thread, .composer: return heights[item.key] ?? measure(item)
        }
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        false
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if row == items.count {
            return tableView.makeView(withIdentifier: Self.spacerID, owner: nil)
                ?? {
                    let view = NSView()
                    view.identifier = Self.spacerID
                    return view
                }()
        }
        let item = items[row]
        guard isHosted(item) else {
            let view =
                tableView.makeView(withIdentifier: Self.codeID, owner: nil) as? CodeRowView
                ?? {
                    let view = CodeRowView()
                    view.identifier = Self.codeID
                    return view
                }()
            view.configure(item: item, index: row, diffID: appliedDiffID, coordinator: self)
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

final class DiffRowsTableView: NSTableView {
    override func layout() {
        super.layout()

        // Looking up a distant row can refine AppKit's estimated heights above the viewport.
        // Newly created rows use the new positions, but retained views can keep their old Y
        // until recycled. Reconcile just the live views, without reloading comment editors.
        let count = numberOfRows
        enumerateAvailableRowViews { view, row in
            guard (0..<count).contains(row) else { return }
            let y = self.rect(ofRow: row).minY
            guard abs(view.frame.minY - y) >= 0.5 else { return }
            view.setFrameOrigin(NSPoint(x: view.frame.minX, y: y))
        }
    }
}

/// Holds the scrolling diff and the bar for scrolling it sideways.
///
/// To assistive apps it is a list of the lines and threads on screen. The
/// table underneath is left out: AppKit describes every row of the file, off
/// screen included, and reading one screen of it takes seconds.
final class DiffContainerView: NSView, NSMenuItemValidation {
    weak var scrollView: NSScrollView?
    weak var scrollBar: NSView?
    var elementsOnScreen: (() -> [Any])?
    var copySelection: (() -> Bool)?
    var hasSelection: (() -> Bool)?
    var selectAllText: (() -> Void)?
    var focusChanged: (() -> Void)?
    /// Where the halves of split view meet, or nil in unified view.
    var splitPosition: (() -> CGFloat?)?
    weak var splitHandle: SplitHandleView?
    weak var stickyView: StickyHeaderView?
    weak var floatingOverlay: FloatingCommentsOverlayView?
    weak var ruler: NSView?

    override var isFlipped: Bool { true }

    // Takes focus when text is selected, so that the Edit menu acts on the selection.
    override var acceptsFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        focusChanged?()
        return true
    }

    override func resignFirstResponder() -> Bool {
        focusChanged?()
        return true
    }

    @objc func copy(_ sender: Any?) {
        if copySelection?() != true { NSSound.beep() }
    }

    override func selectAll(_ sender: Any?) {
        selectAllText?()
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(copy(_:)): hasSelection?() ?? false
        case #selector(selectAll(_:)): true
        default: true
        }
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .list }
    override func accessibilityLabel() -> String? { "Diff" }
    override func accessibilityChildren() -> [Any]? { elementsOnScreen?() ?? [] }

    override func layout() {
        super.layout()
        let rulerWidth = ruler == nil ? 0 : OverviewRulerView.width
        let width = max(0, bounds.width - rulerWidth)
        scrollView?.frame = NSRect(x: 0, y: 0, width: width, height: bounds.height)
        // Size overlays to the scroll view's clip view rather than its full frame so a visible
        // legacy vertical scrollbar does not shift split view's center divider or get covered.
        let contentRect: NSRect
        if let scrollView, scrollView.contentView.bounds.width > 0 {
            contentRect = convert(scrollView.contentView.bounds, from: scrollView.contentView)
        } else {
            contentRect = NSRect(x: 0, y: 0, width: width, height: bounds.height)
        }
        if let stickyView {
            stickyView.frame = NSRect(
                x: contentRect.minX, y: 0, width: contentRect.width, height: stickyView.totalHeight)
        }
        if let floatingOverlay {
            let next = NSRect(x: contentRect.minX, y: 0, width: contentRect.width, height: bounds.height)
            if floatingOverlay.frame != next {
                floatingOverlay.frame = next
                floatingOverlay.needsDisplay = true
            }
        }
        ruler?.frame = NSRect(x: width, y: 0, width: rulerWidth, height: bounds.height)
        ruler?.needsDisplay = true
        let height = HorizontalScrollBar.height
        scrollBar?.frame = NSRect(x: 0, y: bounds.height - height, width: max(0, width - 16), height: height)
        if let splitHandle {
            let x = splitPosition?()
            splitHandle.isHidden = x == nil
            splitHandle.frame = NSRect(
                x: contentRect.minX + (x ?? 0) - SplitHandleView.reach, y: 0, width: SplitHandleView.reach * 2 + 1,
                height: max(0, bounds.height - height))
            if splitHandle.isActive {
                window?.invalidateCursorRects(for: splitHandle)
            }
        }
    }
}

/// The grip on the line between the halves of split view. Dragging moves the
/// line; a double click puts it back in the middle.
final class SplitHandleView: NSView {
    /// How far either side of the line the grip reaches.
    static let reach: CGFloat = 3
    /// How long the pointer must pause over the grip before showing the
    /// resize indicator, so sweeping across the divider doesn't flash it.
    static let hoverDelay: TimeInterval = 0.2

    var onDrag: ((CGFloat) -> Void)?
    var onEnd: (() -> Void)?
    var onReset: (() -> Void)?
    weak var scrollView: NSScrollView?
    private var tracking: NSTrackingArea?
    private var hoverWorkItem: DispatchWorkItem?
    var isActive: Bool { dragging || hoverActive }
    private var hoverActive = false {
        didSet {
            guard hoverActive != oldValue else { return }
            needsDisplay = true
            window?.invalidateCursorRects(for: self)
            if hoverActive && !dragging {
                NSCursor.resizeLeftRight.set()
            }
        }
    }
    private var dragging = false {
        didSet {
            guard dragging != oldValue else { return }
            if dragging {
                NSCursor.resizeLeftRight.push()
            } else {
                NSCursor.pop()
            }
            needsDisplay = true
            window?.invalidateCursorRects(for: self)
        }
    }

    override var isHidden: Bool {
        didSet {
            if isHidden { cancelHover() }
        }
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .splitter }
    override func accessibilityLabel() -> String? { "Resize split view" }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func resetCursorRects() {
        if isActive {
            addCursorRect(bounds, cursor: .resizeLeftRight)
        }
    }

    private func cancelHover() {
        hoverWorkItem?.cancel()
        hoverWorkItem = nil
        hoverActive = false
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            cancelHover()
            if dragging { dragging = false }
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func mouseEntered(with event: NSEvent) {
        guard !dragging, !hoverActive else { return }
        hoverWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isHidden, !self.dragging, let window = self.window, window.isKeyWindow else { return }
            let point = self.convert(window.mouseLocationOutsideOfEventStream, from: nil)
            guard self.bounds.contains(point) else { return }
            self.hoverWorkItem = nil
            self.hoverActive = true
        }
        hoverWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.hoverDelay, execute: work)
    }

    override func mouseExited(with event: NSEvent) {
        hoverWorkItem?.cancel()
        hoverWorkItem = nil
        if !dragging {
            hoverActive = false
        }
    }

    override func mouseDown(with event: NSEvent) {
        hoverWorkItem?.cancel()
        hoverWorkItem = nil
        if event.clickCount == 2 {
            hoverActive = false
            onReset?()
            return
        }
        dragging = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard dragging, let superview else { return }
        onDrag?(superview.convert(event.locationInWindow, from: nil).x)
    }

    override func mouseUp(with event: NSEvent) {
        guard dragging else { return }
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        dragging = false
        hoverActive = inside
        onEnd?()
    }

    // The grip sits over the code, which should still scroll under it.
    override func scrollWheel(with event: NSEvent) {
        scrollView?.scrollWheel(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isActive else { return }
        Theme.dragging.setFill()
        NSRect(x: Self.reach, y: 0, width: 1, height: bounds.height).fill()
    }
}

final class DiffScrollView: NSScrollView {
    var onUserScroll: (() -> Void)?
    /// Receives sideways movement. Returns whether it was used.
    var onHorizontalScroll: ((CGFloat) -> Bool)?
    /// Reports whether sideways movement in the given direction can still scroll code.
    var canScrollHorizontally: ((CGFloat) -> Bool)?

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
