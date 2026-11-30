import Foundation

/// A block of GitHub-flavored Markdown. Text keeps Foundation's inline
/// attributes (emphasis, code spans and links) for the view to style.
public indirect enum MarkdownBlock: Hashable {
    case paragraph(AttributedString)
    case heading(level: Int, AttributedString)
    case code(String, language: String?)
    case list(MarkdownList)
    case quote([MarkdownBlock])
    case table(MarkdownTable)
    case rule
}

public struct MarkdownList: Hashable {
    public var ordered: Bool
    public var items: [MarkdownListItem]
}

public struct MarkdownListItem: Hashable {
    /// The number written before an ordered item.
    public var number: Int
    /// Whether a task list item is ticked, or nil when it isn't a task.
    public var checked: Bool?
    public var blocks: [MarkdownBlock]
}

public struct MarkdownTable: Hashable {
    public enum Alignment: Hashable { case leading, center, trailing }

    public var alignments: [Alignment]
    /// Rows of cells, each as wide as `alignments`; the first row is the header.
    public var rows: [[AttributedString]]
}

/// Contiguous Markdown blocks separated by Mermaid diagrams so prose renders continuously
/// in one text view while Mermaid blocks render as diagrams.
public enum MarkdownSegment: Hashable {
    case blocks([MarkdownBlock])
    case mermaid(String)
}

private final class Blocks {
    let value: [MarkdownBlock]
    init(_ value: [MarkdownBlock]) { self.value = value }
}

/// A block as Foundation's parser nests it, gathered from the runs that share it.
private final class Node {
    let kind: PresentationIntent.Kind?
    let identity: Int
    var children: [Node] = []
    var text = AttributedString()

    init(kind: PresentationIntent.Kind?, identity: Int) {
        self.kind = kind
        self.identity = identity
    }
}

private func replacing(_ pattern: String, in text: String, with template: String) -> String {
    guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else {
        return text
    }
    return regex.stringByReplacingMatches(
        in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
}

/// Turns GitHub-flavored Markdown into blocks to lay out. Embedded HTML is
/// reduced to its text, with images replaced by their descriptions.
public enum Markdown {
    nonisolated(unsafe) private static let cache: NSCache<NSString, Blocks> = {
        let cache = NSCache<NSString, Blocks>()
        cache.countLimit = 500
        return cache
    }()

    nonisolated(unsafe) private static let excerptCache: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 500
        return cache
    }()

    private static let imageRegex = try? NSRegularExpression(
        pattern: #"!\[[^\]]*\]\([^)]*\)|<img\b[^>]*>"#, options: [.dotMatchesLineSeparators])

    public static func blocks(_ source: String) -> [MarkdownBlock] {
        if let cached = cache.object(forKey: source as NSString) { return cached.value }
        let blocks = parse(source)
        cache.setObject(Blocks(blocks), forKey: source as NSString)
        return blocks
    }

    public static func isMermaidLanguage(_ language: String?) -> Bool {
        guard let first = language?.split(whereSeparator: \.isWhitespace).first else { return false }
        return first.caseInsensitiveCompare("mermaid") == .orderedSame
    }

    public static func hasMermaid(_ source: String) -> Bool {
        guard source.localizedCaseInsensitiveContains("mermaid") else { return false }
        return blocks(source).contains { block in
            if case .code(let code, let language) = block,
               isMermaidLanguage(language),
               !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                return true
            }
            return false
        }
    }

    /// Splits parsed Markdown into prose runs and top-level Mermaid diagram blocks.
    public static func segments(_ source: String) -> [MarkdownSegment] {
        var result: [MarkdownSegment] = []
        var pending: [MarkdownBlock] = []
        for block in blocks(source) {
            if case .code(let code, let language) = block,
               isMermaidLanguage(language),
               !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                if !pending.isEmpty {
                    result.append(.blocks(pending))
                    pending.removeAll(keepingCapacity: true)
                }
                result.append(.mermaid(code))
            } else {
                pending.append(block)
            }
        }
        if !pending.isEmpty {
            result.append(.blocks(pending))
        }
        return result
    }

    /// The first line of a comment as plain text, for one-line summaries. Images are left out, not described, as
    /// they are on GitHub: bots lead with badges.
    public static func excerpt(_ source: String) -> String {
        if let cached = excerptCache.object(forKey: source as NSString) { return cached as String }
        let stripped =
            imageRegex?.stringByReplacingMatches(
                in: source, range: NSRange(source.startIndex..., in: source), withTemplate: "") ?? source
        var result = ""
        for block in blocks(stripped) {
            let line = plainText(block).split(separator: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .first { !$0.isEmpty }
            if let line {
                result = line.count > 200 ? String(line.prefix(200)) + "…" : line
                break
            }
        }
        excerptCache.setObject(result as NSString, forKey: source as NSString)
        return result
    }

    private static func plainText(_ block: MarkdownBlock) -> String {
        switch block {
        case .paragraph(let text), .heading(_, let text): String(text.characters)
        case .code(let code, _): code
        case .list(let list): list.items.flatMap(\.blocks).map(plainText).joined(separator: "\n")
        case .quote(let blocks): blocks.map(plainText).joined(separator: "\n")
        case .table(let table): table.rows.joined().map { String($0.characters) }.joined(separator: " ")
        case .rule: ""
        }
    }

    private static func parse(_ source: String) -> [MarkdownBlock] {
        let options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: false, interpretedSyntax: .full,
            failurePolicy: .returnPartiallyParsedIfPossible)
        guard let parsed = try? AttributedString(markdown: source, options: options) else {
            let text = htmlText(source)
            return text.isEmpty ? [] : [.paragraph(AttributedString(text))]
        }
        let root = Node(kind: nil, identity: 0)
        for run in parsed.runs {
            var node = root
            if let intent = run.presentationIntent {
                for component in intent.components.reversed() {
                    if let last = node.children.last, last.identity == component.identity {
                        node = last
                    } else {
                        let child = Node(kind: component.kind, identity: component.identity)
                        node.children.append(child)
                        node = child
                    }
                }
            } else if let last = root.children.last, last.kind == nil {
                node = last
            } else {
                let html = Node(kind: nil, identity: -1)
                root.children.append(html)
                node = html
            }
            node.text.append(inlineText(parsed[run.range], run.inlinePresentationIntent))
        }
        return blocks(root.children)
    }

    /// GitHub breaks lines where the source does, and shows inline HTML as text.
    private static func inlineText(
        _ slice: AttributedSubstring, _ intent: InlinePresentationIntent?
    ) -> AttributedString {
        guard let intent else { return AttributedString(slice) }
        if intent.contains(.softBreak) { return AttributedString("\n") }
        if intent.contains(.inlineHTML) { return AttributedString(htmlText(String(slice.characters))) }
        return AttributedString(slice)
    }

    private static func htmlText(_ html: String) -> String {
        var text = replacing("<!--.*?-->", in: html, with: "")
        text = replacing("<br\\s*/?>", in: text, with: "\n")
        text = replacing("<img[^>]*?alt=\"([^\"]*)\"[^>]*>", in: text, with: " $1 ")
        text = replacing("</?[A-Za-z][^>]*>", in: text, with: "")
        for (entity, character) in [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'")] {
            text = text.replacingOccurrences(of: entity, with: character)
        }
        text = text.replacingOccurrences(of: "&amp;", with: "&")
        return replacing("[ \\t]{2,}", in: text, with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func trimmed(_ text: AttributedString) -> AttributedString {
        let characters = text.characters
        guard let first = characters.firstIndex(where: { !$0.isWhitespace }),
              let last = characters.lastIndex(where: { !$0.isWhitespace })
        else { return AttributedString() }
        return AttributedString(text[first...last])
    }

    private static func blocks(_ nodes: [Node]) -> [MarkdownBlock] {
        nodes.flatMap { node -> [MarkdownBlock] in
            if let block = block(node) { return [block] }
            return node.kind == nil ? [] : blocks(node.children)
        }
    }

    /// The block a node makes, or nil to take its children's blocks.
    private static func block(_ node: Node) -> MarkdownBlock? {
        guard let kind = node.kind else {
            let text = htmlText(String(node.text.characters))
            return text.isEmpty ? nil : .paragraph(AttributedString(text))
        }
        switch kind {
        case .paragraph:
            let text = trimmed(node.text)
            return text.characters.isEmpty ? nil : .paragraph(text)
        case .header(let level):
            let text = trimmed(node.text)
            return text.characters.isEmpty ? nil : .heading(level: level, text)
        case .codeBlock(let language):
            var code = String(node.text.characters)
            if code.hasSuffix("\n") { code.removeLast() }
            return .code(code, language: language.flatMap { $0.isEmpty ? nil : $0 })
        case .thematicBreak:
            return .rule
        case .blockQuote:
            let blocks = blocks(node.children)
            return blocks.isEmpty ? nil : .quote(blocks)
        case .orderedList, .unorderedList:
            let items = node.children.enumerated().map { index, child in
                if case .listItem(let ordinal) = child.kind { return listItem(child, number: ordinal) }
                return listItem(child, number: index + 1)
            }
            let ordered = if case .orderedList = kind { true } else { false }
            return .list(MarkdownList(ordered: ordered, items: items))
        case .table(let columns):
            let alignments: [MarkdownTable.Alignment] = columns.map {
                switch $0.alignment {
                case .center: .center
                case .right: .trailing
                default: .leading
                }
            }
            // An empty cell has no text, so no node of its own; each cell says which column it fills.
            let rows = node.children.map { row in
                var cells = Array(repeating: AttributedString(), count: alignments.count)
                for cell in row.children {
                    if case .tableCell(let column) = cell.kind, cells.indices.contains(column) {
                        cells[column] = trimmed(cell.text)
                    }
                }
                return cells
            }
            return rows.isEmpty ? nil : .table(MarkdownTable(alignments: alignments, rows: rows))
        default:
            return nil
        }
    }

    /// GitHub's task lists: an item that starts with `[ ]` or `[x]`.
    private static func listItem(_ node: Node, number: Int) -> MarkdownListItem {
        var blocks = blocks(node.children)
        var checked: Bool?
        if case .paragraph(let text) = blocks.first {
            let start = String(text.characters.prefix(4))
            if start == "[ ] " || start.lowercased() == "[x] " {
                checked = start != "[ ] "
                let rest = text.characters.index(text.startIndex, offsetBy: 4)
                blocks[0] = .paragraph(AttributedString(text[rest...]))
            }
        }
        return MarkdownListItem(number: number, checked: checked, blocks: blocks)
    }
}
