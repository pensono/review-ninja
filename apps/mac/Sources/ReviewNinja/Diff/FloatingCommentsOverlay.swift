import AppKit
import ReviewCore
import SwiftUI

/// Renders open review threads and the active comment composer as draggable floating windows over the diff,
/// with smooth Bezier leader lines connecting each window back to its anchored line.
@MainActor
final class FloatingCommentsOverlayView: NSView {
    static let composerID = "__composer__"
    private static let defaultThreadHeight: CGFloat = 160
    private static let defaultComposerHeight: CGFloat = 190

    weak var coordinator: DiffCoordinator?
    weak var scrollView: NSScrollView?
    var onMaxBottomChange: ((CGFloat) -> Void)?
    private var lastReportedMaxBottom: CGFloat = 0

    private var floatingThreads: [FloatingThread] = []
    private var floatingComposer: ComposerPlacement?
    private var diff: FileDiff?
    private var mode: ViewMode = .unified
    private var splitRatio: CGFloat = 0.5
    private var rowToItem: [Int] = []

    private var placements: [FloatingWindowPlacement] = []
    private var cards: [String: FloatingCardHostView] = [:]
    private var measuredHeights: [String: CGFloat] = [:]
    private var dragOffsets: [String: FloatingPoint] = [:]
    private var dragOriginOffset: FloatingPoint?
    private var zOrder: [String] = []
    private(set) var focusedID: String?
    private(set) var hoveredID: String?
    private var draggingID: String?
    private var lastScrollY: CGFloat = 0

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Passes all pointer events outside floating windows straight through to the diff table below.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = superview.map { convert(point, from: $0) } ?? point
        for subview in subviews.reversed() where !subview.isHidden {
            if subview.frame.contains(local) {
                if let card = subview as? FloatingCardHostView,
                    NSApp.currentEvent?.type == .leftMouseDown,
                    focusedID != card.id
                {
                    let id = card.id
                    DispatchQueue.main.async { [weak self] in self?.focus(id) }
                }
                return subview.hitTest(point) ?? subview
            }
        }
        return nil
    }

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = abs(bounds.width - newSize.width) > 0.5
        let heightChanged = abs(bounds.height - newSize.height) > 0.5
        super.setFrameSize(newSize)
        if (widthChanged || heightChanged), !isHidden, !floatingThreads.isEmpty || floatingComposer != nil {
            relayoutNow(updateContent: widthChanged)
        }
    }

    func resetForDiffChange() {
        for card in cards.values { card.removeFromSuperview() }
        cards.removeAll()
        measuredHeights.removeAll()
        dragOffsets.removeAll()
        dragOriginOffset = nil
        zOrder.removeAll()
        focusedID = nil
        hoveredID = nil
        draggingID = nil
        placements = []
        floatingThreads = []
        floatingComposer = nil
        diff = nil
        reportMaxBottom(0)
        needsDisplay = true
    }

    private func reportMaxBottom(_ next: CGFloat) {
        let rounded = next.rounded(.up)
        guard abs(rounded - lastReportedMaxBottom) > 1 else { return }
        lastReportedMaxBottom = rounded
        onMaxBottomChange?(rounded)
    }

    func focus(_ id: String) {
        let changed = focusedID != id
        focusedID = id
        bringToFront(id)
        if changed {
            refreshCardChrome()
            coordinator?.floatingHighlightChanged()
        }
        needsDisplay = true
    }

    /// Row range highlighted in the diff for the currently hovered or focused floating window.
    var activeHighlight: (startRow: Int, endRow: Int, side: DiffSide)? {
        guard let activeID = draggingID ?? hoveredID ?? focusedID else { return nil }
        if activeID == Self.composerID {
            guard case .line(let anchor) = floatingComposer else { return nil }
            return (min(anchor.startRowIndex, anchor.rowIndex), max(anchor.startRowIndex, anchor.rowIndex), anchor.side)
        }
        guard let entry = floatingThreads.first(where: { $0.thread.id == activeID }), let row = entry.rowIndex else {
            return nil
        }
        let start = entry.startRowIndex ?? row
        return (min(start, row), max(start, row), entry.side)
    }

    func sync(
        enabled: Bool,
        threads: [FloatingThread],
        composer: ComposerPlacement?,
        diff: FileDiff,
        rowToItem: [Int],
        mode: ViewMode,
        splitRatio: CGFloat,
        scrollY: CGFloat,
        tableView: NSTableView
    ) {
        self.diff = diff
        self.rowToItem = rowToItem
        self.mode = mode
        self.splitRatio = splitRatio
        self.lastScrollY = scrollY

        if !enabled || (threads.isEmpty && composer == nil) {
            floatingThreads = []
            floatingComposer = nil
            placements = []
            for card in cards.values { card.removeFromSuperview() }
            cards.removeAll()
            if hoveredID != nil || focusedID != nil {
                hoveredID = nil
                focusedID = nil
                coordinator?.floatingHighlightChanged()
            }
            isHidden = true
            reportMaxBottom(0)
            needsDisplay = true
            return
        }

        isHidden = false
        let hadComposer = floatingComposer != nil
        floatingThreads = threads
        floatingComposer = composer
        if hadComposer && composer == nil {
            dragOffsets.removeValue(forKey: Self.composerID)
            measuredHeights.removeValue(forKey: Self.composerID)
        }
        if !hadComposer && composer != nil {
            focusedID = Self.composerID
            bringToFront(Self.composerID)
        }

        // Remove cards for closed threads/composers.
        var activeIDs = Set(threads.map(\.thread.id))
        if composer != nil { activeIDs.insert(Self.composerID) }
        for (id, card) in cards where !activeIDs.contains(id) {
            card.removeFromSuperview()
            cards.removeValue(forKey: id)
        }
        if let focusedID, !activeIDs.contains(focusedID) { self.focusedID = nil }
        if let hoveredID, !activeIDs.contains(hoveredID) { self.hoveredID = nil }

        recomputePlacements(scrollY: scrollY, tableView: tableView, updateContent: true)
    }

    /// Fast path called on every scroll frame: repositions cards and redraws connectors without diffing SwiftUI views.
    func updateScroll(scrollY: CGFloat, tableView: NSTableView) {
        guard !isHidden, !floatingThreads.isEmpty || floatingComposer != nil else { return }
        lastScrollY = scrollY
        recomputePlacements(scrollY: scrollY, tableView: tableView, updateContent: false)
    }

    private func anchorY(for rowIndex: Int?, tableView: NSTableView) -> Double? {
        guard let rowIndex, rowToItem.indices.contains(rowIndex) else { return nil }
        let item = rowToItem[rowIndex]
        guard item >= 0, item < tableView.numberOfRows else { return nil }
        let rect = tableView.rect(ofRow: item)
        return Double(rect.minY + min(Theme.lineHeight, rect.height) / 2)
    }

    private func recomputePlacements(scrollY: CGFloat, tableView: NSTableView, updateContent: Bool) {
        let width = Double(bounds.width)
        guard width > 0 else { return }

        var inputs: [FloatingWindowInput] = []
        inputs.reserveCapacity(floatingThreads.count + (floatingComposer == nil ? 0 : 1))
        for entry in floatingThreads {
            let id = entry.thread.id
            inputs.append(
                FloatingWindowInput(
                    id: id,
                    anchorY: anchorY(for: entry.rowIndex, tableView: tableView),
                    side: entry.side,
                    height: Double(measuredHeights[id] ?? Self.defaultThreadHeight),
                    dragOffset: dragOffsets[id]))
        }
        if let composer = floatingComposer {
            let anchorRow: Int?
            let side: DiffSide
            switch composer {
            case .file:
                anchorRow = nil
                side = .right
            case .line(let anchor):
                anchorRow = anchor.rowIndex
                side = anchor.side
            }
            inputs.append(
                FloatingWindowInput(
                    id: Self.composerID,
                    anchorY: anchorY(for: anchorRow, tableView: tableView),
                    side: side,
                    height: Double(measuredHeights[Self.composerID] ?? Self.defaultComposerHeight),
                    dragOffset: dragOffsets[Self.composerID]))
        }

        let splitX = Double((bounds.width * splitRatio).rounded(.down))
        let gutter = Double(Theme.gutterWidth(mode))
        placements = layoutFloatingWindows(
            inputs: inputs, viewportWidth: width, mode: mode, splitX: splitX, gutterWidth: gutter)

        let byID = Dictionary(uniqueKeysWithValues: placements.map { ($0.id, $0) })
        for entry in floatingThreads {
            guard let placement = byID[entry.thread.id] else { continue }
            positionCard(id: entry.thread.id, placement: placement, scrollY: scrollY, updateContent: updateContent) {
                self.makeThreadView(entry: entry, placement: placement)
            }
        }
        if let composer = floatingComposer, let placement = byID[Self.composerID] {
            positionCard(id: Self.composerID, placement: placement, scrollY: scrollY, updateContent: updateContent) {
                self.makeComposerView(placement: composer, layout: placement)
            }
        }

        applyZOrder()
        let maxBottom = placements.map { CGFloat($0.maxY) + 24 }.max() ?? 0
        reportMaxBottom(maxBottom)
        needsDisplay = true
    }

    private func positionCard(
        id: String,
        placement: FloatingWindowPlacement,
        scrollY: CGFloat,
        updateContent: Bool,
        content: () -> AnyView
    ) {
        let viewY = CGFloat(placement.y) - scrollY
        let cardWidth = CGFloat(placement.width).rounded()
        let cardHeight = CGFloat(placement.height).rounded()
        let frame = NSRect(x: CGFloat(placement.x).rounded(), y: viewY.rounded(), width: cardWidth, height: cardHeight)
        let visible = frame.maxY > -40 && frame.minY < bounds.height + 40

        let card: FloatingCardHostView
        let isNew: Bool
        if let existing = cards[id] {
            card = existing
            isNew = false
        } else {
            card = FloatingCardHostView(id: id)
            card.onMouseDown = { [weak self] id in self?.focus(id) }
            card.onHover = { [weak self] id, inside in self?.setHovered(id, inside: inside) }
            card.onScrollWheel = { [weak self] event in self?.scrollView?.scrollWheel(with: event) }
            addSubview(card)
            cards[id] = card
            isNew = true
        }

        card.isHidden = !visible
        let widthChanged = abs(card.frame.width - frame.width) > 0.5
        if card.frame != frame {
            card.frame = frame
        }
        if isNew || updateContent || widthChanged {
            card.show(content())
        }
    }

    private func refreshCardChrome() {
        let byID = Dictionary(uniqueKeysWithValues: placements.map { ($0.id, $0) })
        for entry in floatingThreads {
            guard let placement = byID[entry.thread.id], let card = cards[entry.thread.id] else { continue }
            card.show(makeThreadView(entry: entry, placement: placement))
        }
        if let composer = floatingComposer, let placement = byID[Self.composerID], let card = cards[Self.composerID] {
            card.show(makeComposerView(placement: composer, layout: placement))
        }
    }

    private func makeChrome(for id: String, placement: FloatingWindowPlacement) -> FloatingChrome {
        let active = (draggingID ?? hoveredID ?? focusedID) == id
        return FloatingChrome(
            active: active,
            onDragStart: { [weak self] in
                guard let self else { return }
                self.draggingID = id
                self.focus(id)
                let current = self.placements.first(where: { $0.id == id })
                let ox = current.map { $0.x - $0.defaultX } ?? 0
                let oy = current.map { $0.y - $0.defaultY } ?? 0
                self.dragOriginOffset = FloatingPoint(x: ox, y: oy)
            },
            onDragDelta: { [weak self] delta in
                guard let self, let origin = self.dragOriginOffset else { return }
                self.dragOffsets[id] = FloatingPoint(
                    x: origin.x + Double(delta.width), y: origin.y + Double(delta.height))
                self.relayoutNow(updateContent: false)
            },
            onDragEnd: { [weak self] in
                guard let self else { return }
                self.draggingID = nil
                self.dragOriginOffset = nil
                self.relayoutNow(updateContent: true)
            },
            onResetPosition: { [weak self] in
                guard let self else { return }
                self.dragOffsets.removeValue(forKey: id)
                self.relayoutNow(updateContent: true)
            }
        )
    }

    private func makeThreadView(entry: FloatingThread, placement: FloatingWindowPlacement) -> AnyView {
        guard let model = coordinator?.model else { return AnyView(EmptyView()) }
        let id = entry.thread.id
        let chrome = makeChrome(for: id, placement: placement)
        return AnyView(
            ThreadCard(thread: entry.thread, model: model, floating: chrome)
                .frame(width: CGFloat(placement.width).rounded())
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { [weak self] height in
                    self?.heightChanged(id: id, height: height)
                }
        )
    }

    private func makeComposerView(placement composer: ComposerPlacement, layout: FloatingWindowPlacement) -> AnyView {
        guard let model = coordinator?.model, let diff else { return AnyView(EmptyView()) }
        let chrome = makeChrome(for: Self.composerID, placement: layout)
        return AnyView(
            NewCommentCard(model: model, placement: composer, diff: diff, floating: chrome)
                .frame(width: CGFloat(layout.width).rounded())
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { [weak self] height in
                    self?.heightChanged(id: Self.composerID, height: height)
                }
        )
    }

    private func heightChanged(id: String, height: CGFloat) {
        let rounded = height.rounded(.up)
        guard rounded > 0, abs((measuredHeights[id] ?? 0) - rounded) > 1 else { return }
        measuredHeights[id] = rounded
        DispatchQueue.main.async { [weak self] in
            self?.relayoutNow(updateContent: false)
        }
    }

    private func relayoutNow(updateContent: Bool) {
        guard let tableView = scrollView?.documentView as? NSTableView else { return }
        recomputePlacements(scrollY: lastScrollY, tableView: tableView, updateContent: updateContent)
    }

    private func setHovered(_ id: String, inside: Bool) {
        let next: String? = inside ? id : (hoveredID == id ? nil : hoveredID)
        guard next != hoveredID else { return }
        hoveredID = next
        refreshCardChrome()
        coordinator?.floatingHighlightChanged()
        needsDisplay = true
    }

    private func bringToFront(_ id: String) {
        if zOrder.last != id {
            zOrder.removeAll { $0 == id }
            zOrder.append(id)
        }
        applyZOrder()
    }

    private func applyZOrder() {
        for id in zOrder {
            if let card = cards[id] {
                addSubview(card, positioned: .above, relativeTo: nil)
            }
        }
        if let draggingID, let card = cards[draggingID] {
            addSubview(card, positioned: .above, relativeTo: nil)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !isHidden, !placements.isEmpty else { return }
        let activeID = draggingID ?? hoveredID ?? focusedID
        let resolvedByID = Dictionary(uniqueKeysWithValues: floatingThreads.map { ($0.thread.id, $0.thread.isResolved) })

        for placement in placements {
            guard let connector = placement.connector else { continue }
            let ax = CGFloat(connector.anchor.x)
            let ay = CGFloat(connector.anchor.y) - lastScrollY
            let tx = CGFloat(connector.target.x)
            let ty = CGFloat(connector.target.y) - lastScrollY
            let c1x = CGFloat(connector.control1.x)
            let c1y = CGFloat(connector.control1.y) - lastScrollY
            let c2x = CGFloat(connector.control2.x)
            let c2y = CGFloat(connector.control2.y) - lastScrollY

            let minY = min(ay, ty) - 6
            let maxY = max(ay, ty) + 6
            guard maxY >= 0 && minY <= bounds.height else { continue }

            let isActive = activeID == placement.id
            let isResolved = resolvedByID[placement.id] ?? false
            let baseColor: NSColor = isResolved ? .tertiaryLabelColor : .controlAccentColor
            let alpha: CGFloat = isActive ? 0.9 : (isResolved ? 0.45 : 0.48)
            let color = baseColor.withAlphaComponent(alpha)

            let path = NSBezierPath()
            path.move(to: NSPoint(x: ax, y: ay))
            path.curve(
                to: NSPoint(x: tx, y: ty),
                controlPoint1: NSPoint(x: c1x, y: c1y),
                controlPoint2: NSPoint(x: c2x, y: c2y))
            path.lineWidth = isActive ? 1.75 : 1.25
            path.lineCapStyle = .round
            color.setStroke()
            path.stroke()

            let radius: CGFloat = isActive ? 3.5 : 3.0
            let dot = NSRect(x: ax - radius, y: ay - radius, width: radius * 2, height: radius * 2)
            color.setFill()
            NSBezierPath(ovalIn: dot).fill()
        }
    }
}

/// Hosts one SwiftUI floating comment card inside `FloatingCommentsOverlayView`, with window-like shadow,
/// hover tracking, focus elevation on click, and pass-through wheel scrolling when the card isn't scrolling.
private final class FloatingCardHostView: NSView {
    let id: String
    var onMouseDown: ((String) -> Void)?
    var onHover: ((String, Bool) -> Void)?
    var onScrollWheel: ((NSEvent) -> Void)?

    private var hosting: NSHostingView<AnyView>?
    private var tracking: NSTrackingArea?

    override var isFlipped: Bool { true }

    init(id: String) {
        self.id = id
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.24)
        shadow.shadowBlurRadius = 16
        shadow.shadowOffset = NSSize(width: 0, height: -4)
        self.shadow = shadow
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(_ view: AnyView) {
        if let hosting {
            hosting.rootView = view
            return
        }
        let hosting = NSHostingView(rootView: view)
        hosting.sizingOptions = []
        hosting.frame = bounds
        hosting.autoresizingMask = [.width, .height]
        addSubview(hosting)
        self.hosting = hosting
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        window?.invalidateCursorRects(for: self)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        let titleHeight = min(26, bounds.height)
        if titleHeight > 0 {
            addCursorRect(NSRect(x: 0, y: 0, width: bounds.width, height: titleHeight), cursor: .openHand)
        }
        if bounds.height > titleHeight {
            addCursorRect(
                NSRect(x: 0, y: titleHeight, width: bounds.width, height: bounds.height - titleHeight),
                cursor: .arrow)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        onHover?(id, true)
    }

    override func mouseExited(with event: NSEvent) {
        onHover?(id, false)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit
    }

    override func mouseDown(with event: NSEvent) {
        onMouseDown?(id)
        super.mouseDown(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        // If there is no scrollable inner scroll view at this point (e.g. a compact comment), let the diff scroll.
        if !hasScrollableDescendant(at: convert(event.locationInWindow, from: nil)) {
            onScrollWheel?(event)
            return
        }
        super.scrollWheel(with: event)
    }

    private func hasScrollableDescendant(at point: NSPoint) -> Bool {
        func search(_ view: NSView) -> Bool {
            if let scroll = view as? NSScrollView, let doc = scroll.documentView {
                let local = scroll.convert(point, from: self)
                if scroll.bounds.contains(local), doc.frame.height > scroll.contentView.bounds.height + 1 {
                    return true
                }
            }
            for sub in view.subviews where !sub.isHidden {
                if search(sub) { return true }
            }
            return false
        }
        return search(self)
    }
}
