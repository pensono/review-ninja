import Foundation

/// Explicit display width (in points) parsed from an HTML `<img width="...">` attribute.
public enum MarkdownImageWidthKey: AttributedStringKey {
    public typealias Value = Double
    public static let name = "ReviewNinja.markdownImageWidth"
}

/// Explicit display height (in points) parsed from an HTML `<img height="...">` attribute.
public enum MarkdownImageHeightKey: AttributedStringKey {
    public typealias Value = Double
    public static let name = "ReviewNinja.markdownImageHeight"
}

/// Dark-mode image URL from `<picture><source media="(prefers-color-scheme: dark)" srcset="...">`.
public enum MarkdownImageDarkURLKey: AttributedStringKey {
    public typealias Value = URL
    public static let name = "ReviewNinja.markdownImageDarkURL"
}

/// Light-mode image URL from `<picture><source media="(prefers-color-scheme: light)" srcset="...">`.
public enum MarkdownImageLightURLKey: AttributedStringKey {
    public typealias Value = URL
    public static let name = "ReviewNinja.markdownImageLightURL"
}

/// Horizontal alignment hint parsed from an HTML `<img align="...">` attribute (e.g. `"right"`).
public enum MarkdownImageAlignKey: AttributedStringKey {
    public typealias Value = String
    public static let name = "ReviewNinja.markdownImageAlign"
}

/// Marks text inside an HTML `<sub>...</sub>` element.
public enum MarkdownSubscriptKey: AttributedStringKey {
    public typealias Value = Bool
    public static let name = "ReviewNinja.markdownSubscript"
}

/// Marks text inside an HTML `<sup>...</sup>` element.
public enum MarkdownSuperscriptKey: AttributedStringKey {
    public typealias Value = Bool
    public static let name = "ReviewNinja.markdownSuperscript"
}

/// Maps raw Markdown image URLs (such as private GitHub `user-attachments` or relative repo paths)
/// to the signed/resolved URLs GitHub emits in `bodyHTML`.
public final class MarkdownImageMap: @unchecked Sendable {
    public static let shared = MarkdownImageMap()

    private let lock = NSLock()
    private var resolvedByRaw: [String: URL] = [:]

    public init() {}

    public func resolvedURL(for raw: URL) -> URL {
        lock.lock()
        defer { lock.unlock() }
        return resolvedByRaw[raw.absoluteString] ?? raw
    }

    public func register(body: String, bodyHTML: String?) {
        guard let bodyHTML, bodyHTML.contains("<img") || bodyHTML.contains("<source") else { return }
        let pairs = Self.match(body: body, bodyHTML: bodyHTML)
        guard !pairs.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        if resolvedByRaw.count > 2000 {
            resolvedByRaw.removeAll(keepingCapacity: true)
        }
        for (raw, resolved) in pairs {
            resolvedByRaw[raw] = resolved
        }
    }

    /// Pairs raw image URLs in `body` with their resolved `<img src="...">` URLs from GitHub's `bodyHTML`.
    public static func match(body: String, bodyHTML: String) -> [(raw: String, resolved: URL)] {
        let rawImages = Markdown.extractRawImageURLs(in: body)
        guard !rawImages.isEmpty else { return [] }
        let htmlImages = extractHTMLImages(in: bodyHTML)
        guard !htmlImages.isEmpty else { return [] }

        var result: [(String, URL)] = []
        var usedHTML = Set<Int>()
        var unmatchedRaw: [String] = []

        // 1. Exact match via `data-canonical-src` (GitHub Camo proxy) or identical URL.
        for raw in rawImages {
            if let idx = htmlImages.indices.first(where: {
                !usedHTML.contains($0) && (htmlImages[$0].canonical == raw || htmlImages[$0].src.absoluteString == raw)
            }) {
                usedHTML.insert(idx)
                if htmlImages[idx].src.absoluteString != raw {
                    result.append((raw, htmlImages[idx].src))
                }
            } else {
                unmatchedRaw.append(raw)
            }
        }

        // 2. Match by asset UUID / filename token (e.g. `user-attachments/assets/<uuid>`).
        var stillUnmatched: [String] = []
        for raw in unmatchedRaw {
            let token = assetToken(of: raw)
            if let token,
               let idx = htmlImages.indices.first(where: {
                   !usedHTML.contains($0) && htmlImages[$0].src.absoluteString.contains(token)
               })
            {
                usedHTML.insert(idx)
                result.append((raw, htmlImages[idx].src))
            } else {
                stillUnmatched.append(raw)
            }
        }

        // 3. Positional fallback for remaining GitHub-hosted/relative images (e.g. private attachments).
        let remainingHTML = htmlImages.indices.filter { !usedHTML.contains($0) }.map { htmlImages[$0] }
        if !stillUnmatched.isEmpty, stillUnmatched.count == remainingHTML.count {
            for (raw, html) in zip(stillUnmatched, remainingHTML) {
                result.append((raw, html.src))
            }
        }
        return result
    }

    private struct HTMLImage {
        let src: URL
        let canonical: String?
    }

    private static let imgOrSourceTagRegex = try! NSRegularExpression(
        pattern: #"<(img|source)\b([^>]*)>"#, options: [.caseInsensitive, .dotMatchesLineSeparators])

    private static func extractHTMLImages(in html: String) -> [HTMLImage] {
        let range = NSRange(html.startIndex..., in: html)
        var out: [HTMLImage] = []
        for match in imgOrSourceTagRegex.matches(in: html, range: range) {
            guard let tagRange = Range(match.range(at: 1), in: html),
                  let attrsRange = Range(match.range(at: 2), in: html)
            else { continue }
            let tag = html[tagRange].lowercased()
            let attrs = String(html[attrsRange])
            if tag == "img" {
                let classAttr = htmlAttribute("class", in: attrs) ?? ""
                if classAttr.contains("emoji") { continue }
                guard let srcStr = htmlAttribute("src", in: attrs).map(decodeEntities),
                      !srcStr.contains("githubassets.com/images/icons/emoji/"),
                      let src = URL(string: srcStr)
                else { continue }
                let canonical = htmlAttribute("data-canonical-src", in: attrs).map(decodeEntities)
                out.append(HTMLImage(src: src, canonical: canonical))
            } else if let srcset = htmlAttribute("srcset", in: attrs).map(decodeEntities),
                      let firstURL = firstSrcsetURL(from: srcset),
                      let src = URL(string: firstURL)
            {
                let canonical = htmlAttribute("data-canonical-src", in: attrs).map(decodeEntities)
                out.append(HTMLImage(src: src, canonical: canonical))
            }
        }
        return out
    }

    private static func assetToken(of url: String) -> String? {
        let clean = url.split(separator: "?").first.map(String.init) ?? url
        let last = clean.split(separator: "/").last.map(String.init) ?? ""
        return last.count >= 8 ? last : nil
    }
}

/// Remembers whether GitHub resolved `#123` / `owner/repo#123` references in `bodyHTML` to
/// pull requests (`/pull/123`) or issues (`/issues/123`), and auto-links references in plain Markdown text.
public final class MarkdownReferenceMap: @unchecked Sendable {
    public static let shared = MarkdownReferenceMap()

    private let lock = NSLock()
    private var urlsByKey: [String: URL] = [:]

    public init() {}

    private static func key(owner: String, repo: String, number: Int) -> String {
        "\(owner.lowercased())/\(repo.lowercased())#\(number)"
    }

    public func url(owner: String, repo: String, number: Int) -> URL? {
        let k = Self.key(owner: owner, repo: repo, number: number)
        lock.lock()
        defer { lock.unlock() }
        return urlsByKey[k]
    }

    public func register(url: URL?) {
        guard let url, let parsed = Self.parseIssueOrPullURL(url) else { return }
        let k = Self.key(owner: parsed.owner, repo: parsed.repo, number: parsed.number)
        lock.lock()
        defer { lock.unlock() }
        if urlsByKey.count > 4000 {
            urlsByKey.removeAll(keepingCapacity: true)
        }
        urlsByKey[k] = url
    }

    public func register(bodyHTML: String?) {
        guard let bodyHTML, bodyHTML.contains("github.com/") else { return }
        let extracted = Self.extractLinks(in: bodyHTML)
        guard !extracted.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        if urlsByKey.count > 4000 {
            urlsByKey.removeAll(keepingCapacity: true)
        }
        for item in extracted {
            urlsByKey[Self.key(owner: item.owner, repo: item.repo, number: item.number)] = item.url
        }
    }

    private static let hrefRegex = try! NSRegularExpression(
        pattern: #"href="(https?://(?:www\.)?github\.com/([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)/(pull|issues)/([0-9]+))/?""#,
        options: [.caseInsensitive]
    )

    static func extractLinks(in html: String) -> [(owner: String, repo: String, number: Int, url: URL)] {
        let range = NSRange(html.startIndex..., in: html)
        var out: [(String, String, Int, URL)] = []
        for match in hrefRegex.matches(in: html, range: range) {
            guard let urlRange = Range(match.range(at: 1), in: html),
                  let ownerRange = Range(match.range(at: 2), in: html),
                  let repoRange = Range(match.range(at: 3), in: html),
                  let numRange = Range(match.range(at: 5), in: html),
                  let number = Int(html[numRange]), number > 0,
                  let url = URL(string: String(html[urlRange]))
            else { continue }
            out.append((String(html[ownerRange]), String(html[repoRange]), number, url))
        }
        return out
    }

    private static func parseIssueOrPullURL(_ url: URL) -> (owner: String, repo: String, number: Int)? {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host?.lowercased(), host == "github.com" || host == "www.github.com",
              url.fragment == nil,
              url.query == nil
        else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard parts.count == 4,
              parts[2] == "pull" || parts[2] == "issues",
              let number = Int(parts[3]), number > 0
        else { return nil }
        return (parts[0], parts[1], number)
    }

    /// Matches bare GitHub PR URLs, `owner/repo#123`, or `#123` inside plain (non-code, non-link) text.
    private static let referenceRegex = try! NSRegularExpression(
        pattern: #"(https?://(?:www\.)?github\.com/([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)/pull/([0-9]+)/?)(?![A-Za-z0-9_/#?])|(?<![A-Za-z0-9_./&#])([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)#([0-9]+)\b|(?<![A-Za-z0-9_/#&])#([0-9]+)\b"#
    )

    /// Splits a plain text run into unlinked and linked segments for PR/issue references.
    public static func linkSegments(
        in text: String,
        defaultRepo: RepoRef?,
        lookup: ((String, String, Int) -> URL?)? = nil
    ) -> [(text: String, url: URL?)] {
        guard text.contains("#") || text.contains("github.com/") else {
            return [(text, nil)]
        }
        let resolve = lookup ?? { owner, repo, number in
            MarkdownReferenceMap.shared.url(owner: owner, repo: repo, number: number)
        }
        let nsRange = NSRange(text.startIndex..., in: text)
        let matches = referenceRegex.matches(in: text, range: nsRange)
        guard !matches.isEmpty else { return [(text, nil)] }

        var segments: [(String, URL?)] = []
        var cursor = text.startIndex

        for match in matches {
            guard let fullRange = Range(match.range, in: text) else { continue }
            let targetURL: URL?

            if let urlRange = Range(match.range(at: 1), in: text) {
                targetURL = URL(string: String(text[urlRange]))
            } else if let ownerRange = Range(match.range(at: 5), in: text),
                      let repoRange = Range(match.range(at: 6), in: text),
                      let numRange = Range(match.range(at: 7), in: text),
                      let number = Int(text[numRange]), number > 0
            {
                let owner = String(text[ownerRange])
                let repo = String(text[repoRange])
                targetURL = resolve(owner, repo, number)
                    ?? URL(string: "https://github.com/\(owner)/\(repo)/pull/\(number)")
            } else if let numRange = Range(match.range(at: 8), in: text),
                      let defaultRepo,
                      let number = Int(text[numRange]), number > 0
            {
                targetURL = resolve(defaultRepo.owner, defaultRepo.repo, number)
                    ?? URL(string: "https://github.com/\(defaultRepo.owner)/\(defaultRepo.repo)/pull/\(number)")
            } else {
                targetURL = nil
            }

            guard let targetURL else { continue }
            if cursor < fullRange.lowerBound {
                segments.append((String(text[cursor..<fullRange.lowerBound]), nil))
            }
            segments.append((String(text[fullRange]), targetURL))
            cursor = fullRange.upperBound
        }

        if cursor < text.endIndex {
            segments.append((String(text[cursor...]), nil))
        }
        return segments.isEmpty ? [(text, nil)] : segments
    }
}

/// A block of GitHub-flavored Markdown. Text keeps Foundation's inline
/// attributes (emphasis, code spans, images and links) for the view to style.
public indirect enum MarkdownBlock: Hashable {
    case paragraph(AttributedString)
    case heading(level: Int, AttributedString)
    case code(String, language: String?)
    case list(MarkdownList)
    case quote([MarkdownBlock])
    case table(MarkdownTable)
    case details(summary: [MarkdownBlock], open: Bool, blocks: [MarkdownBlock])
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

private struct ParsedImage {
    let url: URL
    let darkURL: URL?
    let lightURL: URL?
    let alt: String
    let link: URL?
    let width: Double?
    let height: Double?
    let align: String?
}

private func firstSrcsetURL(from srcset: String) -> String? {
    let firstCandidate = srcset.split(separator: ",", maxSplits: 1).first?
        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    guard !firstCandidate.isEmpty else { return nil }
    return firstCandidate.split(whereSeparator: \.isWhitespace).first.map(String.init)
}

private func replacing(_ pattern: String, in text: String, with template: String) -> String {
    guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else {
        return text
    }
    return regex.stringByReplacingMatches(
        in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
}

private func decodeEntities(_ text: String) -> String {
    var out = text
    for (entity, character) in [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'")] {
        out = out.replacingOccurrences(of: entity, with: character)
    }
    return out.replacingOccurrences(of: "&amp;", with: "&")
}

private func htmlAttribute(_ name: String, in attrs: String) -> String? {
    let pattern = #"(?:^|\s)"# + NSRegularExpression.escapedPattern(for: name)
        + #"\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+))"#
    guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
          let match = regex.firstMatch(in: attrs, range: NSRange(attrs.startIndex..., in: attrs))
    else { return nil }
    for group in 1...3 {
        if let range = Range(match.range(at: group), in: attrs) {
            return String(attrs[range])
        }
    }
    return nil
}

/// Turns GitHub-flavored Markdown into blocks to lay out. Embedded HTML is
/// reduced to its text, while Markdown and HTML images keep their URLs and optional links/widths.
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

    private static let tokenStart: Character = "\u{E000}"
    private static let tokenEnd: Character = "\u{E001}"
    private static let subStart: Character = "\u{E002}"
    private static let subEnd: Character = "\u{E003}"
    private static let supStart: Character = "\u{E004}"
    private static let supEnd: Character = "\u{E005}"
    private static let lineBreakToken: Character = "\u{E006}"

    // Matches (outside code) HTML linked images (including <picture> and optional <sup>/<sub> wrappers),
    // HTML <picture> elements, HTML <img> tags, Markdown linked images, and Markdown images.
    private static let combinedImageRegex = try! NSRegularExpression(
        pattern: #"""
        <a\b([^>]*)>\s*(?:<(?:sup|sub)\b[^>]*>\s*)?(?:<picture\b[^>]*>([\s\S]*?)</picture>|<img\b([^>]*)/?>)(?:\s*</(?:sup|sub)>)?\s*</a>
        |
        <picture\b[^>]*>([\s\S]*?)</picture>
        |
        <img\b([^>]*)/?>
        |
        \[!\[([^\]]*)\]\(([^)\s]+)(?:\s+(?:"[^"]*"|'[^']*'))?\)\]\(([^)\s]+)(?:\s+(?:"[^"]*"|'[^']*'))?\)
        |
        !\[([^\]]*)\]\(([^)\s]+)(?:\s+(?:"[^"]*"|'[^']*'))?\)
        """#,
        options: [.caseInsensitive, .allowCommentsAndWhitespace]
    )

    private static let pictureSourceRegex = try! NSRegularExpression(
        pattern: #"<source\b([^>]*)>"#, options: [.caseInsensitive, .dotMatchesLineSeparators])

    private static let pictureImgRegex = try! NSRegularExpression(
        pattern: #"<img\b([^>]*)/?>"#, options: [.caseInsensitive, .dotMatchesLineSeparators])

    private static let detailsTagRegex = try! NSRegularExpression(
        pattern: #"<details\b([^>]*)>|</details\s*>"#, options: [.caseInsensitive, .dotMatchesLineSeparators])

    private static let summaryTagRegex = try! NSRegularExpression(
        pattern: #"<summary\b[^>]*>([\s\S]*?)</summary\s*>"#, options: [.caseInsensitive])

    private static let htmlCommentRegex = try! NSRegularExpression(
        pattern: #"<!--[\s\S]*?-->"#)

    private static let htmlHRRegex = try! NSRegularExpression(
        pattern: #"<hr\b[^>]*/?>"#, options: [.caseInsensitive])

    private static let htmlHeadingRegex = try! NSRegularExpression(
        pattern: #"<h([1-6])\b[^>]*>([\s\S]*?)</h\1\s*>"#, options: [.caseInsensitive])

    private static let htmlBRRegex = try! NSRegularExpression(
        pattern: #"<br\s*/?>"#, options: [.caseInsensitive])

    private static let htmlAnchorRegex = try! NSRegularExpression(
        pattern: #"<a\b([^>]*)>([^\n]*?)</a>"#, options: [.caseInsensitive])

    private static let htmlStrongRegex = try! NSRegularExpression(
        pattern: #"<(strong|b)\b[^>]*>([^\n]*?)</\1\s*>"#, options: [.caseInsensitive])

    private static let htmlEmphasisRegex = try! NSRegularExpression(
        pattern: #"<(em|i)\b[^>]*>([^\n]*?)</\1\s*>"#, options: [.caseInsensitive])

    private static let htmlCodeRegex = try! NSRegularExpression(
        pattern: #"<code\b[^>]*>([^\n`]*?)</code>"#, options: [.caseInsensitive])

    private static let htmlStrikeRegex = try! NSRegularExpression(
        pattern: #"<(del|s|strike)\b[^>]*>([^\n]*?)</\1\s*>"#, options: [.caseInsensitive])

    private static let htmlSubOpenRegex = try! NSRegularExpression(
        pattern: #"<sub\b[^>]*>"#, options: [.caseInsensitive])

    private static let htmlSubCloseRegex = try! NSRegularExpression(
        pattern: #"</sub\s*>"#, options: [.caseInsensitive])

    private static let htmlSupOpenRegex = try! NSRegularExpression(
        pattern: #"<sup\b[^>]*>"#, options: [.caseInsensitive])

    private static let htmlSupCloseRegex = try! NSRegularExpression(
        pattern: #"</sup\s*>"#, options: [.caseInsensitive])

    private static let htmlBlockWrapperRegex = try! NSRegularExpression(
        pattern: #"</?(?:div|p|center|section|article|header|footer)\b[^>]*>"#, options: [.caseInsensitive])

    private static let htmlInlineWrapperRegex = try! NSRegularExpression(
        pattern: #"</?(?:relative-time|time|span|kbd|small|mark|ins)\b[^>]*>"#, options: [.caseInsensitive])

    private static let tokenRegex = try! NSRegularExpression(pattern: "\u{E000}RNIMG(\\d+)\u{E001}")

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
        return containsMermaid(blocks(source))
    }

    private static func containsMermaid(_ blocks: [MarkdownBlock]) -> Bool {
        blocks.contains { block in
            switch block {
            case .code(let code, let language):
                return isMermaidLanguage(language) && !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            case .quote(let nested):
                return containsMermaid(nested)
            case .details(let summary, _, let nested):
                return containsMermaid(summary) || containsMermaid(nested)
            case .list(let list):
                return list.items.contains { containsMermaid($0.blocks) }
            default:
                return false
            }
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

    /// Extracts raw image URL strings in document order (outside code blocks/spans) for `MarkdownImageMap`.
    static func extractRawImageURLs(in source: String) -> [String] {
        let (_, images) = tokenizeImages(in: source)
        var urls: [String] = []
        var seen = Set<String>()
        for image in images {
            for candidate in [image.darkURL, image.lightURL, image.url].compactMap({ $0?.absoluteString }) {
                if seen.insert(candidate).inserted {
                    urls.append(candidate)
                }
            }
        }
        return urls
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
        case .details(let summary, _, let blocks):
            (summary + blocks).map(plainText).joined(separator: "\n")
        case .table(let table): table.rows.joined().map { String($0.characters) }.joined(separator: " ")
        case .rule: ""
        }
    }

    private static func parse(_ source: String) -> [MarkdownBlock] {
        guard source.localizedCaseInsensitiveContains("<details") else {
            return parseChunk(source)
        }
        let ns = source as NSString
        let codeRanges = findCodeRanges(in: source)
        let matches = detailsTagRegex.matches(in: source, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return parseChunk(source) }

        var result: [MarkdownBlock] = []
        var cursor = 0
        var depth = 0
        var outerOpenAttrs = ""
        var outerBodyStart = 0

        for match in matches {
            guard !overlapsCode(match.range, in: codeRanges) else { continue }
            let tag = ns.substring(with: match.range)
            let isClosing = tag.lowercased().hasPrefix("</details")

            if !isClosing {
                if depth == 0 {
                    if match.range.location > cursor {
                        let before = ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
                        result.append(contentsOf: parseChunk(before))
                    }
                    outerOpenAttrs = match.range(at: 1).location != NSNotFound
                        ? ns.substring(with: match.range(at: 1))
                        : ""
                    outerBodyStart = match.range.location + match.range.length
                }
                depth += 1
            } else if depth > 0 {
                depth -= 1
                if depth == 0 {
                    let bodyLen = max(match.range.location - outerBodyStart, 0)
                    let inner = ns.substring(with: NSRange(location: outerBodyStart, length: bodyLen))
                    result.append(parseDetails(attrs: outerOpenAttrs, inner: inner))
                    cursor = match.range.location + match.range.length
                }
            }
        }

        if depth > 0 {
            let bodyLen = max(ns.length - outerBodyStart, 0)
            let inner = ns.substring(with: NSRange(location: outerBodyStart, length: bodyLen))
            result.append(parseDetails(attrs: outerOpenAttrs, inner: inner))
        } else if cursor < ns.length {
            let tail = ns.substring(with: NSRange(location: cursor, length: ns.length - cursor))
            result.append(contentsOf: parseChunk(tail))
        }

        return result
    }

    private static func parseDetails(attrs: String, inner: String) -> MarkdownBlock {
        let isOpen = attrs.range(of: #"(?:^|\s)open(?:\s*=|\s|$)"#, options: [.regularExpression, .caseInsensitive]) != nil
        let ns = inner as NSString
        let codeRanges = findCodeRanges(in: inner)

        var summarySource: String?
        var bodySource = inner
        for match in summaryTagRegex.matches(in: inner, range: NSRange(location: 0, length: ns.length)) {
            guard !overlapsCode(match.range, in: codeRanges) else { continue }
            if match.range(at: 1).location != NSNotFound {
                summarySource = ns.substring(with: match.range(at: 1))
            }
            let before = ns.substring(with: NSRange(location: 0, length: match.range.location))
            let afterLoc = match.range.location + match.range.length
            let after = ns.substring(with: NSRange(location: afterLoc, length: max(ns.length - afterLoc, 0)))
            bodySource = before + "\n" + after
            break
        }

        let summaryBlocks: [MarkdownBlock]
        if let summarySource {
            let parsed = parseChunk(summarySource)
            summaryBlocks = parsed.isEmpty ? [.paragraph(AttributedString("Details"))] : parsed
        } else {
            summaryBlocks = [.paragraph(AttributedString("Details"))]
        }
        let bodyBlocks = parse(bodySource)
        return .details(summary: summaryBlocks, open: isOpen, blocks: bodyBlocks)
    }

    private static func parseChunk(_ source: String) -> [MarkdownBlock] {
        let (withImages, images) = tokenizeImages(in: source)
        let prepared = preprocessHTML(in: withImages)
        let options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: false, interpretedSyntax: .full,
            failurePolicy: .returnPartiallyParsedIfPossible)
        guard let parsed = try? AttributedString(markdown: prepared, options: options) else {
            let text = htmlText(prepared)
            return text.isEmpty ? [] : [.paragraph(hydrateInline(in: AttributedString(text), images: images))]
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
        let parsedBlocks = blocks(root.children)
        let needsHydration = !images.isEmpty
            || prepared.contains(subStart)
            || prepared.contains(subEnd)
            || prepared.contains(supStart)
            || prepared.contains(supEnd)
            || prepared.contains(lineBreakToken)
        return needsHydration ? parsedBlocks.compactMap { hydrateBlock($0, images: images) } : parsedBlocks
    }

    // MARK: - HTML preprocessing (outside code blocks & inline code)

    private static func preprocessHTML(in source: String) -> String {
        guard source.contains("<") else { return source }
        let ns = source as NSString
        let codeRanges = findCodeRanges(in: source)
        guard !codeRanges.isEmpty else {
            return transformHTMLFragment(source)
        }

        var output = ""
        var cursor = 0
        for codeRange in codeRanges {
            if codeRange.location > cursor {
                let segment = ns.substring(with: NSRange(location: cursor, length: codeRange.location - cursor))
                output += transformHTMLFragment(segment)
            }
            output += ns.substring(with: codeRange)
            cursor = codeRange.location + codeRange.length
        }
        if cursor < ns.length {
            let tail = ns.substring(with: NSRange(location: cursor, length: ns.length - cursor))
            output += transformHTMLFragment(tail)
        }
        return output
    }

    private static func transformHTMLFragment(_ input: String) -> String {
        guard input.contains("<") else { return input }
        var text = input

        // 1. Strip HTML comments.
        if text.contains("<!--") {
            text = htmlCommentRegex.stringByReplacingMatches(
                in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
        }

        // 2. Horizontal rules.
        if text.localizedCaseInsensitiveContains("<hr") {
            text = htmlHRRegex.stringByReplacingMatches(
                in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "\n\n---\n\n")
        }

        // 3. HTML headings <h1>..<h6> -> Markdown ATX headings.
        text = replaceRegex(htmlHeadingRegex, in: text) { ns, match in
            let levelStr = ns.substring(with: match.range(at: 1))
            let inner = ns.substring(with: match.range(at: 2))
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let level = Int(levelStr), !inner.isEmpty else { return "" }
            return "\n\n" + String(repeating: "#", count: level) + " " + inner + "\n\n"
        }

        // 4. <br> -> private-use token so table rows stay intact until hydration.
        if text.localizedCaseInsensitiveContains("<br") {
            text = htmlBRRegex.stringByReplacingMatches(
                in: text, range: NSRange(text.startIndex..., in: text), withTemplate: String(lineBreakToken))
        }

        // 5. Inline <a href="...">text</a> -> Markdown link.
        if text.localizedCaseInsensitiveContains("<a") {
            text = replaceRegex(htmlAnchorRegex, in: text) { ns, match in
                let attrs = ns.substring(with: match.range(at: 1))
                let inner = ns.substring(with: match.range(at: 2))
                guard let href = htmlAttribute("href", in: attrs).map(decodeEntities),
                      !href.isEmpty
                else { return inner }
                let safeHref = href.replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29")
                let label = inner.trimmingCharacters(in: .whitespaces)
                guard !label.isEmpty else { return "" }
                return "[\(label)](\(safeHref))"
            }
        }

        // 6. Inline formatting tags.
        text = replaceInlineMarker(htmlStrongRegex, in: text, delimiter: "**", contentGroup: 2)
        text = replaceInlineMarker(htmlEmphasisRegex, in: text, delimiter: "*", contentGroup: 2)
        text = replaceInlineMarker(htmlStrikeRegex, in: text, delimiter: "~~", contentGroup: 2)
        text = replaceInlineMarker(htmlCodeRegex, in: text, delimiter: "`", contentGroup: 1)

        // 7. <sub> / <sup> -> private-use tokens (preserving Markdown links & images inside).
        if text.localizedCaseInsensitiveContains("<sub") || text.localizedCaseInsensitiveContains("</sub") {
            text = htmlSubOpenRegex.stringByReplacingMatches(
                in: text, range: NSRange(text.startIndex..., in: text), withTemplate: String(subStart))
            text = htmlSubCloseRegex.stringByReplacingMatches(
                in: text, range: NSRange(text.startIndex..., in: text), withTemplate: String(subEnd))
        }
        if text.localizedCaseInsensitiveContains("<sup") || text.localizedCaseInsensitiveContains("</sup") {
            text = htmlSupOpenRegex.stringByReplacingMatches(
                in: text, range: NSRange(text.startIndex..., in: text), withTemplate: String(supStart))
            text = htmlSupCloseRegex.stringByReplacingMatches(
                in: text, range: NSRange(text.startIndex..., in: text), withTemplate: String(supEnd))
        }

        // 8. Unwrap structural container tags so inner Markdown parses normally.
        text = htmlBlockWrapperRegex.stringByReplacingMatches(
            in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "\n\n")
        text = htmlInlineWrapperRegex.stringByReplacingMatches(
            in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")

        return text
    }

    private static func replaceRegex(
        _ regex: NSRegularExpression,
        in input: String,
        transform: (NSString, NSTextCheckingResult) -> String
    ) -> String {
        let ns = input as NSString
        let matches = regex.matches(in: input, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return input }
        var output = ""
        var cursor = 0
        for match in matches {
            guard match.range.location >= cursor else { continue }
            if match.range.location > cursor {
                output += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            }
            output += transform(ns, match)
            cursor = match.range.location + match.range.length
        }
        if cursor < ns.length {
            output += ns.substring(with: NSRange(location: cursor, length: ns.length - cursor))
        }
        return output
    }

    private static func replaceInlineMarker(
        _ regex: NSRegularExpression,
        in input: String,
        delimiter: String,
        contentGroup: Int
    ) -> String {
        replaceRegex(regex, in: input) { ns, match in
            let inner = ns.substring(with: match.range(at: contentGroup))
            let trimmed = inner.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return inner }
            let lead = inner.first?.isWhitespace == true ? " " : ""
            let trail = inner.last?.isWhitespace == true ? " " : ""
            return "\(lead)\(delimiter)\(trimmed)\(delimiter)\(trail)"
        }
    }

    // MARK: - Image tokenization (outside code blocks & inline code)

    private static func tokenizeImages(in source: String) -> (String, [ParsedImage]) {
        guard source.contains("![")
            || source.localizedCaseInsensitiveContains("<img")
            || source.localizedCaseInsensitiveContains("<picture")
        else {
            return (source, [])
        }
        let ns = source as NSString
        let codeRanges = findCodeRanges(in: source)
        let matches = combinedImageRegex.matches(in: source, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return (source, []) }

        var images: [ParsedImage] = []
        var output = ""
        var cursor = 0

        for match in matches {
            let range = match.range
            guard range.location >= cursor, !overlapsCode(range, in: codeRanges) else { continue }
            guard let parsed = parseImageMatch(match, in: ns) else { continue }
            if range.location > cursor {
                output += ns.substring(with: NSRange(location: cursor, length: range.location - cursor))
            }
            let index = images.count
            images.append(parsed)
            output += "\(tokenStart)RNIMG\(index)\(tokenEnd)"
            cursor = range.location + range.length
        }

        if images.isEmpty { return (source, []) }
        if cursor < ns.length {
            output += ns.substring(with: NSRange(location: cursor, length: ns.length - cursor))
        }
        return (output, images)
    }

    private static func parseImageMatch(_ match: NSTextCheckingResult, in ns: NSString) -> ParsedImage? {
        func group(_ i: Int) -> String? {
            let r = match.range(at: i)
            return r.location != NSNotFound ? ns.substring(with: r) : nil
        }

        // Case 1: <a ...>(<picture>...</picture> | <img ...>)</a>
        if let aAttrs = group(1) {
            let base: ParsedImage?
            if let pictureInner = group(2) {
                base = parsePicture(pictureInner)
            } else if let imgAttrs = group(3) {
                base = parseHTMLImage(imgAttrs)
            } else {
                base = nil
            }
            guard let img = base else { return nil }
            let link = htmlAttribute("href", in: aAttrs).map(decodeEntities).flatMap(URL.init(string:))
            return ParsedImage(
                url: img.url,
                darkURL: img.darkURL,
                lightURL: img.lightURL,
                alt: img.alt,
                link: link,
                width: img.width,
                height: img.height,
                align: img.align
            )
        }
        // Case 2: <picture>...</picture>
        if let pictureInner = group(4) {
            return parsePicture(pictureInner)
        }
        // Case 3: <img ...>
        if let imgAttrs = group(5) {
            return parseHTMLImage(imgAttrs)
        }
        // Case 4: [![alt](img)](link)
        if let alt = group(6), let imgStr = group(7), let linkStr = group(8) {
            guard let url = URL(string: decodeEntities(imgStr)) else { return nil }
            let link = URL(string: decodeEntities(linkStr))
            return ParsedImage(
                url: url, darkURL: nil, lightURL: nil, alt: alt, link: link, width: nil, height: nil, align: nil)
        }
        // Case 5: ![alt](img)
        if let alt = group(9), let imgStr = group(10) {
            guard let url = URL(string: decodeEntities(imgStr)) else { return nil }
            return ParsedImage(
                url: url, darkURL: nil, lightURL: nil, alt: alt, link: nil, width: nil, height: nil, align: nil)
        }
        return nil
    }

    private static func parsePicture(_ inner: String) -> ParsedImage? {
        let ns = inner as NSString
        let range = NSRange(location: 0, length: ns.length)
        guard let imgMatch = pictureImgRegex.firstMatch(in: inner, range: range),
              imgMatch.range(at: 1).location != NSNotFound,
              let base = parseHTMLImage(ns.substring(with: imgMatch.range(at: 1)))
        else { return nil }

        var darkURL: URL?
        var lightURL: URL?
        for match in pictureSourceRegex.matches(in: inner, range: range) {
            guard match.range(at: 1).location != NSNotFound else { continue }
            let attrs = ns.substring(with: match.range(at: 1))
            guard let media = htmlAttribute("media", in: attrs)?.lowercased(),
                  media.contains("prefers-color-scheme"),
                  let srcset = htmlAttribute("srcset", in: attrs).map(decodeEntities),
                  let urlStr = firstSrcsetURL(from: srcset),
                  let url = URL(string: urlStr)
            else { continue }
            if media.contains("dark") && darkURL == nil {
                darkURL = url
            } else if media.contains("light") && lightURL == nil {
                lightURL = url
            }
        }

        return ParsedImage(
            url: base.url,
            darkURL: darkURL,
            lightURL: lightURL,
            alt: base.alt,
            link: base.link,
            width: base.width,
            height: base.height,
            align: base.align
        )
    }

    private static func parseHTMLImage(_ attrs: String) -> ParsedImage? {
        guard let src = htmlAttribute("src", in: attrs).map(decodeEntities),
              !src.isEmpty,
              let url = URL(string: src)
        else { return nil }
        let alt = htmlAttribute("alt", in: attrs).map(decodeEntities) ?? ""
        let width = parseHTMLDimension("width", in: attrs)
        let height = parseHTMLDimension("height", in: attrs)
        let align = htmlAttribute("align", in: attrs)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return ParsedImage(
            url: url,
            darkURL: nil,
            lightURL: nil,
            alt: alt,
            link: nil,
            width: width,
            height: height,
            align: align?.isEmpty == true ? nil : align
        )
    }

    private static func parseHTMLDimension(_ name: String, in attrs: String) -> Double? {
        htmlAttribute(name, in: attrs).flatMap { raw in
            let cleaned = raw.replacingOccurrences(of: "px", with: "", options: .caseInsensitive)
                .trimmingCharacters(in: .whitespaces)
            guard let val = Double(cleaned), val > 0 else { return nil }
            return val
        }
    }

    /// Finds UTF-16 ranges of fenced code blocks and inline code spans so image tokenization never touches code.
    private static func findCodeRanges(in source: String) -> [NSRange] {
        var ranges: [NSRange] = []
        let ns = source as NSString
        let total = ns.length
        var i = 0
        var atLineStart = true

        while i < total {
            let ch = ns.character(at: i)
            if atLineStart {
                // Skip up to 3 leading spaces before a fence.
                var j = i
                var spaces = 0
                while j < total, spaces < 3, ns.character(at: j) == 0x20 {
                    j += 1
                    spaces += 1
                }
                if j < total, ns.character(at: j) == 0x60 || ns.character(at: j) == 0x7E { // ` or ~
                    let fenceChar = ns.character(at: j)
                    var fenceLen = 0
                    while j + fenceLen < total, ns.character(at: j + fenceLen) == fenceChar {
                        fenceLen += 1
                    }
                    if fenceLen >= 3 {
                        let start = i
                        // Advance to end of opening line.
                        var k = j + fenceLen
                        while k < total, ns.character(at: k) != 0x0A { k += 1 }
                        if k < total { k += 1 }
                        // Find closing fence.
                        while k < total {
                            var linePos = k
                            var lead = 0
                            while linePos < total, lead < 3, ns.character(at: linePos) == 0x20 {
                                linePos += 1
                                lead += 1
                            }
                            var closeLen = 0
                            while linePos + closeLen < total, ns.character(at: linePos + closeLen) == fenceChar {
                                closeLen += 1
                            }
                            var rest = linePos + closeLen
                            var trailingOnly = true
                            while rest < total, ns.character(at: rest) != 0x0A {
                                let c = ns.character(at: rest)
                                if c != 0x20 && c != 0x09 && c != 0x0D { trailingOnly = false }
                                rest += 1
                            }
                            let lineEnd = rest < total ? rest + 1 : rest
                            if closeLen >= fenceLen && trailingOnly {
                                k = lineEnd
                                break
                            }
                            k = lineEnd
                        }
                        ranges.append(NSRange(location: start, length: k - start))
                        i = k
                        atLineStart = true
                        continue
                    }
                }
            }

            if ch == 0x60 { // Inline code span backticks
                let start = i
                var tickCount = 0
                while i + tickCount < total, ns.character(at: i + tickCount) == 0x60 {
                    tickCount += 1
                }
                var search = i + tickCount
                var foundEnd: Int?
                while search < total {
                    if ns.character(at: search) == 0x60 {
                        var run = 0
                        while search + run < total, ns.character(at: search + run) == 0x60 {
                            run += 1
                        }
                        if run == tickCount {
                            foundEnd = search + run
                            break
                        }
                        search += run
                    } else {
                        search += 1
                    }
                }
                if let end = foundEnd {
                    ranges.append(NSRange(location: start, length: end - start))
                    i = end
                    atLineStart = false
                    continue
                } else {
                    i += tickCount
                    atLineStart = false
                    continue
                }
            }

            atLineStart = (ch == 0x0A)
            i += 1
        }
        return ranges
    }

    private static func overlapsCode(_ range: NSRange, in codeRanges: [NSRange]) -> Bool {
        for code in codeRanges {
            if NSIntersectionRange(range, code).length > 0 { return true }
            if code.location > range.location + range.length { break }
        }
        return false
    }

    private static func hydrateBlock(_ block: MarkdownBlock, images: [ParsedImage]) -> MarkdownBlock? {
        switch block {
        case .paragraph(let text):
            let hydrated = trimmed(hydrateInline(in: text, images: images))
            return hydrated.characters.isEmpty ? nil : .paragraph(hydrated)
        case .heading(let level, let text):
            let hydrated = trimmed(hydrateInline(in: text, images: images))
            return hydrated.characters.isEmpty ? nil : .heading(level: level, hydrated)
        case .code, .rule:
            return block
        case .list(let list):
            return .list(MarkdownList(
                ordered: list.ordered,
                items: list.items.map { item in
                    MarkdownListItem(
                        number: item.number,
                        checked: item.checked,
                        blocks: item.blocks.compactMap { hydrateBlock($0, images: images) }
                    )
                }
            ))
        case .quote(let quoted):
            let hydrated = quoted.compactMap { hydrateBlock($0, images: images) }
            return hydrated.isEmpty ? nil : .quote(hydrated)
        case .details(let summary, let open, let blocks):
            return .details(
                summary: summary.compactMap { hydrateBlock($0, images: images) },
                open: open,
                blocks: blocks.compactMap { hydrateBlock($0, images: images) }
            )
        case .table(let table):
            return .table(MarkdownTable(
                alignments: table.alignments,
                rows: table.rows.map { row in row.map { trimmed(hydrateInline(in: $0, images: images)) } }
            ))
        }
    }

    private static let inlineTokenRegex = try! NSRegularExpression(
        pattern: "\u{E000}RNIMG(\\d+)\u{E001}|[\u{E002}\u{E003}\u{E004}\u{E005}\u{E006}]"
    )

    private static func hydrateInline(in text: AttributedString, images: [ParsedImage]) -> AttributedString {
        let plain = String(text.characters)
        guard plain.contains(tokenStart)
            || plain.contains(subStart) || plain.contains(subEnd)
            || plain.contains(supStart) || plain.contains(supEnd)
            || plain.contains(lineBreakToken)
        else { return text }

        var result = AttributedString()
        var subDepth = 0
        var supDepth = 0

        func applyScriptAttributes(_ attr: inout AttributedString) {
            if subDepth > 0 { attr[MarkdownSubscriptKey.self] = true }
            if supDepth > 0 { attr[MarkdownSuperscriptKey.self] = true }
        }

        for run in text.runs {
            let slice = text[run.range]
            let sliceStr = String(slice.characters)
            let hasTokens = sliceStr.contains(tokenStart)
                || sliceStr.contains(subStart) || sliceStr.contains(subEnd)
                || sliceStr.contains(supStart) || sliceStr.contains(supEnd)
                || sliceStr.contains(lineBreakToken)
            guard hasTokens else {
                var seg = AttributedString(slice)
                applyScriptAttributes(&seg)
                result.append(seg)
                continue
            }

            let ns = sliceStr as NSString
            let matches = inlineTokenRegex.matches(in: sliceStr, range: NSRange(location: 0, length: ns.length))
            var cursor = 0
            for match in matches {
                if match.range.location > cursor {
                    let prefix = ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
                    var seg = AttributedString(prefix)
                    seg.mergeAttributes(run.attributes)
                    applyScriptAttributes(&seg)
                    result.append(seg)
                }

                let token = ns.substring(with: match.range)
                if match.range(at: 1).location != NSNotFound,
                   let idx = Int(ns.substring(with: match.range(at: 1))),
                   images.indices.contains(idx)
                {
                    let img = images[idx]
                    var imgAttr = AttributedString(img.alt.isEmpty ? "\u{FFFC}" : img.alt)
                    imgAttr.mergeAttributes(run.attributes)
                    applyScriptAttributes(&imgAttr)
                    imgAttr.imageURL = img.url
                    if let darkURL = img.darkURL { imgAttr[MarkdownImageDarkURLKey.self] = darkURL }
                    if let lightURL = img.lightURL { imgAttr[MarkdownImageLightURLKey.self] = lightURL }
                    if let link = img.link { imgAttr.link = link }
                    if let width = img.width { imgAttr[MarkdownImageWidthKey.self] = width }
                    if let height = img.height { imgAttr[MarkdownImageHeightKey.self] = height }
                    if let align = img.align { imgAttr[MarkdownImageAlignKey.self] = align }
                    result.append(imgAttr)
                } else if token == String(subStart) {
                    subDepth += 1
                } else if token == String(subEnd) {
                    subDepth = max(subDepth - 1, 0)
                } else if token == String(supStart) {
                    supDepth += 1
                } else if token == String(supEnd) {
                    supDepth = max(supDepth - 1, 0)
                } else if token == String(lineBreakToken) {
                    var br = AttributedString("\n")
                    br.mergeAttributes(run.attributes)
                    applyScriptAttributes(&br)
                    result.append(br)
                }
                cursor = match.range.location + match.range.length
            }
            if cursor < ns.length {
                let tail = ns.substring(with: NSRange(location: cursor, length: ns.length - cursor))
                var seg = AttributedString(tail)
                seg.mergeAttributes(run.attributes)
                applyScriptAttributes(&seg)
                result.append(seg)
            }
        }
        return result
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
        text = decodeEntities(text)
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
