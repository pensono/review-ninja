import AppKit
import ReviewCore

extension NSAttributedString.Key {
    /// Marks a code block whose Mermaid source is currently displayed in place of its diagram.
    static let mermaidSource = NSAttributedString.Key("ReviewNinja.mermaidSource")
}

/// A body row of a table, whose cells are highlighted together under the pointer.
struct MarkdownTableRow {
    var cells: [(block: NSTextTableBlock, range: NSRange)] = []
}

/// Markdown laid out as one attributed string, so a selection can run across its blocks.
struct MarkdownRendering {
    let text: NSAttributedString
    let rows: [MarkdownTableRow]
    /// Whether the text was fitted to the width it was rendered for, and needs rendering again for another.
    let fitsWidth: Bool
    /// Code blocks shown without syntax colors because the highlighter has yet to look at them.
    let uncolored: [(code: String, language: String)]
    /// Mermaid blocks that have not been rendered for the current appearance yet.
    let unrenderedMermaid: [String]
    /// Remote image URLs that have not been downloaded yet.
    let unloadedImages: [URL]

    /// Tables and Mermaid diagrams are fitted to `width`, or left at their natural width without one.
    @MainActor
    static func render(
        _ source: String,
        size: CGFloat,
        width: CGFloat?,
        syntax: SyntaxColors,
        dark: Bool = false,
        sourceOnlyMermaid: Set<String> = [],
        repo: RepoRef? = nil
    ) -> MarkdownRendering {
        render(
            Markdown.blocks(source),
            size: size,
            width: width,
            syntax: syntax,
            dark: dark,
            sourceOnlyMermaid: sourceOnlyMermaid,
            repo: repo
        )
    }

    @MainActor
    static func render(
        _ blocks: [MarkdownBlock],
        size: CGFloat,
        width: CGFloat?,
        syntax: SyntaxColors,
        dark: Bool = false,
        sourceOnlyMermaid: Set<String> = [],
        repo: RepoRef? = nil
    ) -> MarkdownRendering {
        var renderer = MarkdownRenderer(
            style: MarkdownStyle(size: size),
            width: width,
            syntax: syntax,
            dark: dark,
            sourceOnlyMermaid: sourceOnlyMermaid,
            repo: repo
        )
        renderer.append(blocks, Context(), firstGap: 0)
        return renderer.finish()
    }

    /// Each column as wide as its longest line when they fit in `available`. Otherwise the widest narrow to fit,
    /// sharing the room by how much each wanted, but none below `least` unless even that doesn't fit.
    static func columnWidths(_ ideal: [CGFloat], available: CGFloat?, least: CGFloat = 120) -> [CGFloat] {
        guard let available, ideal.reduce(0, +) > available else { return ideal }
        let narrowest = ideal.map { min($0, least) }
        let room = available - narrowest.reduce(0, +)
        guard room > 0 else {
            let scale = max(available, 0) / narrowest.reduce(0, +)
            return narrowest.map { max(($0 * scale).rounded(.down), 1) }
        }
        let wanted = zip(ideal, narrowest).map { $0 - $1 }
        let total = wanted.reduce(0, +)
        return zip(narrowest, wanted).map { ($0 + room * $1 / total).rounded(.down) }
    }
}

/// Sizes and spacing for Markdown, all derived from the size of its body text.
private struct MarkdownStyle {
    let size: CGFloat

    var lineSpacing: CGFloat { size * 0.32 }
    var paragraphGap: CGFloat { size * 0.8 }
    var itemGap: CGFloat { size * 0.3 }
    var codeSize: CGFloat { (size * 0.88).rounded() }

    func headingSize(_ level: Int) -> CGFloat {
        switch level {
        case 1: (size * 1.5).rounded()
        case 2: (size * 1.28).rounded()
        case 3: (size * 1.12).rounded()
        default: size
        }
    }

    /// Space above a block: more before a heading than after one, so it reads as the start of what follows.
    func gap(before block: MarkdownBlock, after previous: MarkdownBlock, inItem: Bool) -> CGFloat {
        if case .heading(let level, _) = block { return size * (level <= 2 ? 1.6 : 1.3) }
        if case .heading = previous { return size * 0.5 }
        if inItem, case .list = block { return itemGap }
        return paragraphGap
    }
}

/// Where a block sits: how far in its text starts, and the quotes around it.
private struct Context {
    var indent: CGFloat = 0
    /// The width the quotes around the block take up, before `indent`.
    var inset: CGFloat = 0
    var blocks: [NSTextBlock] = []
    var color: NSColor = .labelColor
    /// How many lists the block is inside.
    var depth = 0
    var inItem = false
}

/// A list item's marker, waiting for the item's first paragraph to start with it.
private struct Marker {
    let text: NSAttributedString
    let indent: CGFloat
    let tabs: [NSTextTab]
}

/// Builds the string a block at a time. Each paragraph or table cell is one paragraph of the string, with its line
/// breaks as line separators, so the spacing between paragraphs falls only between blocks.
@MainActor
private struct MarkdownRenderer {
    let style: MarkdownStyle
    let width: CGFloat?
    let syntax: SyntaxColors
    let dark: Bool
    let sourceOnlyMermaid: Set<String>
    let repo: RepoRef?
    private let output = NSMutableAttributedString()
    private var rows: [MarkdownTableRow] = []
    private var marker: Marker?
    private var fitsWidth = false
    private var uncolored: [(code: String, language: String)] = []
    private var unrenderedMermaid: [String] = []
    private var unloadedImages: [URL] = []

    init(
        style: MarkdownStyle,
        width: CGFloat?,
        syntax: SyntaxColors,
        dark: Bool,
        sourceOnlyMermaid: Set<String>,
        repo: RepoRef?
    ) {
        self.style = style
        self.width = width
        self.syntax = syntax
        self.dark = dark
        self.sourceOnlyMermaid = sourceOnlyMermaid
        self.repo = repo
    }

    func finish() -> MarkdownRendering {
        MarkdownRendering(
            text: output,
            rows: rows,
            fitsWidth: fitsWidth,
            uncolored: uncolored,
            unrenderedMermaid: unrenderedMermaid,
            unloadedImages: unloadedImages
        )
    }

    mutating func append(_ blocks: [MarkdownBlock], _ context: Context, firstGap: CGFloat) {
        for (index, block) in blocks.enumerated() {
            let gap = index == 0 ? firstGap : style.gap(before: block, after: blocks[index - 1], inItem: context.inItem)
            append(block, context, gap: gap)
        }
    }

    private mutating func append(_ block: MarkdownBlock, _ context: Context, gap: CGFloat) {
        switch block {
        case .paragraph(let text):
            let paragraph = paragraphStyle(context, gap: gap, lineSpacing: style.lineSpacing)
            let available = width.map { max($0 - context.inset - context.indent - 4, 80) }
            add(
                inlineBlock(
                    text, size: style.size, weight: .regular, color: context.color,
                    paragraph: paragraph, context: context, maxWidth: available),
                paragraph
            )
        case .heading(let level, let text):
            let paragraph = paragraphStyle(context, gap: gap, lineSpacing: style.lineSpacing * 0.5)
            let available = width.map { max($0 - context.inset - context.indent - 4, 80) }
            add(
                inlineBlock(
                    text, size: style.headingSize(level), weight: .semibold, color: context.color,
                    paragraph: paragraph, context: context, maxWidth: available),
                paragraph
            )
        case .code(let code, let language):
            let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
            if Markdown.isMermaidLanguage(language), !trimmed.isEmpty, !sourceOnlyMermaid.contains(code) {
                switch MermaidRenderer.shared.entry(source: code, dark: dark) {
                case .rendered(let diagram):
                    appendMermaid(diagram, source: code, context: context, gap: gap)
                    return
                case nil:
                    unrenderedMermaid.append(code)
                case .failed:
                    appendCodeBlock(code, language: language, context: context, gap: gap)
                    let note = NSMutableAttributedString(
                        string: "Could not render Mermaid diagram",
                        attributes: [
                            .font: NSFont.systemFont(ofSize: max(style.size - 2, 10)),
                            .foregroundColor: NSColor.tertiaryLabelColor,
                        ]
                    )
                    add(note, paragraphStyle(context, gap: 4, lineSpacing: 0))
                    return
                }
            }
            appendCodeBlock(code, language: language, context: context, gap: gap)
        case .list(let list):
            appendList(list, context, gap: gap)
        case .quote(let quoted):
            let (blocks, block) = textBlocks(context, above: flushMarker(context, gap: gap))
            block.setWidth(3, type: .absoluteValueType, for: .border, edge: .minX)
            block.setBorderColor(.quaternaryLabelColor, for: .minX)
            block.setWidth(style.size * 0.9 - 3, type: .absoluteValueType, for: .padding, edge: .minX)
            let inner = Context(
                inset: context.inset + context.indent + style.size * 0.9, blocks: blocks, color: .secondaryLabelColor,
                depth: context.depth)
            append(quoted, inner, firstGap: 0)
        case .table(let table):
            appendTable(table, context, gap: flushMarker(context, gap: gap))
        case .details(let summary, _, let nested):
            append(summary, context, firstGap: gap)
            append(nested, context, firstGap: style.paragraphGap)
        case .rule:
            let space = style.size * 0.3
            let (blocks, block) = textBlocks(context, above: flushMarker(context, gap: gap) + space, below: space)
            block.setWidth(1, type: .absoluteValueType, for: .border, edge: .maxY)
            block.setBorderColor(.separatorColor, for: .maxY)
            let paragraph = NSMutableParagraphStyle()
            paragraph.maximumLineHeight = 1
            paragraph.textBlocks = blocks
            add(NSMutableAttributedString(string: "", attributes: [.font: NSFont.systemFont(ofSize: 1)]), paragraph)
        }
    }

    private mutating func appendCodeBlock(_ code: String, language: String?, context: Context, gap: CGFloat) {
        let (blocks, block) = textBlocks(context, above: flushMarker(context, gap: gap))
        block.backgroundColor = NSColor.labelColor.withAlphaComponent(0.05)
        pad(block, horizontal: 12, vertical: 10)
        let font = NSFont.monospacedSystemFont(ofSize: style.codeSize, weight: .regular)
        // As on GitHub, a block without a language is left uncolored.
        let tokens = language.flatMap { SyntaxHighlighter.shared.tokens(of: code, language: $0) }
        if let language, tokens == nil { uncolored.append((code, language)) }
        let isToggledMermaid = Markdown.isMermaidLanguage(language) && sourceOnlyMermaid.contains(code)
        for (index, line) in code.components(separatedBy: "\n").enumerated() {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = style.size * 0.15
            paragraph.textBlocks = blocks
            var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: context.color]
            if isToggledMermaid { attrs[.mermaidSource] = code }
            let text = NSMutableAttributedString(string: line, attributes: attrs)
            if let tokens, tokens.indices.contains(index) {
                for run in tokens[index] where NSMaxRange(run.range) <= text.length {
                    guard let color = syntax.color(run.kind) else { continue }
                    text.addAttribute(.foregroundColor, value: color, range: run.range)
                }
            }
            add(text, paragraph)
        }
    }

    private mutating func appendMermaid(
        _ diagram: RenderedMermaid, source: String, context: Context, gap: CGFloat
    ) {
        let padding: CGFloat = 14
        let (blocks, _) = textBlocks(context, above: flushMarker(context, gap: gap))

        let natural = diagram.image.size
        var imageSize = natural
        let cardWidth: CGFloat
        fitsWidth = true
        if let width {
            let availableCard = max(width - context.inset - context.indent - 2, 120)
            let availableImage = max(availableCard - padding * 2, 80)
            if natural.width > availableImage, natural.width > 0 {
                let scale = availableImage / natural.width
                imageSize = CGSize(width: floor(natural.width * scale), height: floor(natural.height * scale))
            }
            cardWidth = floor(availableCard)
        } else {
            cardWidth = ceil(natural.width + padding * 2)
        }
        let cardSize = CGSize(width: cardWidth, height: ceil(imageSize.height + padding * 2))

        let attachment = MermaidAttachment(
            diagram: diagram, source: source, cardSize: cardSize, imageSize: imageSize)
        let paragraph = NSMutableParagraphStyle()
        paragraph.textBlocks = blocks
        let text = NSMutableAttributedString(attachment: attachment)
        add(text, paragraph)
    }

    private mutating func appendList(_ list: MarkdownList, _ context: Context, gap: CGFloat) {
        let markerWidth: CGFloat
        if list.ordered {
            let digits = String(list.items.map(\.number).max() ?? 1).count
            markerWidth = style.size * (0.62 * CGFloat(digits) + 0.4)
        } else {
            markerWidth = style.size
        }
        let content = context.indent + markerWidth + style.size * 0.45
        // An item that starts with a list puts its own marker on a line of its own, which takes the gap.
        let gap = flushMarker(context, gap: gap)
        for (index, item) in list.items.enumerated() {
            let edge = list.ordered ? context.indent + markerWidth : context.indent + markerWidth / 2
            marker = Marker(
                text: markerText(item, ordered: list.ordered, depth: context.depth), indent: context.indent,
                tabs: [
                    NSTextTab(textAlignment: list.ordered ? .right : .center, location: edge),
                    NSTextTab(textAlignment: .left, location: content),
                ])
            var inner = context
            inner.indent = content
            inner.depth += 1
            inner.inItem = true
            append(item.blocks, inner, firstGap: index == 0 ? gap : style.itemGap)
            flushMarker(inner, gap: index == 0 ? gap : style.itemGap)
        }
    }

    private func markerText(_ item: MarkdownListItem, ordered: Bool, depth: Int) -> NSAttributedString {
        let font = NSFont.systemFont(ofSize: style.size)
        let text = NSMutableAttributedString(string: "\t", attributes: [.font: font])
        if let checked = item.checked {
            let color: NSColor = checked ? .controlAccentColor : .secondaryLabelColor
            let symbol = NSImage(
                systemSymbolName: checked ? "checkmark.square.fill" : "square",
                accessibilityDescription: checked ? "Done" : "Not done"
            )?.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: style.size, weight: .regular))
            // Tinting the template keeps the checkmark cut out, and resolves the color when it's drawn.
            let image = symbol.map { symbol in
                NSImage(size: symbol.size, flipped: false) { rect in
                    symbol.draw(in: rect)
                    color.set()
                    rect.fill(using: .sourceAtop)
                    return true
                }
            }
            let attachment = NSTextAttachment()
            attachment.image = image
            if let image {
                attachment.bounds = CGRect(
                    x: 0, y: (font.capHeight - image.size.height) / 2, width: image.size.width,
                    height: image.size.height)
            }
            text.append(NSAttributedString(attachment: attachment))
        } else if ordered {
            text.append(NSAttributedString(string: "\(item.number).", attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: style.size, weight: .regular),
                .foregroundColor: NSColor.secondaryLabelColor,
            ]))
        } else {
            text.append(NSAttributedString(string: ["•", "◦", "▪︎"][min(depth, 2)], attributes: [
                .font: NSFont.systemFont(ofSize: style.size, weight: .black),
                .foregroundColor: NSColor.secondaryLabelColor,
            ]))
        }
        text.append(NSAttributedString(string: "\t", attributes: [.font: font]))
        return text
    }

    private mutating func appendTable(_ source: MarkdownTable, _ context: Context, gap: CGFloat) {
        let table = NSTextTable()
        table.numberOfColumns = source.alignments.count
        table.layoutAlgorithm = .automaticLayoutAlgorithm
        table.collapsesBorders = true
        table.hidesEmptyCells = false
        table.setWidth(1, type: .absoluteValueType, for: .border)
        table.setBorderColor(.separatorColor)
        table.setWidth(gap, type: .absoluteValueType, for: .margin, edge: .minY)
        table.setWidth(context.indent, type: .absoluteValueType, for: .margin, edge: .minX)
        let padding: CGFloat = 10
        let cellMaxWidth: CGFloat? = width.map {
            let columns = max(CGFloat(source.alignments.count), 1)
            return max(($0 - context.inset - context.indent) / columns - padding * 2 - 4, 60)
        }
        var texts: [[NSMutableAttributedString]] = []
        for (index, cells) in source.rows.enumerated() {
            var rowTexts: [NSMutableAttributedString] = []
            for cell in cells {
                rowTexts.append(
                    inline(
                        cell,
                        size: style.size,
                        weight: index == 0 ? .semibold : .regular,
                        color: context.color,
                        maxWidth: cellMaxWidth
                    )
                )
            }
            texts.append(rowTexts)
        }
        // TextKit spreads a table across the width, and narrows it to fit by squeezing whichever column it likes,
        // so each column is given its width.
        let ideal = (0..<table.numberOfColumns).map { column in
            texts.map { ceil($0[column].size().width) + 1 }.max() ?? 0
        }
        let chrome = CGFloat(ideal.count) * (padding * 2 + 1) + 1
        let widths = MarkdownRendering.columnWidths(
            ideal, available: width.map { $0 - context.inset - context.indent - chrome })
        fitsWidth = true
        for (index, cells) in texts.enumerated() {
            var row = MarkdownTableRow()
            for (column, text) in cells.enumerated() {
                let block = NSTextTableBlock(
                    table: table, startingRow: index, rowSpan: 1, startingColumn: column, columnSpan: 1)
                block.verticalAlignment = .middleAlignment
                block.setValue(widths[column], type: .absoluteValueType, for: .width)
                pad(block, horizontal: padding, vertical: 6)
                if index == 0 {
                    block.backgroundColor = NSColor.labelColor.withAlphaComponent(0.05)
                } else {
                    block.setWidth(1, type: .absoluteValueType, for: .border, edge: .minY)
                    block.setBorderColor(.separatorColor, for: .minY)
                }
                let paragraph = NSMutableParagraphStyle()
                paragraph.lineSpacing = style.lineSpacing * 0.5
                paragraph.textBlocks = context.blocks + [block]
                paragraph.alignment = switch source.alignments[column] {
                case .leading: .natural
                case .center: .center
                case .trailing: .right
                }
                let start = output.length
                add(text, paragraph)
                row.cells.append((block, NSRange(location: start, length: output.length - start)))
            }
            if index > 0 { rows.append(row) }
        }
    }

    /// A block to style, indented as far as its text would be, inside one that holds the space around it: TextKit
    /// paints a block's margins with its background.
    private func textBlocks(
        _ context: Context, above: CGFloat, below: CGFloat = 0
    ) -> (blocks: [NSTextBlock], block: NSTextBlock) {
        let space = fullWidthBlock()
        space.setWidth(above, type: .absoluteValueType, for: .margin, edge: .minY)
        space.setWidth(below, type: .absoluteValueType, for: .margin, edge: .maxY)
        space.setWidth(context.indent, type: .absoluteValueType, for: .margin, edge: .minX)
        let block = fullWidthBlock()
        return (context.blocks + [space, block], block)
    }

    private func fullWidthBlock() -> NSTextBlock {
        let block = NSTextBlock()
        // Without a width, TextKit lays the block's text out as if it weren't in one.
        block.setContentWidth(100, type: .percentageValueType)
        return block
    }

    private func pad(_ block: NSTextBlock, horizontal: CGFloat, vertical: CGFloat) {
        block.setWidth(horizontal, type: .absoluteValueType, for: .padding, edge: .minX)
        block.setWidth(horizontal, type: .absoluteValueType, for: .padding, edge: .maxX)
        block.setWidth(vertical, type: .absoluteValueType, for: .padding, edge: .minY)
        block.setWidth(vertical, type: .absoluteValueType, for: .padding, edge: .maxY)
    }

    private func paragraphStyle(_ context: Context, gap: CGFloat, lineSpacing: CGFloat) -> NSMutableParagraphStyle {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = lineSpacing
        paragraph.paragraphSpacingBefore = gap
        paragraph.firstLineHeadIndent = context.indent
        paragraph.headIndent = context.indent
        paragraph.textBlocks = context.blocks
        if let marker {
            paragraph.firstLineHeadIndent = marker.indent
            paragraph.tabStops = marker.tabs
        }
        return paragraph
    }

    /// Ends a paragraph, starting it with the waiting list marker if there is one.
    private mutating func add(_ text: NSMutableAttributedString, _ paragraph: NSParagraphStyle) {
        if let marker {
            text.insert(marker.text, at: 0)
            self.marker = nil
        }
        text.append(NSAttributedString(string: "\n", attributes: [.font: NSFont.systemFont(ofSize: style.size)]))
        text.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: text.length))
        output.append(text)
    }

    /// Puts a waiting marker on a line of its own, for an item that starts with something other than text. Returns
    /// the gap still to leave above what follows, none when the marker's line took it.
    @discardableResult
    private mutating func flushMarker(_ context: Context, gap: CGFloat) -> CGFloat {
        guard marker != nil else { return gap }
        add(NSMutableAttributedString(), paragraphStyle(context, gap: gap, lineSpacing: style.lineSpacing))
        return 0
    }

    private mutating func inlineBlock(
        _ text: AttributedString,
        size: CGFloat,
        weight: NSFont.Weight,
        color: NSColor,
        paragraph: NSMutableParagraphStyle,
        context: Context,
        maxWidth: CGFloat?
    ) -> NSMutableAttributedString {
        // Detect trailing `align="right"` inline images (e.g. GitHub bot header badges) after leading content.
        let runs = Array(text.runs)
        var rightStart = runs.count
        while rightStart > 0 {
            let run = runs[rightStart - 1]
            let isRightImage = run.imageURL != nil && run[MarkdownImageAlignKey.self] == "right"
            let isBlank = run.imageURL == nil
                && String(text[run.range].characters).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if isRightImage || (isBlank && rightStart < runs.count) {
                rightStart -= 1
            } else {
                break
            }
        }
        // Trim any leading whitespace runs from the right-aligned slice.
        while rightStart < runs.count, runs[rightStart].imageURL == nil {
            rightStart += 1
        }

        if rightStart > 0, rightStart < runs.count {
            let leadingRange = text.startIndex..<runs[rightStart].range.lowerBound
            let trailingRange = runs[rightStart].range.lowerBound..<text.endIndex
            let leadingAttr = inline(
                AttributedString(text[leadingRange]), size: size, weight: weight, color: color, maxWidth: maxWidth)
            // Trim trailing spaces on the leading text so the tab stop or gap is exact.
            while leadingAttr.string.hasSuffix(" ") {
                leadingAttr.deleteCharacters(in: NSRange(location: leadingAttr.length - 1, length: 1))
            }
            let trailingAttr = inline(
                AttributedString(text[trailingRange]), size: size, weight: weight, color: color, maxWidth: maxWidth)
            if leadingAttr.length > 0, trailingAttr.length > 0 {
                let spacerFont = NSFont.systemFont(ofSize: size)
                if let maxWidth,
                   !leadingAttr.string.contains("\u{2028}"),
                   !leadingAttr.string.contains("\n"),
                   leadingAttr.size().width + trailingAttr.size().width + 12 <= maxWidth
                {
                    fitsWidth = true
                    var tabs = paragraph.tabStops ?? []
                    tabs.append(NSTextTab(textAlignment: .right, location: context.indent + maxWidth))
                    paragraph.tabStops = tabs
                    leadingAttr.append(NSAttributedString(string: "\t", attributes: [.font: spacerFont]))
                } else {
                    leadingAttr.append(NSAttributedString(string: "  ", attributes: [.font: spacerFont]))
                }
                leadingAttr.append(trailingAttr)
                return leadingAttr
            }
        }

        return inline(text, size: size, weight: weight, color: color, maxWidth: maxWidth)
    }

    private mutating func inline(
        _ text: AttributedString, size: CGFloat, weight: NSFont.Weight, color: NSColor, maxWidth: CGFloat?
    ) -> NSMutableAttributedString {
        let result = NSMutableAttributedString()
        var previousWasInlineImage = false

        for run in text.runs {
            let intent = run.inlinePresentationIntent ?? []
            let strong = intent.contains(.stronglyEmphasized)
            let isSub = run[MarkdownSubscriptKey.self] == true
            let isSup = run[MarkdownSuperscriptKey.self] == true
            let effectiveSize = (isSub || isSup) ? max((size * 0.85).rounded(), 10.5) : size
            let effectiveColor = (isSub && color == .labelColor) ? NSColor.secondaryLabelColor : color
            let codeSize = style.codeSize * effectiveSize / style.size
            var font =
                intent.contains(.code)
                ? NSFont.monospacedSystemFont(ofSize: codeSize, weight: strong ? .semibold : .regular)
                : NSFont.systemFont(ofSize: effectiveSize, weight: strong ? .bold : weight)
            if intent.contains(.emphasized) { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
            var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: effectiveColor]
            if intent.contains(.code) { attributes[.backgroundColor] = NSColor.labelColor.withAlphaComponent(0.07) }
            if intent.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let link = run.link { attributes[.link] = link }

            if let baseImageURL = run.imageURL {
                let imageURL = (dark ? run[MarkdownImageDarkURLKey.self] : run[MarkdownImageLightURLKey.self])
                    ?? baseImageURL
                let rawAlt = String(text[run.range].characters)
                let alt = rawAlt == "\u{FFFC}" ? "" : rawAlt
                switch MarkdownImageLoader.shared.entry(for: imageURL) {
                case .loaded(let loaded):
                    fitsWidth = true
                    var display = loaded.image.size
                    let widthHint = run[MarkdownImageWidthKey.self].flatMap { $0 > 0 ? CGFloat($0) : nil }
                    let heightHint = run[MarkdownImageHeightKey.self].flatMap { $0 > 0 ? CGFloat($0) : nil }
                    if let widthHint, let heightHint {
                        display = CGSize(width: widthHint, height: heightHint)
                    } else if let widthHint, display.width > 0 {
                        let scale = widthHint / display.width
                        display = CGSize(width: widthHint, height: display.height * scale)
                    } else if let heightHint, display.height > 0 {
                        let scale = heightHint / display.height
                        display = CGSize(width: display.width * scale, height: heightHint)
                    }
                    if let maxWidth {
                        if display.width > maxWidth, display.width > 0 {
                            let scale = maxWidth / display.width
                            display = CGSize(width: floor(display.width * scale), height: floor(display.height * scale))
                        }
                    }
                    display = CGSize(width: max(ceil(display.width), 1), height: max(ceil(display.height), 1))
                    let isInline = display.height <= 34
                    let baseline = isInline ? (font.capHeight - display.height) / 2 : 0
                    if isInline, let lastChar = result.string.last {
                        if previousWasInlineImage {
                            result.append(NSAttributedString(string: " ", attributes: [.font: NSFont.systemFont(ofSize: size)]))
                        } else if !lastChar.isWhitespace && lastChar != "(" && lastChar != "[" {
                            result.append(NSAttributedString(string: " ", attributes: [.font: NSFont.systemFont(ofSize: size)]))
                        }
                    }
                    let attachment = MarkdownImageAttachment(
                        url: imageURL,
                        linkURL: run.link,
                        loaded: loaded,
                        alt: alt,
                        displaySize: display,
                        isInline: isInline,
                        baselineOffset: baseline
                    )
                    let imgText = NSMutableAttributedString(attachment: attachment)
                    if let link = run.link {
                        imgText.addAttribute(.link, value: link, range: NSRange(location: 0, length: imgText.length))
                    }
                    result.append(imgText)
                    previousWasInlineImage = isInline
                    continue
                case nil:
                    let resolved = MarkdownImageMap.shared.resolvedURL(for: imageURL)
                    if let scheme = resolved.scheme?.lowercased(), scheme == "https" || scheme == "http" {
                        unloadedImages.append(imageURL)
                    }
                    if !alt.isEmpty {
                        if previousWasInlineImage || (result.string.last.map { !$0.isWhitespace } == true) {
                            result.append(NSAttributedString(string: " ", attributes: [.font: NSFont.systemFont(ofSize: size)]))
                        }
                        result.append(NSAttributedString(string: alt, attributes: attributes))
                    }
                    previousWasInlineImage = false
                    continue
                case .failed(let error):
                    fitsWidth = true
                    let attachment = BrokenMarkdownImageAttachment(
                        url: imageURL,
                        alt: alt,
                        error: error,
                        maxWidth: maxWidth ?? 360,
                        font: font
                    )
                    let brokenText = NSMutableAttributedString(attachment: attachment)
                    brokenText.addAttribute(
                        .toolTip,
                        value: attachment.tooltipText,
                        range: NSRange(location: 0, length: brokenText.length)
                    )
                    if let link = run.link {
                        brokenText.addAttribute(
                            .link, value: link, range: NSRange(location: 0, length: brokenText.length))
                    }
                    result.append(brokenText)
                    previousWasInlineImage = false
                    continue
                }
            }

            let string = String(text[run.range].characters).replacingOccurrences(of: "\n", with: "\u{2028}")
            if previousWasInlineImage, let firstChar = string.first,
               !firstChar.isWhitespace && firstChar != ")" && firstChar != "]" && firstChar != "," && firstChar != "."
            {
                result.append(NSAttributedString(string: " ", attributes: [.font: NSFont.systemFont(ofSize: size)]))
            }
            if run.link == nil, !intent.contains(.code) {
                for segment in MarkdownReferenceMap.linkSegments(in: string, defaultRepo: repo) {
                    var segAttrs = attributes
                    if let url = segment.url { segAttrs[.link] = url }
                    result.append(NSAttributedString(string: segment.text, attributes: segAttrs))
                }
            } else {
                result.append(NSAttributedString(string: string, attributes: attributes))
            }
            previousWasInlineImage = false
        }
        return result
    }
}
