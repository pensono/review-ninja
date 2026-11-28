import AppKit
import ReviewCore

/// Floating bar at the top of the diff view showing enclosing type/function signatures
/// as the user scrolls through their bodies. Drawn directly to match `CodeRowView` pixel-for-pixel.
final class StickyHeaderView: NSView {
    private enum Numbers { case both, old, new }

    private struct HoverTarget: Equatable {
        /// Nil in unified mode; `.left` or `.right` in split mode.
        var half: DiffSide?
        var slotIndex: Int
    }

    /// Extra space below the bottom separator used to draw a subtle drop shadow.
    static let shadowHeight: CGFloat = 6

    weak var coordinator: DiffCoordinator?
    weak var scrollView: NSScrollView?
    var onSelectRow: ((Int, Int) -> Void)?

    private var mode: ViewMode = .unified
    private var unified: StickyHeaderState = .empty
    private var splitLeft: StickyHeaderState = .empty
    private var splitRight: StickyHeaderState = .empty
    private(set) var contentHeight: CGFloat = 0

    private var hovered: HoverTarget?
    private var tracking: NSTrackingArea?

    override var isFlipped: Bool { true }

    var totalHeight: CGFloat {
        contentHeight > 0 ? contentHeight + Self.shadowHeight : 0
    }

    @discardableResult
    func update(
        mode: ViewMode,
        unified: StickyHeaderState,
        splitLeft: StickyHeaderState,
        splitRight: StickyHeaderState
    ) -> Bool {
        let nextHeight = Self.computeHeight(mode: mode, unified: unified, splitLeft: splitLeft, splitRight: splitRight)
        let changed =
            self.mode != mode
            || self.unified != unified
            || self.splitLeft != splitLeft
            || self.splitRight != splitRight
            || self.contentHeight != nextHeight
        let heightChanged = self.contentHeight != nextHeight
        self.mode = mode
        self.unified = unified
        self.splitLeft = splitLeft
        self.splitRight = splitRight
        self.contentHeight = nextHeight
        isHidden = nextHeight <= 0
        if nextHeight <= 0 { hovered = nil }
        if changed {
            needsDisplay = true
            window?.invalidateCursorRects(for: self)
        }
        return heightChanged
    }

    private static func stackHeight(_ state: StickyHeaderState) -> CGFloat {
        guard !state.scopes.isEmpty else { return 0 }
        return max(0, (CGFloat(state.scopes.count) * Theme.lineHeight + CGFloat(state.lastLineOffset)).rounded())
    }

    private static func computeHeight(
        mode: ViewMode,
        unified: StickyHeaderState,
        splitLeft: StickyHeaderState,
        splitRight: StickyHeaderState
    ) -> CGFloat {
        switch mode {
        case .unified:
            stackHeight(unified)
        case .split:
            max(stackHeight(splitLeft), stackHeight(splitRight))
        }
    }

    // MARK: Drawing

    private static let textHeight: CGFloat = {
        let font = Theme.codeFont
        return (font.ascender - font.descender + font.leading).rounded(.up)
    }()

    private static let numberAttributes: [NSAttributedString.Key: Any] = [
        .font: Theme.numberFont, .foregroundColor: Theme.lineNumber,
    ]

    override func draw(_ dirtyRect: NSRect) {
        guard contentHeight > 0, let coordinator else { return }
        let contentRect = NSRect(x: 0, y: 0, width: bounds.width, height: contentHeight)

        NSGraphicsContext.saveGraphicsState()
        contentRect.clip()
        Theme.background.setFill()
        contentRect.fill()

        switch mode {
        case .unified:
            drawStack(unified, in: contentRect, half: nil, numbers: .both, coordinator: coordinator)
        case .split:
            let split = coordinator.splitX(bounds.width)
            let leftRect = NSRect(x: 0, y: 0, width: split, height: contentHeight)
            let rightRect = NSRect(x: split, y: 0, width: bounds.width - split, height: contentHeight)
            drawStack(splitLeft, in: leftRect, half: .left, numbers: .old, coordinator: coordinator)
            drawStack(splitRight, in: rightRect, half: .right, numbers: .new, coordinator: coordinator)
            Theme.separator.setFill()
            NSRect(x: split, y: 0, width: 1, height: contentHeight).fill()
        }

        Theme.separator.setFill()
        NSRect(x: 0, y: contentHeight - 1, width: bounds.width, height: 1).fill()
        NSGraphicsContext.restoreGraphicsState()

        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let shadowRect = NSRect(x: 0, y: contentHeight, width: bounds.width, height: Self.shadowHeight)
        if let gradient = NSGradient(
            starting: NSColor.black.withAlphaComponent(isDark ? 0.28 : 0.08),
            ending: NSColor.black.withAlphaComponent(0)
        ) {
            gradient.draw(in: shadowRect, angle: 90)
        }
    }

    private func drawStack(
        _ state: StickyHeaderState,
        in rect: NSRect,
        half: DiffSide?,
        numbers: Numbers,
        coordinator: DiffCoordinator
    ) {
        guard !state.scopes.isEmpty else { return }
        let clipHeight = min(rect.height, Self.stackHeight(state))
        guard clipHeight > 0 else { return }

        NSGraphicsContext.saveGraphicsState()
        NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: clipHeight).clip()

        // Draw innermost to outermost so a pushing-up inner signature slides cleanly behind its parent.
        for slotIndex in state.scopes.indices.reversed() {
            let scope = state.scopes[slotIndex]
            guard let row = coordinator.diffRow(at: scope.headerRow) else { continue }
            let isLast = slotIndex == state.scopes.count - 1
            let y = CGFloat(slotIndex) * Theme.lineHeight + (isLast ? CGFloat(state.lastLineOffset) : 0)
            let rowRect = NSRect(x: rect.minX, y: y, width: rect.width, height: Theme.lineHeight)
            let isHovered = hovered == HoverTarget(half: half, slotIndex: slotIndex)
            drawRow(row, rowIndex: scope.headerRow, in: rowRect, numbers: numbers, hovered: isHovered, coordinator: coordinator)
        }

        NSGraphicsContext.restoreGraphicsState()
    }

    private func drawRow(
        _ row: DiffRow,
        rowIndex: Int,
        in rect: NSRect,
        numbers: Numbers,
        hovered: Bool,
        coordinator: DiffCoordinator
    ) {
        let (background, gutter): (NSColor, NSColor) =
            switch row.kind {
            case .add: (Theme.addBackground, Theme.addGutter)
            case .del: (Theme.delBackground, Theme.delGutter)
            case .context: (Theme.background, Theme.background)
            }

        background.setFill()
        rect.fill()

        let numbersWidth = numbers == .both ? Theme.numberWidth * 2 : Theme.numberWidth
        gutter.setFill()
        NSRect(x: rect.minX, y: rect.minY, width: numbersWidth, height: rect.height).fill()

        if hovered {
            NSColor.labelColor.withAlphaComponent(0.05).setFill()
            rect.fill()
        }

        var x = rect.minX
        if numbers != .new {
            drawNumber(row.oldLine, x: x, y: rect.minY)
            x += Theme.numberWidth
        }
        if numbers != .old {
            drawNumber(row.newLine, x: x, y: rect.minY)
            x += Theme.numberWidth
        }

        if row.kind != .context {
            let mark = NSAttributedString(
                string: row.kind == .add ? "+" : "−",
                attributes: [
                    .font: Theme.codeFont,
                    .foregroundColor: row.kind == .add ? Theme.addText : Theme.delText,
                ])
            let size = mark.size()
            mark.draw(
                at: NSPoint(
                    x: x + (Theme.markWidth - size.width) / 2,
                    y: rect.minY + (Theme.lineHeight - size.height) / 2))
        }
        x += Theme.markWidth

        let codeRect = NSRect(x: x, y: rect.minY, width: max(0, rect.maxX - x), height: rect.height)
        NSGraphicsContext.saveGraphicsState()
        codeRect.clip()
        let text = coordinator.text(for: rowIndex)
        let hOffset = coordinator.stickyScrollWithEditor ? coordinator.hOffset : 0
        let originX = x + Theme.codePadding - hOffset
        let textY = rect.minY + (Theme.lineHeight - Self.textHeight) / 2
        text.draw(at: NSPoint(x: originX, y: textY))
        NSGraphicsContext.restoreGraphicsState()
    }

    private func drawNumber(_ number: Int?, x: CGFloat, y: CGFloat) {
        guard let number else { return }
        let text = NSAttributedString(string: String(number), attributes: Self.numberAttributes)
        let size = text.size()
        text.draw(at: NSPoint(x: x + Theme.numberWidth - 8 - size.width, y: y + (Theme.lineHeight - size.height) / 2))
    }

    // MARK: Hit testing and mouse

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard contentHeight > 0, let superview else { return nil }
        let local = convert(point, from: superview)
        guard local.x >= 0, local.x < bounds.width, local.y >= 0, local.y < contentHeight else {
            return nil
        }
        return self
    }

    private func target(at point: NSPoint) -> (hover: HoverTarget, row: Int)? {
        guard point.y >= 0, point.y < contentHeight else { return nil }
        let half: DiffSide?
        let state: StickyHeaderState
        switch mode {
        case .unified:
            half = nil
            state = unified
        case .split:
            let split = coordinator?.splitX(bounds.width) ?? (bounds.width / 2).rounded(.down)
            if point.x < split {
                half = .left
                state = splitLeft
            } else {
                half = .right
                state = splitRight
            }
        }
        let stackH = Self.stackHeight(state)
        guard point.y < stackH, !state.scopes.isEmpty else { return nil }
        let slot = min(state.scopes.count - 1, max(0, Int(point.y / Theme.lineHeight)))
        return (HoverTarget(half: half, slotIndex: slot), state.scopes[slot].headerRow)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func resetCursorRects() {
        guard contentHeight > 0 else { return }
        addCursorRect(NSRect(x: 0, y: 0, width: bounds.width, height: contentHeight), cursor: .pointingHand)
    }

    override func mouseEntered(with event: NSEvent) {
        updateHover(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        updateHover(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        if hovered != nil {
            hovered = nil
            needsDisplay = true
        }
    }

    private func updateHover(at point: NSPoint) {
        let next = target(at: point)?.hover
        if next != hovered {
            hovered = next
            needsDisplay = true
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let hit = target(at: point) else { return }
        onSelectRow?(hit.row, hit.hover.slotIndex)
    }

    override func scrollWheel(with event: NSEvent) {
        scrollView?.scrollWheel(with: event)
    }
}
