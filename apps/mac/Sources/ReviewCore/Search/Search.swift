import Foundation

/// What to look for. Shared by search across the repository and find within a file.
public struct SearchQuery: Hashable, Sendable {
    public var text: String
    public var matchCase: Bool
    public var wholeWord: Bool
    public var regex: Bool

    public init(text: String = "", matchCase: Bool = false, wholeWord: Bool = false, regex: Bool = false) {
        self.text = text
        self.matchCase = matchCase
        self.wholeWord = wholeWord
        self.regex = regex
    }
}

/// One line of search results. Ranges are in UTF-16 code units, like `NSString`.
public struct SearchLine: Hashable, Sendable {
    /// One-based line number in the file.
    public var number: Int
    /// The line, cut down around the first match when it is long and dedented with its neighbours.
    public var text: String
    /// Where `text` begins within the full line.
    public var offset: Int
    /// Matches within `text`. Empty for a line shown only as context.
    public var matches: [Range<Int>]
}

public struct SearchFileResult: Hashable, Sendable, Identifiable {
    public var path: String
    /// Matches in the file, including any not shown because the line was cut down.
    public var matchCount: Int
    /// Matching lines with their context, in order. A jump in `number` separates groups.
    public var lines: [SearchLine]

    public var id: String { path }
}

public struct SearchResults: Sendable {
    public var files: [SearchFileResult] = []
    public var matchCount = 0
    /// The match limit was reached, so some matches are missing.
    public var truncated = false
    /// Files not searched because they are binary or too large.
    public var skippedFiles = 0

    public init() {}
}

public struct InvalidPattern: Error, LocalizedError, Equatable {
    public var message: String
    public var errorDescription: String? { message }
}

/// A file to search; `text` is nil when it is binary or too large to search.
public struct SearchableFile: Sendable {
    public var path: String
    public var text: String?

    public init(path: String, text: String?) {
        self.path = path
        self.text = text
    }
}

public let maxSearchContext = 10
public let maxSearchMatches = 20_000
/// Longer lines are shown as a window around their first match.
private let previewLength = 300
private let previewLead = 60

private func isWordCharacter(_ character: Character?) -> Bool {
    guard let character else { return false }
    return character == "_" || character.isLetter || character.isNumber
}

/// Turns a query into a regular expression. Returns nil for an empty query and
/// throws `InvalidPattern` for a regular expression that does not parse.
public func compileQuery(_ query: SearchQuery) throws -> NSRegularExpression? {
    guard !query.text.isEmpty else { return nil }
    var pattern = query.regex ? query.text : NSRegularExpression.escapedPattern(for: query.text)
    if query.wholeWord {
        if query.regex {
            pattern = "(?<!\\w)(?:\(pattern))(?!\\w)"
        } else {
            // A boundary only means something next to a word character: `.foo` should still find `a.foo`.
            if isWordCharacter(query.text.first) { pattern = "(?<!\\w)" + pattern }
            if isWordCharacter(query.text.last) { pattern += "(?!\\w)" }
        }
    }
    do {
        return try NSRegularExpression(pattern: pattern, options: query.matchCase ? [] : [.caseInsensitive])
    } catch {
        throw InvalidPattern(message: "Invalid regular expression")
    }
}

/// Every non-empty match of `regex` in one line.
public func matches(in line: String, _ regex: NSRegularExpression) -> [Range<Int>] {
    let string = line as NSString
    return regex.matches(in: line, range: NSRange(location: 0, length: string.length)).compactMap { match in
        match.range.length > 0 ? match.range.location..<NSMaxRange(match.range) : nil
    }
}

public struct FindMatch: Hashable, Sendable {
    /// Index of the line in the list searched.
    public var line: Int
    public var range: Range<Int>
}

/// Finds every match in a list of lines, in order, up to `limit`.
public func findMatches(in lines: [String], _ regex: NSRegularExpression, limit: Int = 10_000) -> [FindMatch] {
    var found: [FindMatch] = []
    for (index, line) in lines.enumerated() {
        for range in matches(in: line, regex) {
            found.append(FindMatch(line: index, range: range))
            if found.count == limit { return found }
        }
    }
    return found
}

private func leadingWhitespace(_ text: String) -> Substring {
    text.prefix { $0 == " " || $0 == "\t" }
}

/// Removes the indentation that a run of adjacent lines has in common.
private func dedent(_ lines: inout [SearchLine]) {
    var common: Substring?
    for line in lines where line.offset == 0 && !line.text.allSatisfy(\.isWhitespace) {
        let indent = leadingWhitespace(line.text)
        if let current = common {
            common = Substring(String(zip(current, indent).prefix { $0 == $1 }.map(\.0)))
        } else {
            common = indent
        }
    }
    let cut = common?.utf16.count ?? 0
    guard cut > 0 else { return }
    for index in lines.indices where lines[index].offset == 0 && lines[index].text.utf16.count >= cut {
        let text = lines[index].text as NSString
        lines[index].text = text.substring(from: cut)
        lines[index].offset = cut
        lines[index].matches = lines[index].matches.map { ($0.lowerBound - cut)..<($0.upperBound - cut) }
    }
}

private func preview(_ number: Int, _ text: String, _ matches: [Range<Int>]) -> SearchLine {
    let string = text as NSString
    guard string.length > previewLength else {
        return SearchLine(number: number, text: text, offset: 0, matches: matches)
    }
    let start = matches.first.map { max(0, $0.lowerBound - previewLead) } ?? 0
    let end = min(string.length, start + previewLength)
    return SearchLine(
        number: number,
        text: string.substring(with: NSRange(location: start, length: end - start)),
        offset: start,
        matches: matches.filter { $0.lowerBound < end }.map { ($0.lowerBound - start)..<(min($0.upperBound, end) - start) })
}

/// Searches one file, taking at most `budget` matches. Returns nil when there
/// are none; `cut` says whether the budget left some out.
public func searchText(
    path: String, text: String, regex: NSRegularExpression, context: Int, budget: Int
) -> (file: SearchFileResult, cut: Bool)? {
    guard budget > 0,
        regex.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
    else { return nil }

    let lines = splitLines(text)
    var hits: [(index: Int, ranges: [Range<Int>])] = []
    var matchCount = 0
    var cut = false
    for (index, line) in lines.enumerated() {
        let ranges = matches(in: line, regex)
        if ranges.isEmpty { continue }
        if matchCount == budget {
            cut = true
            break
        }
        let kept = Array(ranges.prefix(budget - matchCount))
        cut = kept.count < ranges.count
        hits.append((index, kept))
        matchCount += kept.count
        if cut { break }
    }
    guard matchCount > 0 else { return nil }

    let byIndex = Dictionary(uniqueKeysWithValues: hits.map { ($0.index, $0.ranges) })
    var out: [SearchLine] = []
    var group: [SearchLine] = []
    var shownUpTo = -1
    for hit in hits {
        let from = max(shownUpTo + 1, hit.index - context)
        if from > shownUpTo + 1, !group.isEmpty {
            dedent(&group)
            out += group
            group = []
        }
        let to = min(lines.count - 1, hit.index + context)
        if from <= to {
            for k in from...to { group.append(preview(k + 1, lines[k], byIndex[k] ?? [])) }
        }
        shownUpTo = max(shownUpTo, to)
    }
    dedent(&group)
    out += group
    return (SearchFileResult(path: path, matchCount: matchCount, lines: out), cut)
}

/// Searches files in the order given, stopping at `maxMatches`. Stops early,
/// returning what it has, once `isCancelled` says so.
public func searchFiles(
    _ files: [SearchableFile], query: SearchQuery, context: Int, maxMatches: Int = maxSearchMatches,
    isCancelled: () -> Bool = { false }
) throws -> SearchResults {
    var results = SearchResults()
    guard let regex = try compileQuery(query) else { return results }
    let context = max(0, min(maxSearchContext, context))

    for file in files {
        if isCancelled() { break }
        guard let text = file.text else {
            results.skippedFiles += 1
            continue
        }
        if results.matchCount >= maxMatches {
            // Only report truncation when something further would actually have matched.
            if regex.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil {
                results.truncated = true
                break
            }
            continue
        }
        guard
            let found = searchText(
                path: file.path, text: text, regex: regex, context: context, budget: maxMatches - results.matchCount)
        else { continue }
        results.files.append(found.file)
        results.matchCount += found.file.matchCount
        if found.cut {
            results.truncated = true
            break
        }
    }
    return results
}
