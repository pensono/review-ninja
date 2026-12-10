import AppKit
import ReviewCore

/// One visual line of the diff: a single line in unified view, or the old and
/// new line side by side in split view. Drawn directly, because a file can
/// have tens of thousands of these.
final class CodeRowView: NSView {
    private enum Numbers { case both, old, new }
    private enum Zone { case number, mark, code }

    private struct Hit {
        var cell: DiffCell
        var side: DiffSide
        var zone: Zone
    }

    private weak var coordinator: DiffCoordinator?
    private var item: DisplayItem?
    private var itemIndex = 0
    /// The diff this row view was configured for; guards against AppKit drawing stale row views
    /// between `reloadData()` and the next layout pass when the table is reused across files.
    private var diffID = -1
    /// Where the pointer is, for showing the add-comment button.
    private var hover: NSPoint?
    private var tracking: NSTrackingArea?

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    private var isCurrent: Bool {
        guard let coordinator, item != nil else { return false }
        return coordinator.currentDiffID == diffID
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        item = nil
        diffID = -1
        hover = nil
        lineElements = nil
    }

    func invalidateForDiffChange() {
        item = nil
        diffID = -1
        hover = nil
        lineElements = nil
    }

    func configure(item: DisplayItem, index: Int, diffID: Int, coordinator: DiffCoordinator) {
        self.item = item
        self.itemIndex = index
        self.diffID = diffID
        self.coordinator = coordinator
        hover = nil
        lineElements = nil
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
        updateThreadTips()
    }

    // MARK: Collapsed & floating conversations

    private struct ThreadMark {
        var rect: NSRect
        var threads: [ReviewThread]
        var allOpenFloating: Bool
    }

    /// The conversations the row marks in its gutter, and where. In split view each
    /// half marks those on its own side.
    private var threadMarks: [ThreadMark] {
        guard isCurrent, let coordinator, let item else { return [] }
        let markRect = { (rect: NSRect) in NSRect(x: rect.minX + 2, y: 0, width: 12, height: Theme.lineHeight) }
        var marks: [ThreadMark] = []
        switch item {
        case .line(let cell):
            let collapsed = coordinator.collapsedThreads(cell.index)
            let open = coordinator.openRowThreads(cell.index)
            if !collapsed.isEmpty || !open.isEmpty {
                marks.append(
                    ThreadMark(
                        rect: markRect(bounds), threads: open + collapsed,
                        allOpenFloating: !open.isEmpty && collapsed.isEmpty))
            }
        case .pair(let left, let right):
            let halves = halves
            for (cell, side, rect) in [(left, DiffSide.left, halves.left), (right, .right, halves.right)] {
                guard let cell else { continue }
                let collapsed = coordinator.collapsedThreads(cell.index).filter { $0.side == side }
                let open = coordinator.openRowThreads(cell.index).filter { $0.side == side }
                if !collapsed.isEmpty || !open.isEmpty {
                    marks.append(
                        ThreadMark(
                            rect: markRect(rect), threads: open + collapsed,
                            allOpenFloating: !open.isEmpty && collapsed.isEmpty))
                }
            }
        default:
            break
        }
        return marks
    }

    private static func conversations(_ threads: [ReviewThread]) -> String {
        let resolved = threads.filter(\.isResolved).count
        let count = threads.count == 1 ? "1 conversation" : "\(threads.count) conversations"
        if resolved == 0 { return count }
        if resolved == threads.count { return threads.count == 1 ? "1 resolved conversation" : "\(count), resolved" }
        return "\(count), \(resolved) resolved"
    }

    private func updateThreadTips() {
        removeAllToolTips()
        for mark in threadMarks {
            let action = mark.allOpenFloating ? "Click to hide." : "Click to show."
            addToolTip(mark.rect, owner: "\(Self.conversations(mark.threads)). \(action)" as NSString, userData: nil)
        }
    }

    private static func threadIcon(_ name: String, _ color: NSColor) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(
                NSImage.SymbolConfiguration(pointSize: 9.5, weight: .medium)
                    .applying(NSImage.SymbolConfiguration(hierarchicalColor: color)))
    }

    private static let resolvedIcons = (
        rest: threadIcon("checkmark.bubble", .tertiaryLabelColor),
        hovered: threadIcon("checkmark.bubble", .secondaryLabelColor)
    )
    private static let openIcons = (
        rest: threadIcon("text.bubble", .controlAccentColor),
        hovered: threadIcon("text.bubble", .controlAccentColor.blended(withFraction: 0.3, of: .labelColor) ?? .labelColor)
    )

    private func drawThreadMarks() {
        for mark in threadMarks {
            let hovered = hover.map(mark.rect.contains) ?? false
            if mark.allOpenFloating {
                NSColor.controlAccentColor.withAlphaComponent(hovered ? 0.24 : 0.14).setFill()
                let pill = NSRect(x: mark.rect.minX - 1, y: 2, width: mark.rect.width + 2, height: Theme.lineHeight - 4)
                NSBezierPath(roundedRect: pill, xRadius: 3.5, yRadius: 3.5).fill()
            }
            let icons = mark.threads.allSatisfy(\.isResolved) ? Self.resolvedIcons : Self.openIcons
            guard let icon = hovered ? icons.hovered : icons.rest else { continue }
            let size = icon.size
            icon.draw(
                in: NSRect(
                    x: mark.rect.midX - size.width / 2, y: mark.rect.midY - size.height / 2, width: size.width,
                    height: size.height))
        }
    }

    // MARK: Accessibility

    /// The lines are drawn, not built from views, so assistive apps are told
    /// about each one here: what kind of line it is, its number, and its text.
    private var lineElements: [NSAccessibilityElement]?
    /// The split the elements' frames were laid out for.
    private var elementsSplit: CGFloat?

    override func isAccessibilityElement() -> Bool { false }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        // The elements carry frames, which a new width makes stale.
        lineElements = nil
        updateThreadTips()
    }

    override func accessibilityChildren() -> [Any]? {
        guard isCurrent else { return [] }
        let split = coordinator?.splitRatio
        if let lineElements, split == elementsSplit { return lineElements }
        elementsSplit = split
        var elements: [NSAccessibilityElement] = []
        switch item {
        case .line(let cell):
            elements.append(lineElement(cell, number: cell.row.newLine ?? cell.row.oldLine, frame: bounds))
        case .pair(let left, let right):
            let halves = halves
            if let left { elements.append(lineElement(left, number: left.row.oldLine, frame: halves.left)) }
            if let right { elements.append(lineElement(right, number: right.row.newLine, frame: halves.right)) }
        default:
            break
        }
        lineElements = elements
        return elements
    }

    private func lineElement(_ cell: DiffCell, number: Int?, frame: NSRect) -> NSAccessibilityElement {
        let row = cell.row
        var label =
            switch row.kind {
            case .add: "Added line"
            case .del: "Removed line"
            case .context: "Line"
            }
        if let number { label += " \(number)" }
        if row.noEol { label += ", no newline at end of file" }
        if let threads = coordinator?.collapsedThreads(cell.index), !threads.isEmpty {
            label += ", \(Self.conversations(threads))"
        }

        let element = NSAccessibilityElement()
        element.setAccessibilityRole(.staticText)
        element.setAccessibilityLabel(label)
        element.setAccessibilityValue(row.text)
        element.setAccessibilityParent(self)
        element.setAccessibilityFrameInParentSpace(frame)
        return element
    }

    // MARK: Geometry

    /// The two halves of a split row. Unified rows use only the first.
    private var halves: (left: NSRect, right: NSRect) {
        let half = coordinator?.splitX(bounds.width) ?? (bounds.width / 2).rounded(.down)
        return (
            NSRect(x: 0, y: 0, width: half, height: bounds.height),
            NSRect(x: half, y: 0, width: bounds.width - half, height: bounds.height)
        )
    }

    /// The cell under a point, if it is one that can be selected and commented on.
    private func hit(at point: NSPoint) -> Hit? {
        guard isCurrent, let item else { return nil }
        let cell: DiffCell
        let side: DiffSide
        let origin: CGFloat
        let numbers: CGFloat

        switch item {
        case .line(let line):
            cell = line
            side = line.row.kind == .del ? .left : .right
            origin = 0
            numbers = Theme.numberWidth * 2
        case .pair(let left, let right):
            let halves = halves
            if point.x < halves.right.minX {
                // An unchanged line appears on both sides but is one line of the
                // new file, so only its right half takes comments.
                guard let left, left.index != right?.index else { return nil }
                cell = left
                side = .left
                origin = 0
            } else {
                guard let right else { return nil }
                cell = right
                side = .right
                origin = halves.right.minX
            }
            numbers = Theme.numberWidth
        default:
            return nil
        }
        guard coordinator?.model.isCommentable(cell.row, side: side) == true else { return nil }

        let x = point.x - origin
        let zone: Zone = x < numbers ? .number : x < numbers + Theme.markWidth ? .mark : .code
        return Hit(cell: cell, side: side, zone: zone)
    }

    /// Where the code is: right of the line numbers and marks, on each side that has a line.
    private var codeRects: [NSRect] {
        switch item {
        case .line:
            let gutter = Theme.gutterWidth(.unified)
            return [NSRect(x: gutter, y: 0, width: max(0, bounds.width - gutter), height: bounds.height)]
        case .pair(let left, let right):
            let gutter = Theme.gutterWidth(.split)
            let halves = halves
            var rects: [NSRect] = []
            for (cell, half) in [(left, halves.left), (right, halves.right)] where cell != nil {
                rects.append(NSRect(x: half.minX + gutter, y: 0, width: max(0, half.width - gutter), height: half.height))
            }
            return rects
        default:
            return []
        }
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard isCurrent, let coordinator, let item else {
            Theme.background.setFill()
            dirtyRect.fill()
            return
        }
        let hovered = hover.flatMap(hit)

        switch item {
        case .line(let cell):
            let side: DiffSide = cell.row.kind == .del ? .left : .right
            draw(
                cell, in: bounds, half: nil, numbers: .both, side: side, interactive: true, hovered: hovered,
                coordinator)
        case .pair(let left, let right):
            let halves = halves
            if let left {
                let isContext = left.index == right?.index
                draw(
                    left, in: halves.left, half: .left, numbers: .old, side: .left, interactive: !isContext,
                    hovered: hovered, coordinator)
            } else {
                drawEmpty(halves.left)
            }
            if let right {
                draw(
                    right, in: halves.right, half: .right, numbers: .new, side: .right, interactive: true,
                    hovered: hovered, coordinator)
            } else {
                drawEmpty(halves.right)
            }
            Theme.separator.setFill()
            NSRect(x: halves.right.minX, y: 0, width: 1, height: bounds.height).fill()
        default:
            break
        }

        drawThreadMarks()
        if coordinator.activeItem == itemIndex {
            NSColor.controlAccentColor.setFill()
            NSRect(x: 0, y: 0, width: 3, height: bounds.height).fill()
        }
    }

    private func drawEmpty(_ rect: NSRect) {
        Theme.emptyBackground.setFill()
        rect.fill()
    }

    /// Draws one cell. Its number and mark go beside the first line, when the code wraps onto more.
    private func draw(
        _ cell: DiffCell, in rect: NSRect, half: DiffSide?, numbers: Numbers, side: DiffSide, interactive: Bool,
        hovered: Hit?, _ coordinator: DiffCoordinator
    ) {
        let row = cell.row
        let selected = interactive && coordinator.isSelected(cell.index, side: side)
        let floatingHighlighted = !selected && coordinator.isFloatingHighlighted(cell.index, side: side)

        let background: NSColor
        let gutter: NSColor
        if selected {
            (background, gutter) = (Theme.selectedBackground, Theme.selectedGutter)
        } else {
            switch row.kind {
            case .add: (background, gutter) = (Theme.addBackground, Theme.addGutter)
            case .del: (background, gutter) = (Theme.delBackground, Theme.delGutter)
            case .context: (background, gutter) = (Theme.background, Theme.background)
            }
        }
        background.setFill()
        rect.fill()

        let numbersWidth = numbers == .both ? Theme.numberWidth * 2 : Theme.numberWidth
        gutter.setFill()
        NSRect(x: rect.minX, y: 0, width: numbersWidth, height: rect.height).fill()

        if floatingHighlighted {
            NSColor.controlAccentColor.withAlphaComponent(0.10).setFill()
            rect.fill()
            NSColor.controlAccentColor.setFill()
            NSRect(x: rect.minX, y: 0, width: 2, height: rect.height).fill()
        }

        var x = rect.minX
        if numbers != .new {
            drawNumber(row.oldLine, x: x)
            x += Theme.numberWidth
        }
        if numbers != .old {
            drawNumber(row.newLine, x: x)
            x += Theme.numberWidth
        }

        let markRect = NSRect(x: x, y: 0, width: Theme.markWidth, height: Theme.lineHeight)
        let isHovered = hovered.map { $0.cell.index == cell.index && $0.side == side } ?? false
        if isHovered && interactive {
            drawAddButton(in: markRect)
        } else if row.kind != .context {
            let mark = NSAttributedString(
                string: row.kind == .add ? "+" : "−",
                attributes: [.font: Theme.codeFont, .foregroundColor: row.kind == .add ? Theme.addText : Theme.delText])
            let size = mark.size()
            mark.draw(at: NSPoint(x: markRect.midX - size.width / 2, y: (Theme.lineHeight - size.height) / 2))
        }
        x += Theme.markWidth

        let codeRect = NSRect(x: x, y: 0, width: rect.maxX - x, height: rect.height)
        NSGraphicsContext.saveGraphicsState()
        codeRect.clip()
        let text = coordinator.text(for: cell.index)
        let lines = coordinator.visualLines(cell.index, in: half)
        let originX = x + Theme.codePadding - coordinator.hOffset
        let textY = (Theme.lineHeight - Self.textHeight) / 2
        drawMarks(cell.index, lines: lines, side: side, x: originX, coordinator)
        if lines.count == 1 {
            text.draw(at: NSPoint(x: originX, y: textY))
        } else {
            for (number, line) in lines.enumerated() {
                let range = NSRange(location: line.range.lowerBound, length: line.range.count)
                let part = text.attributedSubstring(from: range)
                part.draw(at: NSPoint(x: originX, y: CGFloat(number) * Theme.lineHeight + textY))
            }
        }
        if let cmdHover = coordinator.cmdHover, cmdHover.row == cell.index, cmdHover.side == side {
            drawCmdUnderline(cmdHover.token.range, lines: lines, x: originX, textY: textY)
        }
        if row.noEol, let last = lines.last {
            let note = NSAttributedString(
                string: "No newline at end of file",
                attributes: [.font: NSFont.systemFont(ofSize: 10.5), .foregroundColor: NSColor.tertiaryLabelColor])
            let end = originX + CGFloat(CTLineGetTypographicBounds(last.line, nil, nil, nil))
            let top = CGFloat(lines.count - 1) * Theme.lineHeight
            note.draw(at: NSPoint(x: end + 12, y: top + (Theme.lineHeight - note.size().height) / 2))
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    /// Draws an accent underline beneath a Command-hovered identifier.
    private func drawCmdUnderline(
        _ range: Range<Int>, lines: [DiffCoordinator.VisualLine], x originX: CGFloat, textY: CGFloat
    ) {
        let underlineY = textY + Theme.codeFont.ascender + 1.5
        NSColor.controlAccentColor.setFill()
        for (number, line) in lines.enumerated() {
            let lower = max(range.lowerBound, line.range.lowerBound)
            let upper = min(range.upperBound, line.range.upperBound)
            guard lower < upper else { continue }
            let start = originX + CTLineGetOffsetForStringIndex(line.line, lower, nil)
            let end = originX + CTLineGetOffsetForStringIndex(line.line, upper, nil)
            let top = CGFloat(number) * Theme.lineHeight + underlineY
            NSRect(x: start, y: top, width: max(1, end - start), height: 1).fill()
        }
    }

    /// The selected text, other places it appears, and find matches, behind the code.
    private func drawMarks(
        _ row: Int, lines: [DiffCoordinator.VisualLine], side: DiffSide, x originX: CGFloat,
        _ coordinator: DiffCoordinator
    ) {
        let selected = coordinator.selectedRange(row: row, side: side)
        let same = coordinator.sameText[row] ?? []
        let find = coordinator.findHighlights
        let matches = find?.byRow[row] ?? []
        let defHighlight = coordinator.definitionHighlightRange(row: row, side: side)
        guard selected != nil || !same.isEmpty || !matches.isEmpty || defHighlight != nil else { return }
        for (number, line) in lines.enumerated() {
            let top = CGFloat(number) * Theme.lineHeight
            let x = { (offset: Int) in originX + CTLineGetOffsetForStringIndex(line.line, offset, nil) }
            let isLast = number == lines.count - 1
            if let defHighlight {
                let lower = max(defHighlight.lowerBound, line.range.lowerBound)
                let upper = min(defHighlight.upperBound, line.range.upperBound)
                if lower < upper {
                    let start = x(lower)
                    let box = NSRect(x: start - 1, y: top + 1, width: max(4, x(upper) - start + 2), height: Theme.lineHeight - 2)
                    let path = NSBezierPath(roundedRect: box, xRadius: 3, yRadius: 3)
                    NSColor.controlAccentColor.withAlphaComponent(0.22).setFill()
                    path.fill()
                    NSColor.controlAccentColor.withAlphaComponent(0.55).setStroke()
                    path.lineWidth = 1
                    path.stroke()
                }
            }
            Theme.sameText.setFill()
            for range in same {
                let lower = max(range.lowerBound, line.range.lowerBound)
                let upper = min(range.upperBound, line.range.upperBound)
                guard lower < upper else { continue }
                NSRect(x: x(lower), y: top, width: x(upper) - x(lower), height: Theme.lineHeight).fill()
            }
            if let selected {
                let lower = max(selected.range.lowerBound, line.range.lowerBound)
                let upper = min(selected.range.upperBound, line.range.upperBound)
                // A selection running on to the next line includes this line's end, shown as a sliver.
                let continues = isLast && selected.continues
                if lower < upper || (continues && lower <= upper) {
                    let start = x(lower)
                    let end = x(upper) + (continues ? Theme.charWidth / 2 : 0)
                    let color =
                        coordinator.isFocused
                        ? NSColor.selectedTextBackgroundColor : NSColor.unemphasizedSelectedTextBackgroundColor
                    color.setFill()
                    NSRect(x: start, y: top, width: end - start, height: Theme.lineHeight).fill()
                }
            }
            for range in matches {
                let lower = max(range.lowerBound, line.range.lowerBound)
                let upper = min(range.upperBound, line.range.upperBound)
                guard lower < upper else { continue }
                let start = x(lower)
                let box = NSRect(x: start, y: top + 1, width: max(2, x(upper) - start), height: Theme.lineHeight - 2)
                let path = NSBezierPath(roundedRect: box, xRadius: 2, yRadius: 2)
                if let find, let current = find.current, current.line == row, current.range == range {
                    Theme.findCurrent.setFill()
                    path.fill()
                    Theme.findCurrentBorder.setStroke()
                    let ring = NSBezierPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), xRadius: 2, yRadius: 2)
                    ring.lineWidth = 1
                    ring.stroke()
                } else {
                    Theme.findMatch.setFill()
                    path.fill()
                }
            }
        }
    }

    private static let textHeight: CGFloat = {
        let font = Theme.codeFont
        return (font.ascender - font.descender + font.leading).rounded(.up)
    }()

    private static let numberAttributes: [NSAttributedString.Key: Any] = [
        .font: Theme.numberFont, .foregroundColor: Theme.lineNumber,
    ]

    private func drawNumber(_ number: Int?, x: CGFloat) {
        guard let number else { return }
        let text = NSAttributedString(string: String(number), attributes: Self.numberAttributes)
        let size = text.size()
        text.draw(at: NSPoint(x: x + Theme.numberWidth - 8 - size.width, y: (Theme.lineHeight - size.height) / 2))
    }

    private func drawAddButton(in rect: NSRect) {
        let button = NSRect(x: rect.midX - 8, y: rect.midY - 8, width: 16, height: 16)
        NSColor.controlAccentColor.setFill()
        NSBezierPath(roundedRect: button, xRadius: 4, yRadius: 4).fill()
        let plus = NSBezierPath()
        plus.move(to: NSPoint(x: button.midX - 4, y: button.midY))
        plus.line(to: NSPoint(x: button.midX + 4, y: button.midY))
        plus.move(to: NSPoint(x: button.midX, y: button.midY - 4))
        plus.line(to: NSPoint(x: button.midX, y: button.midY + 4))
        plus.lineWidth = 1.5
        plus.lineCapStyle = .round
        NSColor.white.setStroke()
        plus.stroke()
    }

    // MARK: Mouse

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self)
        addTrackingArea(area)
        tracking = area
    }

    private func setHover(_ point: NSPoint?) {
        // Only the cell under the pointer matters, so redraw only when that changes.
        let before = hover.flatMap(hit)
        let after = point.flatMap(hit)
        let marks = threadMarks.map(\.rect)
        let markBefore = hover.flatMap { point in marks.firstIndex { $0.contains(point) } }
        let markAfter = point.flatMap { point in marks.firstIndex { $0.contains(point) } }
        hover = point
        if before?.cell.index != after?.cell.index || before?.side != after?.side || markBefore != markAfter {
            needsDisplay = true
        }
    }

    /// Scrolling moves rows under a still pointer without sending them mouse
    /// events, so the table asks the rows on screen to check where it is.
    func refreshHover() {
        guard isCurrent, let window, window.isKeyWindow else { return setHover(nil) }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        setHover(bounds.contains(point) ? point : nil)
    }

    override func mouseEntered(with event: NSEvent) {
        setHover(convert(event.locationInWindow, from: nil))
        coordinator?.updateCmdHover(windowPoint: event.locationInWindow)
    }

    override func mouseMoved(with event: NSEvent) {
        setHover(convert(event.locationInWindow, from: nil))
        coordinator?.updateCmdHover(windowPoint: event.locationInWindow)
    }

    override func mouseExited(with event: NSEvent) {
        setHover(nil)
        coordinator?.refreshCmdHover()
    }

    override func resetCursorRects() {
        let isCmdHovered: Bool =
            if let cmdHover = coordinator?.cmdHover {
                switch item {
                case .line(let cell): cell.index == cmdHover.row
                case .pair(let left, let right): left?.index == cmdHover.row || right?.index == cmdHover.row
                default: false
                }
            } else {
                false
            }
        for rect in codeRects { addCursorRect(rect, cursor: isCmdHovered ? .pointingHand : .iBeam) }
        for mark in threadMarks { addCursorRect(mark.rect, cursor: .pointingHand) }
    }

    /// Whether the mouse went down on code and is selecting text.
    private var selectingText = false
    /// Whether the mouse went down on a line number or comment button and is selecting lines.
    private var draggingLines = false

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let coordinator else {
            super.mouseDown(with: event)
            return
        }
        if let mark = threadMarks.first(where: { $0.rect.contains(point) }) {
            coordinator.toggleThreads(mark.threads, allOpenFloating: mark.allOpenFloating)
            return
        }
        if let hit = hit(at: point), hit.zone != .code {
            if hit.zone == .number {
                coordinator.select(hit.cell.index, side: hit.side, extend: event.modifierFlags.contains(.shift))
            }
            draggingLines = true
            coordinator.beginLineDrag(hit.cell.index, side: hit.side, comment: hit.zone == .mark)
            return
        }
        guard codeRects.contains(where: { $0.contains(point) }) else {
            super.mouseDown(with: event)
            return
        }
        if event.modifierFlags.contains(.command), event.clickCount == 1, coordinator.cmdClick(event) {
            return
        }
        selectingText = true
        coordinator.beginTextSelection(event)
    }

    override func mouseDragged(with event: NSEvent) {
        // Drag events keep coming here even after the row scrolls away or is reused.
        if selectingText {
            coordinator?.dragTextSelection(event)
        } else if draggingLines {
            coordinator?.dragLines(event)
        } else {
            super.mouseDragged(with: event)
        }
    }

    override func mouseUp(with event: NSEvent) {
        if selectingText {
            selectingText = false
        } else if draggingLines {
            draggingLines = false
            coordinator?.endLineDrag()
        } else {
            super.mouseUp(with: event)
        }
    }
}
