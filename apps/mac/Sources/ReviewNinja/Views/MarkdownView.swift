import SwiftUI

enum MarkdownBlock: Hashable {
    case prose(AttributedString)
    case code(String)
    /// Rows of cells; the first row is the header.
    case table([[AttributedString]])
}

private final class Blocks {
    let value: [MarkdownBlock]
    init(_ value: [MarkdownBlock]) { self.value = value }
}

private func replacing(_ pattern: String, in text: String, with template: String) -> String {
    guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else {
        return text
    }
    return regex.stringByReplacingMatches(
        in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
}

/// Turns GitHub-flavored Markdown into blocks that SwiftUI can show.
///
/// This covers what review comments are mostly made of: paragraphs, inline
/// styles, links, lists, headings, tables, and fenced code. Images and
/// embedded HTML are reduced to their text.
enum Markdown {
    private static let cache: NSCache<NSString, Blocks> = {
        let cache = NSCache<NSString, Blocks>()
        cache.countLimit = 500
        return cache
    }()

    static func blocks(_ source: String) -> [MarkdownBlock] {
        if let cached = cache.object(forKey: source as NSString) { return cached.value }
        let blocks = parse(source)
        cache.setObject(Blocks(blocks), forKey: source as NSString)
        return blocks
    }

    /// The first line of a comment as plain text, for one-line summaries.
    static func excerpt(_ source: String) -> String {
        for block in blocks(source) {
            let text: String
            switch block {
            case .prose(let prose): text = String(prose.characters)
            case .code(let code): text = code
            case .table(let rows): text = rows.joined().map { String($0.characters) }.joined(separator: " ")
            }
            if let line = text.split(separator: "\n").map({ $0.trimmingCharacters(in: .whitespaces) }).first(where: { !$0.isEmpty }) {
                return line.count > 200 ? String(line.prefix(200)) + "…" : line
            }
        }
        return ""
    }

    private static func parse(_ source: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var prose: [String] = []
        var code: [String]?
        var fence = ""

        func flushProse() {
            let text = prose.joined(separator: "\n")
            prose.removeAll()
            if let block = proseBlock(text) { blocks.append(block) }
        }

        let lines = source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var index = 0
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            index += 1
            if code != nil {
                if trimmed.hasPrefix(fence) && trimmed.allSatisfy({ $0 == fence.first }) {
                    blocks.append(.code(code!.joined(separator: "\n")))
                    code = nil
                } else {
                    code!.append(line)
                }
            } else if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                flushProse()
                fence = String(trimmed.prefix(3))
                code = []
            } else if trimmed.contains("|"), index < lines.count, isTableDivider(lines[index]) {
                flushProse()
                var rows = [tableCells(trimmed)]
                index += 1
                while index < lines.count, lines[index].contains("|") {
                    rows.append(tableCells(lines[index]))
                    index += 1
                }
                // Every row gets the header's number of cells, as GitHub does.
                let columns = rows[0].count
                blocks.append(.table(rows.map { row in
                    (0..<columns).map { $0 < row.count ? inline(row[$0]) : AttributedString() }
                }))
            } else {
                prose.append(line)
            }
        }
        // An unclosed fence still holds code worth showing.
        if let code { blocks.append(.code(code.joined(separator: "\n"))) }
        flushProse()
        return blocks
    }

    /// The line under a table's header: dashes, optional colons, and pipes.
    private static func isTableDivider(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.contains("-") && trimmed.contains("|") && trimmed.allSatisfy { "|-: ".contains($0) }
    }

    private static func tableCells(_ line: String) -> [String] {
        let escapedPipe = "\u{1}"
        var row = line.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\\|", with: escapedPipe)
        if row.hasPrefix("|") { row.removeFirst() }
        if row.hasSuffix("|") { row.removeLast() }
        return row.components(separatedBy: "|").map {
            $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: escapedPipe, with: "|")
        }
    }

    private static func strippingHTML(_ source: String) -> String {
        var text = source
        text = replacing("<!--.*?-->", in: text, with: "")
        text = replacing("<br\\s*/?>", in: text, with: "\n")
        text = replacing("<img[^>]*?alt=\"([^\"]*)\"[^>]*>", in: text, with: "$1")
        text = replacing("</?[A-Za-z][^>]*>", in: text, with: "")
        return replacing("!\\[([^\\]]*)\\]\\([^)]*\\)", in: text, with: "$1")
    }

    /// Bold, italics, code spans, and links.
    private static func inline(_ markdown: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: false, interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible)
        let text = strippingHTML(markdown)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }

    private static func proseBlock(_ source: String) -> MarkdownBlock? {
        var text = strippingHTML(source)

        let lines = text.components(separatedBy: "\n").map { line -> String in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let indent = String(line.prefix(while: { $0 == " " }))
            if trimmed.hasPrefix("#") {
                let title = trimmed.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces)
                return title.isEmpty ? "" : "**\(title.replacingOccurrences(of: "**", with: ""))**"
            }
            if trimmed.hasPrefix("- [ ] ") { return "\(indent)☐ \(trimmed.dropFirst(6))" }
            if trimmed.lowercased().hasPrefix("- [x] ") { return "\(indent)☑ \(trimmed.dropFirst(6))" }
            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ") {
                return "\(indent)• \(trimmed.dropFirst(2))"
            }
            if trimmed.hasPrefix(">") {
                return "▎ " + trimmed.dropFirst().trimmingCharacters(in: .whitespaces)
            }
            if !trimmed.isEmpty, trimmed.allSatisfy({ $0 == "-" || $0 == "*" || $0 == "_" }), trimmed.count >= 3 {
                return "———"
            }
            return line
        }
        text = replacing("\n{3,}", in: lines.joined(separator: "\n"), with: "\n\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : .prose(inline(text))
    }
}

private struct TableBlock: View {
    let rows: [[AttributedString]]

    var body: some View {
        Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                if index > 0 {
                    // A divider would otherwise stretch the table to the full width.
                    Divider().gridCellUnsizedAxes(.horizontal)
                }
                GridRow {
                    ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                        Text(cell)
                            .fontWeight(index == 0 ? .semibold : .regular)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                    }
                }
                .background(index == 0 ? Color.primary.opacity(0.06) : .clear)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: .separatorColor)) }
    }
}

struct MarkdownView: View {
    let source: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(Markdown.blocks(source).enumerated()), id: \.offset) { _, block in
                switch block {
                case .prose(let text):
                    Text(text)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                case .code(let code):
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(code)
                            .font(.system(size: 11.5, design: .monospaced))
                            .textSelection(.enabled)
                            .padding(8)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                case .table(let rows):
                    TableBlock(rows: rows)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
