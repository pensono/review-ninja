import ReviewCore
import SwiftUI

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

    func inline(_ text: AttributedString) -> AttributedString {
        var text = text
        for run in text.runs {
            guard let intent = run.inlinePresentationIntent, intent.contains(.code) else { continue }
            let weight: Font.Weight = intent.contains(.stronglyEmphasized) ? .semibold : .regular
            text[run.range].font = .system(size: codeSize, weight: weight, design: .monospaced)
            text[run.range].backgroundColor = Color.primary.opacity(0.07)
        }
        return text
    }
}

struct MarkdownView: View {
    let source: String
    /// The size of body text; headings and code are sized from it.
    var size: CGFloat = 13

    var body: some View {
        MarkdownBlocks(blocks: Markdown.blocks(source), style: MarkdownStyle(size: size), depth: 0, inItem: false)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct MarkdownBlocks: View {
    let blocks: [MarkdownBlock]
    let style: MarkdownStyle
    /// How many lists these blocks are inside.
    let depth: Int
    let inItem: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                BlockView(block: block, style: style, depth: depth)
                    .padding(.top, index == 0 ? 0 : style.gap(before: block, after: blocks[index - 1], inItem: inItem))
            }
        }
    }
}

private struct BlockView: View {
    let block: MarkdownBlock
    let style: MarkdownStyle
    let depth: Int

    var body: some View {
        switch block {
        case .paragraph(let text):
            Text(style.inline(text))
                .font(.system(size: style.size))
                .lineSpacing(style.lineSpacing)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        case .heading(let level, let text):
            Text(style.inline(text))
                .font(.system(size: style.headingSize(level), weight: .semibold))
                .lineSpacing(style.lineSpacing * 0.5)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        case .code(let code, _):
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(.system(size: style.codeSize, design: .monospaced))
                    .lineSpacing(style.size * 0.15)
                    .textSelection(.enabled)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
        case .list(let list):
            ListBlock(list: list, style: style, depth: depth)
        case .quote(let blocks):
            MarkdownBlocks(blocks: blocks, style: style, depth: depth, inItem: false)
                .foregroundStyle(.secondary)
                .padding(.leading, style.size * 0.9)
                .overlay(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 1.5).fill(.quaternary).frame(width: 3)
                }
        case .table(let table):
            TableBlock(table: table, style: style)
        case .rule:
            Divider().padding(.vertical, style.size * 0.3)
        }
    }
}

private struct ListBlock: View {
    let list: MarkdownList
    let style: MarkdownStyle
    let depth: Int

    private var markerWidth: CGFloat {
        guard list.ordered else { return style.size }
        let digits = String(list.items.map(\.number).max() ?? 1).count
        return style.size * (0.62 * CGFloat(digits) + 0.4)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: style.itemGap) {
            ForEach(Array(list.items.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .firstTextBaseline, spacing: style.size * 0.45) {
                    marker(item)
                        .font(.system(size: style.size))
                        .foregroundStyle(.secondary)
                        .frame(width: markerWidth, alignment: list.ordered ? .trailing : .center)
                    MarkdownBlocks(blocks: item.blocks, style: style, depth: depth + 1, inItem: true)
                }
            }
        }
    }

    @ViewBuilder private func marker(_ item: MarkdownListItem) -> some View {
        if let checked = item.checked {
            Image(systemName: checked ? "checkmark.square.fill" : "square")
                .foregroundStyle(checked ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
        } else if list.ordered {
            Text("\(item.number).").monospacedDigit()
        } else {
            Text(["•", "◦", "▪︎"][min(depth, 2)]).fontWeight(.black)
        }
    }
}

private struct TableBlock: View {
    let table: MarkdownTable
    let style: MarkdownStyle
    @State private var width: CGFloat?
    /// The cell under the pointer, as row and column, whose row is highlighted.
    @State private var hovered: [Int]?

    private func alignment(_ column: Int) -> Alignment {
        switch table.alignments[column] {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }

    var body: some View {
        ScrollView(.horizontal) {
            TableLayout(columns: table.alignments.count, available: width) {
                ForEach(Array(table.rows.enumerated()), id: \.offset) { index, row in
                    ForEach(Array(row.enumerated()), id: \.offset) { column, cell in
                        Text(style.inline(cell))
                            .font(.system(size: style.size, weight: index == 0 ? .semibold : .regular))
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment(column))
                            .background(
                                index == 0 ? Color.primary.opacity(0.05)
                                    : hovered?.first == index ? Color.primary.opacity(0.04) : .clear
                            )
                            .overlay(alignment: .top) {
                                if index > 0 { Color(nsColor: .separatorColor).frame(height: 1) }
                            }
                            // Leaving one cell can come after entering the next, so only the cell it names clears it.
                            .onHover { inside in
                                if inside {
                                    hovered = [index, column]
                                } else if hovered == [index, column] {
                                    hovered = nil
                                }
                            }
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: .separatorColor)) }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

/// Cells in rows of `columns`, each column as wide as its widest line. When that's wider than `available`, the
/// widest columns narrow and wrap until the table fits, but no column goes below `least`; past that it overflows.
private struct TableLayout: Layout {
    let columns: Int
    let available: CGFloat?
    var least: CGFloat = 140

    private func widths(_ cells: Subviews) -> [CGFloat] {
        var ideal = Array(repeating: CGFloat(0), count: columns)
        for (index, cell) in cells.enumerated() {
            ideal[index % columns] = max(ideal[index % columns], cell.sizeThatFits(.unspecified).width.rounded(.up))
        }
        let narrowest = ideal.map { min($0, least) }
        guard let available, ideal.reduce(0, +) > available else { return ideal }
        let room = available - narrowest.reduce(0, +)
        guard room > 0 else { return narrowest }
        // Shares the room out by how much each column wanted beyond its narrowest.
        let wanted = zip(ideal, narrowest).map { $0 - $1 }
        let total = wanted.reduce(0, +)
        return zip(narrowest, wanted).map { ($0 + room * $1 / total).rounded(.down) }
    }

    private func heights(_ cells: Subviews, widths: [CGFloat]) -> [CGFloat] {
        var heights = Array(repeating: CGFloat(0), count: (cells.count + columns - 1) / columns)
        for (index, cell) in cells.enumerated() {
            let size = cell.sizeThatFits(ProposedViewSize(width: widths[index % columns], height: nil))
            heights[index / columns] = max(heights[index / columns], size.height)
        }
        return heights
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard columns > 0 else { return .zero }
        let widths = widths(subviews)
        return CGSize(width: widths.reduce(0, +), height: heights(subviews, widths: widths).reduce(0, +))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard columns > 0 else { return }
        let widths = widths(subviews)
        let heights = heights(subviews, widths: widths)
        var y = bounds.minY
        for row in heights.indices {
            var x = bounds.minX
            for column in 0..<columns where row * columns + column < subviews.count {
                subviews[row * columns + column].place(
                    at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: widths[column], height: heights[row]))
                x += widths[column]
            }
            y += heights[row]
        }
    }
}
