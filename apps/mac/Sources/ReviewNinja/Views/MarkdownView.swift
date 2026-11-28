import AppKit
import SwiftUI

/// Markdown in one read-only text view, so a selection can run across its blocks.
struct MarkdownView: NSViewRepresentable {
    let source: String
    /// The size of body text; headings and code are sized from it.
    var size: CGFloat = 13

    func makeNSView(context: Context) -> MarkdownTextView {
        // Tables need TextKit 1.
        let view = MarkdownTextView(usingTextLayoutManager: false)
        view.isEditable = false
        view.isSelectable = true
        view.drawsBackground = false
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.textContainer?.size = CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        view.linkTextAttributes = [.foregroundColor: NSColor.controlAccentColor, .cursor: NSCursor.pointingHand]
        return view
    }

    func updateNSView(_ view: MarkdownTextView, context: Context) {
        view.show(source, size: size)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: MarkdownTextView, context: Context) -> CGSize? {
        nsView.fittingSize(width: proposal.width)
    }
}

/// A read-only text view that highlights the table row under the pointer.
final class MarkdownTextView: NSTextView {
    private var shown: (source: String, size: CGFloat)?
    private var renderedWidth: CGFloat?
    private var renderedDark: Bool?
    private var fitsWidth = false
    private var needsRender = false
    private var cachedSizes: [CGFloat: CGSize] = [:]
    private var rows: [MarkdownTableRow] = []
    private var hovered: Int?
    private var hoverArea: NSTrackingArea?
    private var syntaxObserver: NSObjectProtocol?

    private var isDark: Bool {
        effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    private func normalizeWidth(_ width: CGFloat?) -> CGFloat? {
        guard let width, width.isFinite else { return nil }
        return (width * 2).rounded() / 2
    }

    func show(_ source: String, size: CGFloat) {
        if let shown, shown.source == source, shown.size == size { return }
        shown = (source, size)
        cachedSizes.removeAll(keepingCapacity: true)
        needsRender = true
        if bounds.width > 0 {
            render(width: normalizeWidth(bounds.width))
        }
    }

    private func render(width: CGFloat?) {
        guard let shown else { return }
        let dark = isDark
        let rendering = MarkdownRendering.render(
            shown.source, size: shown.size, width: width, syntax: SyntaxColors.current(dark: dark))
        textStorage?.setAttributedString(rendering.text)
        rows = rendering.rows
        hovered = nil
        fitsWidth = rendering.fitsWidth
        renderedWidth = width
        renderedDark = dark
        needsRender = false
        if !rendering.uncolored.isEmpty { color(rendering.uncolored, of: shown.source) }
        if syntaxObserver == nil {
            syntaxObserver = NotificationCenter.default.addObserver(
                forName: SyntaxColors.changed, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, !self.needsRender else { return }
                    self.cachedSizes.removeAll(keepingCapacity: true)
                    self.render(width: self.renderedWidth)
                }
            }
        }
    }

    deinit {
        if let syntaxObserver { NotificationCenter.default.removeObserver(syntaxObserver) }
    }

    /// Renders again once the highlighter has looked at the code blocks, unless the text has changed meanwhile.
    private func color(_ blocks: [(code: String, language: String)], of source: String) {
        Task { @MainActor [weak self] in
            await SyntaxHighlighter.shared.highlight(blocks: blocks)
            guard let self, self.shown?.source == source, !self.needsRender else { return }
            self.render(width: self.renderedWidth)
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        guard !needsRender, renderedDark != isDark else { return }
        cachedSizes.removeAll(keepingCapacity: true)
        render(width: renderedWidth)
    }

    /// Renders again for a new width when the text was fitted to the old one.
    private func fit(_ width: CGFloat?) {
        if fitsWidth, width != renderedWidth { render(width: width) }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        guard newSize.width > 0 else { return }
        let width = normalizeWidth(newSize.width)
        if needsRender {
            render(width: width)
        } else {
            fit(width)
        }
    }

    /// The size the text takes up at `width`, or at its own width when there isn't one.
    func fittingSize(width: CGFloat?) -> CGSize {
        guard let layoutManager, let textContainer else { return .zero }
        let given = normalizeWidth(width)
        let key = given ?? -1
        if !needsRender, let cached = cachedSizes[key] { return cached }

        let previous = textContainer.size
        let previousRenderedWidth = renderedWidth
        let target = CGSize(width: given ?? 600, height: .greatestFiniteMagnitude)
        if textContainer.size != target { textContainer.size = target }
        // After sizing the container: text set while it's another size keeps that size's table layout.
        if needsRender {
            render(width: given)
        } else {
            fit(given)
        }
        layoutManager.ensureLayout(for: textContainer)
        let used = layoutManager.usedRect(for: textContainer)
        // The text ends where the empty line after its closing line break starts.
        let extra = layoutManager.extraLineFragmentRect
        let result = CGSize(width: given ?? ceil(used.width), height: ceil(extra.isEmpty ? used.maxY : extra.minY))

        // Restore live width-fitted table layout if SwiftUI only probed unconstrained ideal size.
        if given == nil, fitsWidth, let previousRenderedWidth {
            if textContainer.size != previous { textContainer.size = previous }
            render(width: previousRenderedWidth)
        } else if previous.width > 0, previous != target {
            textContainer.size = previous
        }

        if cachedSizes.count >= 16 { cachedSizes.removeAll(keepingCapacity: true) }
        cachedSizes[key] = result
        return result
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(
            rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
            owner: self)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        let point = convert(event.locationInWindow, from: nil)
        hover(rows.indices.first { rect(of: rows[$0]).contains(point) })
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        hover(nil)
    }

    private func rect(of row: MarkdownTableRow) -> NSRect {
        guard let layoutManager, !rows.isEmpty else { return .zero }
        let origin = textContainerOrigin
        return row.cells.reduce(NSRect.null) { rect, cell in
            let glyphs = layoutManager.glyphRange(forCharacterRange: cell.range, actualCharacterRange: nil)
            return rect.union(layoutManager.boundsRect(for: cell.block, glyphRange: glyphs))
        }
        .offsetBy(dx: origin.x, dy: origin.y)
    }

    private func hover(_ index: Int?) {
        guard index != hovered else { return }
        for changed in [hovered, index].compactMap({ $0 }) {
            for cell in rows[changed].cells {
                cell.block.backgroundColor = changed == index ? NSColor.labelColor.withAlphaComponent(0.04) : nil
            }
            setNeedsDisplay(rect(of: rows[changed]))
        }
        hovered = index
    }
}
