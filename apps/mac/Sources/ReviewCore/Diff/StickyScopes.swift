import Foundation

/// Strategy for deciding which lines stick, matching VS Code's `editor.stickyScroll.defaultModel`.
public enum StickyScrollModel: String, Sendable, CaseIterable {
    /// Declarations, types, functions, methods, named objects, callbacks, and sections (falls back to folding -> indentation).
    case outline
    /// All foldable structural blocks including control flow and `#region` markers (falls back to indentation).
    case folding
    /// Purely indentation-based nested ranges (works for any file).
    case indentation

    public var label: String {
        switch self {
        case .outline: "Outline"
        case .folding: "Folding"
        case .indentation: "Indentation"
        }
    }
}

/// One enclosing scope that can stick to the top of the code viewer while scrolling inside it.
public struct StickyScope: Equatable, Sendable {
    /// Index in `FileDiff.rows` of the line shown in the sticky bar.
    public var headerRow: Int
    /// Last row index (inclusive) belonging to this scope.
    public var endRow: Int
    /// Nesting depth (0 = outermost).
    public var depth: Int

    public init(headerRow: Int, endRow: Int, depth: Int) {
        self.headerRow = headerRow
        self.endRow = endRow
        self.depth = depth
    }
}

/// Sticky scopes computed independently for each side of a diff.
public struct StickyScopes: Equatable, Sendable {
    /// Scopes of the old (base) file (rows where `kind != .add`).
    public var old: [StickyScope]
    /// Scopes of the new (head) file (rows where `kind != .del`).
    public var new: [StickyScope]

    public static let empty = StickyScopes(old: [], new: [])

    public init(old: [StickyScope], new: [StickyScope]) {
        self.old = old
        self.new = new
    }
}

/// Visual bounds of a diff row in the current layout.
public struct StickyRowRect: Equatable, Sendable {
    public var top: Double
    public var bottom: Double
    /// Index of the `DisplayItem` showing (or folding) this row.
    public var itemIndex: Int
    /// True when the row itself is currently hidden inside a collapsed fold.
    public var folded: Bool

    public init(top: Double, bottom: Double, itemIndex: Int, folded: Bool) {
        self.top = top
        self.bottom = bottom
        self.itemIndex = itemIndex
        self.folded = folded
    }
}

/// Active sticky header lines at a given scroll offset.
public struct StickyHeaderState: Equatable, Sendable {
    /// Ordered outer-to-inner sticky scopes to render (at most `maxLines`).
    public var scopes: [StickyScope]
    /// Vertical pixel offset in `(-rowHeight, 0]` for the innermost sticky line as its scope's bottom
    /// scrolls up to push it out of view.
    public var lastLineOffset: Double

    public static let empty = StickyHeaderState(scopes: [], lastLineOffset: 0)

    public init(scopes: [StickyScope], lastLineOffset: Double) {
        self.scopes = scopes
        self.lastLineOffset = lastLineOffset
    }
}

public let defaultStickyMaxLines = 5
public let minStickyMaxLines = 1
public let maxStickyMaxLines = 20

public func clampStickyMaxLines(_ value: Int) -> Int {
    min(maxStickyMaxLines, max(minStickyMaxLines, value))
}

private enum BraceLang {
    case js, swift, rust, go, cstyle, shell, generic
}

private enum LanguageMode {
    case brace(BraceLang)
    case python
    case ruby
    case yaml
    case json
    case markdown
    case css
    case none
}

private func extensionOf(_ path: String) -> String {
    let base = path.split(separator: "/").last.map(String.init) ?? path
    if let dot = base.lastIndex(of: "."), dot != base.startIndex {
        return String(base[base.index(after: dot)...]).lowercased()
    }
    return base.lowercased()
}

private func languageMode(for path: String) -> LanguageMode {
    switch extensionOf(path) {
    case "ts", "tsx", "js", "jsx", "mjs", "cjs", "mts", "cts", "vue", "svelte":
        .brace(.js)
    case "swift":
        .brace(.swift)
    case "rs":
        .brace(.rust)
    case "go":
        .brace(.go)
    case "java", "cs", "c", "h", "cc", "cpp", "cxx", "hpp", "hh", "m", "mm", "dart", "groovy", "gradle", "php":
        .brace(.cstyle)
    case "kt", "kts", "scala", "zig", "proto", "graphql", "gql", "hcl", "tf", "sol":
        .brace(.generic)
    case "sh", "bash", "zsh":
        .brace(.shell)
    case "css", "scss", "less":
        .css
    case "py", "pyi", "pyw":
        .python
    case "rb", "rake", "gemspec", "ex", "exs", "lua":
        .ruby
    case "yml", "yaml":
        .yaml
    case "json", "jsonc":
        .json
    case "md", "mdx", "markdown":
        .markdown
    default:
        .none
    }
}

private struct SideRow {
    var index: Int
    var text: String
}

/// Computes enclosing sticky scopes for both sides of `diff`, following VS Code's fallback cascade
/// (`outline -> folding -> indentation`) and resetting cleanly across partial-diff gaps.
public func computeStickyScopes(
    _ diff: FileDiff,
    path: String,
    model: StickyScrollModel = .outline
) -> StickyScopes {
    guard !diff.rows.isEmpty else { return .empty }
    let mode = languageMode(for: path)

    let gaps = Set(diff.gaps.map(\.beforeRow))
    if diff.changes.isEmpty {
        var rows: [SideRow] = []
        rows.reserveCapacity(diff.rows.count)
        for (index, row) in diff.rows.enumerated() {
            rows.append(SideRow(index: index, text: row.text))
        }
        let scopes = scanSide(rows, gaps: gaps, mode: mode, model: model)
        return StickyScopes(old: scopes, new: scopes)
    }
    var oldRows: [SideRow] = []
    var newRows: [SideRow] = []
    oldRows.reserveCapacity(diff.rows.count)
    newRows.reserveCapacity(diff.rows.count)
    for (index, row) in diff.rows.enumerated() {
        if row.kind != .add { oldRows.append(SideRow(index: index, text: row.text)) }
        if row.kind != .del { newRows.append(SideRow(index: index, text: row.text)) }
    }
    return StickyScopes(
        old: scanSide(oldRows, gaps: gaps, mode: mode, model: model),
        new: scanSide(newRows, gaps: gaps, mode: mode, model: model))
}

private func scanSide(_ rows: [SideRow], gaps: Set<Int>, mode: LanguageMode, model: StickyScrollModel) -> [StickyScope] {
    guard !rows.isEmpty else { return [] }
    var segments: [[SideRow]] = []
    var current: [SideRow] = []
    var prevIndex = -1
    for row in rows {
        if !current.isEmpty, hasGapBetween(gaps, prev: prevIndex, next: row.index) {
            segments.append(current)
            current = []
        }
        current.append(row)
        prevIndex = row.index
    }
    if !current.isEmpty { segments.append(current) }

    var scopes: [StickyScope] = []
    for segment in segments {
        scopes.append(contentsOf: scanSegment(segment, mode: mode, model: model))
    }
    return normalizeScopes(scopes)
}

private func scanSegment(_ segment: [SideRow], mode: LanguageMode, model: StickyScrollModel) -> [StickyScope] {
    switch model {
    case .indentation:
        return scanIndentationSegment(segment)
    case .folding:
        let folded = scanFoldingSegment(segment, mode: mode)
        return folded.isEmpty ? scanIndentationSegment(segment) : folded
    case .outline:
        switch mode {
        case .brace(let lang): return scanBraceSegment(segment, lang: lang)
        case .css: return scanCssSegment(segment)
        case .python: return scanPythonSegment(segment)
        case .ruby: return scanRubySegment(segment)
        case .yaml: return scanYamlSegment(segment)
        case .json: return scanJsonSegment(segment)
        case .markdown: return scanMarkdownSegment(segment)
        case .none:
            let folded = scanFoldingSegment(segment, mode: mode)
            return folded.isEmpty ? scanIndentationSegment(segment) : folded
        }
    }
}

private func hasGapBetween(_ gaps: Set<Int>, prev: Int, next: Int) -> Bool {
    guard !gaps.isEmpty else { return false }
    return gaps.contains { $0 > prev && $0 <= next }
}

private func normalizeScopes(_ raw: [StickyScope]) -> [StickyScope] {
    var filtered = raw.filter { $0.endRow > $0.headerRow }
    filtered.sort { a, b in
        if a.headerRow != b.headerRow { return a.headerRow < b.headerRow }
        return a.endRow > b.endRow
    }

    var unique: [StickyScope] = []
    unique.reserveCapacity(filtered.count)
    for scope in filtered {
        if let last = unique.last, last.headerRow == scope.headerRow { continue }
        unique.append(scope)
    }

    var parents: [StickyScope] = []
    var result: [StickyScope] = []
    result.reserveCapacity(unique.count)
    for scope in unique {
        while let last = parents.last, last.endRow < scope.headerRow {
            parents.removeLast()
        }
        let withDepth = StickyScope(headerRow: scope.headerRow, endRow: scope.endRow, depth: parents.count)
        parents.append(withDepth)
        result.append(withDepth)
    }
    return result
}

// MARK: - Outline model: Brace-delimited languages

private let controlKeywords: Set<String> = [
    "if", "else", "for", "foreach", "while", "do", "switch", "match", "when", "case", "default",
    "try", "catch", "finally", "guard", "repeat", "defer", "with", "return", "throw", "yield",
    "await", "break", "continue", "goto", "new", "delete", "typeof", "sizeof", "alignof",
    "decltype", "void", "using", "lock", "fixed", "synchronized", "super", "this", "assert",
    "require", "import", "export",
]

private struct SignatureMatch {
    var parenDelta: Int
    var requireArrowOrFunc: Bool = false
}

private let modifierKeywords: Set<Substring> = [
    "export", "default", "public", "private", "protected", "internal", "fileprivate", "open", "package",
    "static", "final", "abstract", "override", "virtual", "inline", "extern", "async", "mutating",
    "nonmutating", "convenience", "required", "indirect", "readonly", "sealed", "partial", "unsafe",
    "constexpr", "synchronized", "native", "strictfp", "volatile", "declare", "nonisolated", "distributed",
    "consuming", "borrowing", "local", "friend", "explicit", "pub",
]

private let declarationKeywords: Set<Substring> = [
    "class", "struct", "enum", "interface", "protocol", "actor", "extension", "trait", "impl",
    "namespace", "module", "mod", "record", "object", "union", "service", "message", "function",
    "func", "fn", "fun", "def", "sub", "init", "deinit", "subscript", "constructor",
]

private let objcDeclarationKeywords: Set<Substring> = ["@interface", "@implementation", "@protocol"]

private func isASCIIIdentStart(_ byte: UInt8) -> Bool {
    (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122) || byte == 95 || byte == 36
}

private func isASCIIIdentContinue(_ byte: UInt8) -> Bool {
    isASCIIIdentStart(byte) || (byte >= 48 && byte <= 57)
}

private func trimASCIIWhitespace(_ text: String) -> Substring {
    var start = text.startIndex
    var end = text.endIndex
    while start < end {
        let b = text.utf8[start]
        if b == 32 || b == 9 || b == 10 || b == 13 { start = text.utf8.index(after: start) } else { break }
    }
    while end > start {
        let prev = text.utf8.index(before: end)
        let b = text.utf8[prev]
        if b == 32 || b == 9 || b == 10 || b == 13 { end = prev } else { break }
    }
    return text[start..<end]
}

/// Reads the leading ASCII identifier word (or `@word`), returning it and whether it is followed by a word boundary.
private func leadingWord(of slice: Substring) -> (word: Substring, after: Substring.Index)? {
    let utf8 = slice.utf8
    guard let first = utf8.first, isASCIIIdentStart(first) else { return nil }
    var idx = utf8.index(after: utf8.startIndex)
    while idx < utf8.endIndex, isASCIIIdentContinue(utf8[idx]) {
        idx = utf8.index(after: idx)
    }
    return (slice[..<idx], idx)
}

private func matchBraceSignature(_ codeLine: String, lang: BraceLang) -> SignatureMatch? {
    let trimmed = trimASCIIWhitespace(codeLine)
    guard let firstByte = trimmed.utf8.first,
        firstByte != UInt8(ascii: "}"),
        firstByte != UInt8(ascii: ".")
    else { return nil }

    if lang == .shell {
        let isShellFunc = trimmed.contains(#/^(?:function\s+[A-Za-z_][\w-]*|[A-Za-z_][\w-]*\s*\(\s*\))/#)
        return isShellFunc ? SignatureMatch(parenDelta: 0) : nil
    }

    var rest = trimmed
    if firstByte == UInt8(ascii: "@") || firstByte == UInt8(ascii: "#") || rest.hasPrefix("template") {
        if let m = rest.firstMatch(of: #/^(?:(?:@\w+(?:\([^)]*\))?|#\[[^\]]*\]|template\s*<[^>]*>)\s+)*/#) {
            rest = rest[m.range.upperBound...]
        }
    }
    // Strip leading modifiers in a fast loop without invoking regex on normal code lines.
    while let (word, after) = leadingWord(of: rest), modifierKeywords.contains(word) {
        var next = after
        if word == "pub", next < rest.endIndex, rest.utf8[next] == UInt8(ascii: "(") {
            guard let close = rest[next...].firstIndex(of: ")") else { break }
            next = rest.index(after: close)
        }
        guard next < rest.endIndex else { break }
        let wsStart = next
        while next < rest.endIndex {
            let b = rest.utf8[next]
            if b == 32 || b == 9 { next = rest.utf8.index(after: next) } else { break }
        }
        guard next > wsStart else { break }
        rest = rest[next...]
    }
    guard let restFirst = rest.utf8.first else { return nil }

    if restFirst == UInt8(ascii: "@") {
        let afterAt = rest.utf8.index(after: rest.startIndex)
        if let (_, end) = leadingWord(of: rest[afterAt...]), objcDeclarationKeywords.contains(rest[..<end]) {
            return SignatureMatch(parenDelta: 0)
        }
    }

    let firstIdent = leadingWord(of: rest)
    if let (word, _) = firstIdent, declarationKeywords.contains(word) {
        return SignatureMatch(parenDelta: 0)
    }

    if lang == .js {
        if let (word, _) = firstIdent {
            if word == "type", rest.contains(#/^type\s+[A-Za-z_$][\w$]*(?:<[^>]*>)?\s*=/#) {
                return SignatureMatch(parenDelta: 0)
            }
            if (word == "const" || word == "let" || word == "var"),
                let eq = rest.firstIndex(of: "="),
                rest.contains(#/^(?:const|let|var)\s+[A-Za-z_$][\w$]*\b/#)
            {
                let rhs = rest[eq...]
                if rhs.contains(#/=\s*(?:React\.)?(?:memo|forwardRef|useCallback|useMemo|lazy)\s*\(/#) {
                    return SignatureMatch(parenDelta: 1, requireArrowOrFunc: true)
                }
                if rhs.contains("=>") || rhs.contains(#/\bfunction\b/#) {
                    return SignatureMatch(parenDelta: 0, requireArrowOrFunc: true)
                }
                if rhs.contains(#/=\s*\{/#) {
                    return SignatureMatch(parenDelta: 0)
                }
                if rhs.contains(#/=\s*(?:async\s*)?\(/#) {
                    return SignatureMatch(parenDelta: 0, requireArrowOrFunc: true)
                }
                return nil
            }
        }
        if let colon = rest.firstIndex(of: ":"),
            rest.contains(
                #/^(?:[A-Za-z_$][\w$]*|"(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*'|\[[^\]]+\])\s*:\s*(?:\{|(?:async\s+)?(?:\(|[A-Za-z_$][\w$]*\s*=>|function\b))/#
            )
        {
            let rhs = rest[rest.index(after: colon)...].drop { $0 == " " || $0 == "\t" }
            if rhs.hasPrefix("{") { return SignatureMatch(parenDelta: 0) }
            return SignatureMatch(parenDelta: 0, requireArrowOrFunc: true)
        }
    }

    if lang == .swift {
        guard let (word, _) = firstIdent, word == "var" else { return nil }
        let beforeBrace = rest.split(separator: "{", maxSplits: 1, omittingEmptySubsequences: false).first ?? rest
        if beforeBrace.contains(#/^var\s+[A-Za-z_][\w]*\s*:[^=]*$/#) {
            return SignatureMatch(parenDelta: 0)
        }
        return nil
    }

    if lang == .js || lang == .cstyle {
        if let paren = rest.firstIndex(of: "(") {
            let beforeParen = rest[..<paren]
            let firstWord = firstIdent.map { String($0.word) }
            if let firstWord, controlKeywords.contains(firstWord) { return nil }
            if !beforeParen.contains("="), !beforeParen.contains("."), !beforeParen.contains("?") {
                if let match = rest.firstMatch(
                    of: #/^(?:(?:get|set|\*)\s+|(?:[\w:~<>*&\[\]]+\s+){1,3})?([A-Za-z_$~][\w$]*)\s*(?:<[^>]*>)?\s*\(/#
                ) {
                    let name = String(match.1)
                    if !controlKeywords.contains(name) {
                        if lang == .js, rest.contains("=>") || rest.contains(#/\bfunction\b/#) {
                            return SignatureMatch(parenDelta: 1, requireArrowOrFunc: true)
                        }
                        return SignatureMatch(parenDelta: 0)
                    }
                }
            }
            if lang == .js,
                let firstWord,
                !controlKeywords.contains(firstWord),
                !beforeParen.contains("="),
                rest.contains("=>") || rest.contains(#/\bfunction\b/#),
                rest.contains(#/^(?:await\s+)?[A-Za-z_$][\w$.?]*\s*(?:<[^>]*>)?\s*\(/#)
            {
                return SignatureMatch(parenDelta: 1, requireArrowOrFunc: true)
            }
        }
    }

    return nil
}

private struct BraceEvent {
    var char: UInt8
    var parenDepth: Int
    var bracketDepth: Int
}

private enum MultilineQuote {
    case tripleDouble
    case backtick
}

private struct LineScanState {
    var blockCommentDepth = 0
    var multilineQuote: MultilineQuote?
    var parenDepth = 0
    var bracketDepth = 0
}

private func scanCodeLine(
    _ text: String,
    lang: BraceLang,
    state: inout LineScanState
) -> (code: String, events: [BraceEvent]) {
    var events: [BraceEvent] = []
    var codeBytes: [UInt8] = []
    let bytes = Array(text.utf8)
    codeBytes.reserveCapacity(bytes.count)
    let n = bytes.count
    var i = 0

    let nestedComments = lang == .swift || lang == .rust
    let singleQuoteIsChar = lang == .rust || lang == .go
    let allowSingleQuoteString = lang != .swift && !singleQuoteIsChar
    let allowBacktick = lang == .js || lang == .go
    let allowTripleDouble = lang == .swift
    let hashComments = lang == .shell

    let slash = UInt8(ascii: "/")
    let star = UInt8(ascii: "*")
    let hash = UInt8(ascii: "#")
    let dquote = UInt8(ascii: "\"")
    let squote = UInt8(ascii: "'")
    let btick = UInt8(ascii: "`")
    let bslash = UInt8(ascii: "\\")
    let lparen = UInt8(ascii: "(")
    let rparen = UInt8(ascii: ")")
    let lbrack = UInt8(ascii: "[")
    let rbrack = UInt8(ascii: "]")
    let lbrace = UInt8(ascii: "{")
    let rbrace = UInt8(ascii: "}")
    let semi = UInt8(ascii: ";")

    while i < n {
        let ch = bytes[i]
        let next: UInt8 = i + 1 < n ? bytes[i + 1] : 0

        if state.blockCommentDepth > 0 {
            if nestedComments, ch == slash, next == star {
                state.blockCommentDepth += 1
                i += 2
            } else if ch == star, next == slash {
                state.blockCommentDepth -= 1
                i += 2
            } else {
                i += 1
            }
            continue
        }

        if state.multilineQuote == .tripleDouble {
            if ch == bslash, i + 1 < n {
                i += 2
            } else if ch == dquote, i + 2 < n, bytes[i + 1] == dquote, bytes[i + 2] == dquote {
                state.multilineQuote = nil
                i += 3
            } else {
                i += 1
            }
            continue
        }

        if state.multilineQuote == .backtick {
            if lang == .js, ch == bslash, i + 1 < n {
                i += 2
            } else if ch == btick {
                state.multilineQuote = nil
                i += 1
            } else {
                i += 1
            }
            continue
        }

        if hashComments, ch == hash { break }
        if !hashComments, ch == slash, next == slash { break }
        if !hashComments, ch == slash, next == star {
            state.blockCommentDepth = 1
            i += 2
            continue
        }

        if allowTripleDouble, ch == dquote, i + 2 < n, bytes[i + 1] == dquote, bytes[i + 2] == dquote {
            state.multilineQuote = .tripleDouble
            codeBytes.append(dquote)
            codeBytes.append(dquote)
            i += 3
            continue
        }

        if ch == dquote {
            codeBytes.append(dquote)
            codeBytes.append(dquote)
            i += 1
            while i < n {
                if bytes[i] == bslash, i + 1 < n {
                    i += 2
                } else if bytes[i] == dquote {
                    i += 1
                    break
                } else {
                    i += 1
                }
            }
            continue
        }

        if ch == squote {
            if singleQuoteIsChar {
                if i + 3 < n, bytes[i + 1] == bslash, bytes[i + 3] == squote {
                    codeBytes.append(squote)
                    codeBytes.append(squote)
                    i += 4
                    continue
                }
                if i + 2 < n, bytes[i + 1] != bslash, bytes[i + 2] == squote {
                    codeBytes.append(squote)
                    codeBytes.append(squote)
                    i += 3
                    continue
                }
            } else if allowSingleQuoteString {
                codeBytes.append(squote)
                codeBytes.append(squote)
                i += 1
                while i < n {
                    if bytes[i] == bslash, i + 1 < n {
                        i += 2
                    } else if bytes[i] == squote {
                        i += 1
                        break
                    } else {
                        i += 1
                    }
                }
                continue
            }
        }

        if allowBacktick, ch == btick {
            state.multilineQuote = .backtick
            codeBytes.append(btick)
            codeBytes.append(btick)
            i += 1
            continue
        }

        codeBytes.append(ch)
        switch ch {
        case lparen:
            state.parenDepth += 1
        case rparen:
            state.parenDepth = max(0, state.parenDepth - 1)
        case lbrack:
            state.bracketDepth += 1
        case rbrack:
            state.bracketDepth = max(0, state.bracketDepth - 1)
        case lbrace, rbrace, semi:
            events.append(BraceEvent(char: ch, parenDepth: state.parenDepth, bracketDepth: state.bracketDepth))
        default:
            break
        }
        i += 1
    }

    return (String(decoding: codeBytes, as: UTF8.self), events)
}

private func scanBraceSegment(_ rows: [SideRow], lang: BraceLang) -> [StickyScope] {
    var scopes: [StickyScope] = []
    var state = LineScanState()
    var stack: [(headerRow: Int, openDepth: Int)] = []
    var blockParens: [Int] = [0]
    var blockBrackets: [Int] = [0]
    var braceDepth = 0

    struct Pending {
        var headerRow: Int
        var startBraceDepth: Int
        var baseParen: Int
        var targetParenDepth: Int
        var targetBracketDepth: Int
        var requireArrowOrFunc: Bool
        var sawArrowOrFunc: Bool
        var allowCallbackFallback: Bool
        var linesSeen: Int
    }
    var pending: Pending?

    let lbrace = UInt8(ascii: "{")
    let rbrace = UInt8(ascii: "}")
    let semi = UInt8(ascii: ";")

    for row in rows {
        let depthBefore = braceDepth
        let parenBefore = state.parenDepth
        let bracketBefore = state.bracketDepth
        let baseParen = blockParens.last ?? 0
        let baseBracket = blockBrackets.last ?? 0
        let wasInMultiline = state.blockCommentDepth > 0 || state.multilineQuote != nil
        let (code, events) = scanCodeLine(row.text, lang: lang, state: &state)

        if !wasInMultiline, parenBefore == baseParen, bracketBefore == baseBracket {
            if let match = matchBraceSignature(code, lang: lang) {
                pending = Pending(
                    headerRow: row.index,
                    startBraceDepth: depthBefore,
                    baseParen: baseParen,
                    targetParenDepth: baseParen + match.parenDelta,
                    targetBracketDepth: baseBracket,
                    requireArrowOrFunc: match.requireArrowOrFunc,
                    sawArrowOrFunc: false,
                    allowCallbackFallback: lang == .js && match.parenDelta == 0 && !match.requireArrowOrFunc,
                    linesSeen: 0)
            }
        }

        if var p = pending, !p.sawArrowOrFunc {
            if code.contains("=>") || code.contains(#/\bfunction\b/#) {
                p.sawArrowOrFunc = true
                pending = p
            }
        }

        for ev in events {
            if ev.char == lbrace {
                let depthAtOpen = braceDepth
                braceDepth += 1
                blockParens.append(ev.parenDepth)
                blockBrackets.append(ev.bracketDepth)
                if let p = pending, depthAtOpen == p.startBraceDepth, ev.bracketDepth == p.targetBracketDepth {
                    let directMatch =
                        ev.parenDepth == p.targetParenDepth && (!p.requireArrowOrFunc || p.sawArrowOrFunc)
                    let callbackMatch =
                        p.allowCallbackFallback && p.sawArrowOrFunc && ev.parenDepth == p.baseParen + 1
                    if directMatch || callbackMatch {
                        stack.append((headerRow: p.headerRow, openDepth: braceDepth))
                        pending = nil
                    }
                }
            } else if ev.char == rbrace {
                while let top = stack.last, top.openDepth >= braceDepth {
                    let closed = stack.removeLast()
                    scopes.append(StickyScope(headerRow: closed.headerRow, endRow: row.index, depth: stack.count))
                }
                if braceDepth > 0 {
                    braceDepth -= 1
                    _ = blockParens.popLast()
                    _ = blockBrackets.popLast()
                }
                if let p = pending, braceDepth < p.startBraceDepth {
                    pending = nil
                }
            } else if ev.char == semi,
                ev.parenDepth == (blockParens.last ?? 0),
                ev.bracketDepth == (blockBrackets.last ?? 0)
            {
                pending = nil
            }
        }

        if var p = pending {
            p.linesSeen += 1
            pending = p.linesSeen > 30 ? nil : p
        }
    }

    if let lastRow = rows.last?.index {
        while let closed = stack.popLast() {
            scopes.append(StickyScope(headerRow: closed.headerRow, endRow: lastRow, depth: stack.count))
        }
    }
    return scopes
}

// MARK: - Outline model: CSS / Python / Ruby / YAML / JSON / Markdown

private func scanCssSegment(_ rows: [SideRow]) -> [StickyScope] {
    var scopes: [StickyScope] = []
    var state = LineScanState()
    var stack: [(headerRow: Int, openDepth: Int)] = []
    var braceDepth = 0
    var pendingHeader: Int?
    let lbrace = UInt8(ascii: "{")
    let rbrace = UInt8(ascii: "}")
    let semi = UInt8(ascii: ";")

    for row in rows {
        let wasInComment = state.blockCommentDepth > 0
        let (code, events) = scanCodeLine(row.text, lang: .cstyle, state: &state)
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)

        if !wasInComment, !trimmed.isEmpty, !trimmed.hasPrefix("}"), pendingHeader == nil {
            if !trimmed.contains(#/^@(?:import|use|forward|charset|namespace)\b/#) {
                if trimmed.contains("{") || trimmed.hasSuffix(",") {
                    pendingHeader = row.index
                }
            }
        }

        for ev in events {
            if ev.char == lbrace {
                braceDepth += 1
                stack.append((headerRow: pendingHeader ?? row.index, openDepth: braceDepth))
                pendingHeader = nil
            } else if ev.char == rbrace {
                while let top = stack.last, top.openDepth >= braceDepth {
                    let closed = stack.removeLast()
                    scopes.append(StickyScope(headerRow: closed.headerRow, endRow: row.index, depth: stack.count))
                }
                braceDepth = max(0, braceDepth - 1)
                pendingHeader = nil
            } else if ev.char == semi {
                pendingHeader = nil
            }
        }
    }

    if let lastRow = rows.last?.index {
        while let closed = stack.popLast() {
            scopes.append(StickyScope(headerRow: closed.headerRow, endRow: lastRow, depth: stack.count))
        }
    }
    return scopes
}

private func indentOf(_ text: String) -> Int {
    var indent = 0
    for ch in text {
        if ch == " " { indent += 1 } else if ch == "\t" { indent += 4 - (indent % 4) } else { break }
    }
    return indent
}

private func scanPythonSegment(_ rows: [SideRow]) -> [StickyScope] {
    var scopes: [StickyScope] = []
    var stack: [(headerRow: Int, indent: Int)] = []
    var tripleQuote: String?
    var parenDepth = 0
    var lastSignificant = rows[0].index

    for row in rows {
        let text = row.text
        if let quote = tripleQuote {
            if text.contains(quote) { tripleQuote = nil }
            lastSignificant = row.index
            continue
        }

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }

        if parenDepth == 0 {
            let indent = indentOf(text)
            while let top = stack.last, indent <= top.indent {
                let closed = stack.removeLast()
                scopes.append(StickyScope(headerRow: closed.headerRow, endRow: lastSignificant, depth: stack.count))
            }
            if trimmed.contains(#/^(?:async\s+)?def\s+[A-Za-z_]\w*\s*\(|^class\s+[A-Za-z_]\w*/#) {
                stack.append((headerRow: row.index, indent: indent))
            }
        }

        let bytes = Array(text.utf8)
        var i = 0
        while i < bytes.count {
            let ch = bytes[i]
            if ch == UInt8(ascii: "#") { break }
            if ch == UInt8(ascii: "\""), i + 2 < bytes.count, bytes[i + 1] == ch, bytes[i + 2] == ch {
                var close = i + 3
                var found = false
                while close + 2 < bytes.count {
                    if bytes[close] == ch, bytes[close + 1] == ch, bytes[close + 2] == ch {
                        i = close + 3
                        found = true
                        break
                    }
                    close += 1
                }
                if !found {
                    tripleQuote = "\"\"\""
                    break
                }
                continue
            }
            if ch == UInt8(ascii: "'"), i + 2 < bytes.count, bytes[i + 1] == ch, bytes[i + 2] == ch {
                var close = i + 3
                var found = false
                while close + 2 < bytes.count {
                    if bytes[close] == ch, bytes[close + 1] == ch, bytes[close + 2] == ch {
                        i = close + 3
                        found = true
                        break
                    }
                    close += 1
                }
                if !found {
                    tripleQuote = "'''"
                    break
                }
                continue
            }
            if ch == UInt8(ascii: "\"") || ch == UInt8(ascii: "'") {
                let q = ch
                i += 1
                while i < bytes.count {
                    if bytes[i] == UInt8(ascii: "\\"), i + 1 < bytes.count {
                        i += 2
                    } else if bytes[i] == q {
                        i += 1
                        break
                    } else {
                        i += 1
                    }
                }
                continue
            }
            if ch == UInt8(ascii: "(") || ch == UInt8(ascii: "[") || ch == UInt8(ascii: "{") {
                parenDepth += 1
            } else if ch == UInt8(ascii: ")") || ch == UInt8(ascii: "]") || ch == UInt8(ascii: "}") {
                parenDepth = max(0, parenDepth - 1)
            }
            i += 1
        }
        lastSignificant = row.index
    }

    while let closed = stack.popLast() {
        scopes.append(StickyScope(headerRow: closed.headerRow, endRow: lastSignificant, depth: stack.count))
    }
    return scopes
}

private func scanRubySegment(_ rows: [SideRow]) -> [StickyScope] {
    var scopes: [StickyScope] = []
    var stack: [(headerRow: Int, indent: Int)] = []
    var lastSignificant = rows[0].index

    for row in rows {
        let trimmed = row.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.hasPrefix("#") || trimmed.hasPrefix("--") { continue }

        let indent = indentOf(row.text)
        let isEnd = trimmed.contains(#/^end\b/#)

        while let top = stack.last, indent <= top.indent {
            let closed = stack.removeLast()
            let endRow = isEnd && indent == closed.indent ? row.index : lastSignificant
            scopes.append(StickyScope(headerRow: closed.headerRow, endRow: endRow, depth: stack.count))
            if isEnd && indent == closed.indent { break }
        }

        if !isEnd,
            trimmed.contains(
                #/^(?:class|module|def|defp|defmodule|defmacro|local\s+function|function)\s+\S|^(?:describe|context|it)\s+/#
            )
        {
            stack.append((headerRow: row.index, indent: indent))
        }
        lastSignificant = row.index
    }

    while let closed = stack.popLast() {
        scopes.append(StickyScope(headerRow: closed.headerRow, endRow: lastSignificant, depth: stack.count))
    }
    return scopes
}

private func scanYamlSegment(_ rows: [SideRow]) -> [StickyScope] {
    var scopes: [StickyScope] = []
    var stack: [(headerRow: Int, indent: Int)] = []
    var blockScalarIndent: Int?
    var lastSignificant = rows[0].index

    for row in rows {
        let trimmed = row.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }

        let indent = indentOf(row.text)
        if let scalar = blockScalarIndent {
            if indent > scalar {
                lastSignificant = row.index
                continue
            }
            blockScalarIndent = nil
        }

        while let top = stack.last, indent <= top.indent {
            let closed = stack.removeLast()
            scopes.append(StickyScope(headerRow: closed.headerRow, endRow: lastSignificant, depth: stack.count))
        }

        if trimmed.contains(#/^(?:-\s+)?[^:#\s][^:#]*:\s*(?:[|>][-+]?\d*\s*)?(?:#.*)?$/#) {
            if trimmed.contains(#/:\s*[|>][-+]?\d*\s*(?:#.*)?$/#) {
                blockScalarIndent = indent
            } else {
                stack.append((headerRow: row.index, indent: indent))
            }
        }
        lastSignificant = row.index
    }

    while let closed = stack.popLast() {
        scopes.append(StickyScope(headerRow: closed.headerRow, endRow: lastSignificant, depth: stack.count))
    }
    return scopes
}

private func scanJsonSegment(_ rows: [SideRow]) -> [StickyScope] {
    var scopes: [StickyScope] = []
    var state = LineScanState()
    var stack: [(headerRow: Int, openDepth: Int)] = []
    var depth = 0

    for row in rows {
        let trimmed = row.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let isKeyOpen = trimmed.contains(#/^"(?:[^"\\]|\\.)*"\s*:\s*[\{\[]/#)
        let (code, _) = scanCodeLine(row.text, lang: .js, state: &state)
        for ch in code.utf8 {
            if ch == UInt8(ascii: "{") || ch == UInt8(ascii: "[") {
                depth += 1
                if isKeyOpen { stack.append((headerRow: row.index, openDepth: depth)) }
            } else if ch == UInt8(ascii: "}") || ch == UInt8(ascii: "]") {
                while let top = stack.last, top.openDepth >= depth {
                    let closed = stack.removeLast()
                    scopes.append(StickyScope(headerRow: closed.headerRow, endRow: row.index, depth: stack.count))
                }
                depth = max(0, depth - 1)
            }
        }
    }

    if let lastRow = rows.last?.index {
        while let closed = stack.popLast() {
            scopes.append(StickyScope(headerRow: closed.headerRow, endRow: lastRow, depth: stack.count))
        }
    }
    return scopes
}

private func scanMarkdownSegment(_ rows: [SideRow]) -> [StickyScope] {
    var scopes: [StickyScope] = []
    var stack: [(headerRow: Int, level: Int)] = []
    var fence: (char: Character, length: Int)?
    var lastRow = rows[0].index

    for row in rows {
        let trimmed = row.text.drop { $0 == " " || $0 == "\t" }
        if let m = trimmed.firstMatch(of: #/^(`{3,}|~{3,})/#) {
            let mark = m.1
            let char = mark.first!
            if let active = fence {
                if char == active.char, mark.count >= active.length { fence = nil }
            } else {
                fence = (char, mark.count)
            }
            lastRow = row.index
            continue
        }

        if fence == nil, let m = trimmed.firstMatch(of: #/^(#{1,6})\s+\S/#) {
            let level = m.1.count
            while let top = stack.last, top.level >= level {
                let closed = stack.removeLast()
                scopes.append(StickyScope(headerRow: closed.headerRow, endRow: lastRow, depth: stack.count))
            }
            stack.append((headerRow: row.index, level: level))
        }
        lastRow = row.index
    }

    while let closed = stack.popLast() {
        scopes.append(StickyScope(headerRow: closed.headerRow, endRow: lastRow, depth: stack.count))
    }
    return scopes
}

// MARK: - Folding model (VS Code `foldingProviderModel`)

private func isRegionStart(_ trimmed: String) -> Bool {
    trimmed.contains(#/(?i)^(?:\/\/\s*#?region\b|\/\*\s*#?region\b|#\s*region\b|--\s*#?region\b|<!--\s*#?region\b)/#)
}

private func isRegionEnd(_ trimmed: String) -> Bool {
    trimmed.contains(#/(?i)^(?:\/\/\s*#?endregion\b|\/\*\s*#?endregion\b|#\s*endregion\b|--\s*#?endregion\b|<!--\s*#?endregion\b)/#)
}

private func scanRegionMarkers(_ rows: [SideRow]) -> [StickyScope] {
    var scopes: [StickyScope] = []
    var stack: [Int] = []
    for row in rows {
        let trimmed = row.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if isRegionStart(trimmed) {
            stack.append(row.index)
        } else if isRegionEnd(trimmed), let start = stack.popLast() {
            scopes.append(StickyScope(headerRow: start, endRow: row.index, depth: stack.count))
        }
    }
    return scopes
}

private func scanFoldingSegment(_ rows: [SideRow], mode: LanguageMode) -> [StickyScope] {
    let regions = scanRegionMarkers(rows)
    switch mode {
    case .markdown:
        return regions + scanMarkdownSegment(rows)
    case .python:
        return regions + scanPythonSegment(rows) + scanIndentationSegment(rows)
    case .ruby:
        return regions + scanRubySegment(rows) + scanIndentationSegment(rows)
    case .yaml:
        return regions + scanIndentationSegment(rows)
    case .json:
        return regions + scanJsonSegment(rows)
    default:
        break
    }

    let lang: BraceLang =
        if case .brace(let l) = mode { l } else { .cstyle }
    var scopes = regions
    switch mode {
    case .brace(let l):
        scopes.append(contentsOf: scanBraceSegment(rows, lang: l))
    case .css:
        scopes.append(contentsOf: scanCssSegment(rows))
    default:
        break
    }

    var state = LineScanState()
    var stack: [(headerRow: Int, extraHeaderRow: Int?, kind: UInt8)] = []
    var parenStack: [Int] = []
    let lbrace = UInt8(ascii: "{")
    let rbrace = UInt8(ascii: "}")
    let lbrack = UInt8(ascii: "[")
    let rbrack = UInt8(ascii: "]")
    let lparen = UInt8(ascii: "(")
    let rparen = UInt8(ascii: ")")
    let semi = UInt8(ascii: ";")

    for row in rows {
        let (code, _) = scanCodeLine(row.text, lang: lang, state: &state)
        var lineClosedParenStart: Int?
        for ch in code.utf8 {
            if ch == lparen {
                parenStack.append(row.index)
            } else if ch == rparen {
                if let opened = parenStack.popLast(), opened < row.index {
                    lineClosedParenStart = opened
                }
            } else if ch == semi {
                lineClosedParenStart = nil
            } else if ch == lbrace || ch == lbrack {
                let extra = ch == lbrace ? lineClosedParenStart : nil
                lineClosedParenStart = nil
                stack.append((headerRow: row.index, extraHeaderRow: extra, kind: ch))
            } else if ch == rbrace || ch == rbrack {
                lineClosedParenStart = nil
                let expected = ch == rbrace ? lbrace : lbrack
                if let matchIdx = stack.lastIndex(where: { $0.kind == expected }) {
                    let closed = stack.remove(at: matchIdx)
                    if row.index > closed.headerRow {
                        if let extra = closed.extraHeaderRow, extra < closed.headerRow {
                            scopes.append(StickyScope(headerRow: extra, endRow: row.index, depth: matchIdx))
                        }
                        scopes.append(StickyScope(headerRow: closed.headerRow, endRow: row.index, depth: matchIdx))
                    }
                }
            }
        }
    }
    return scopes
}

// MARK: - Indentation model (VS Code `indentationModel`)

private func isClosingLine(_ trimmed: String) -> Bool {
    trimmed.contains(#/^(?:[}\])]+[,;]?|end\b|fi\b|done\b|esac\b|<\/)/#)
}

private func isCommentOnly(_ trimmed: String) -> Bool {
    if isRegionStart(trimmed) { return false }
    return trimmed.hasPrefix("//")
        || trimmed.hasPrefix("/*")
        || trimmed.hasPrefix("*")
        || trimmed.hasPrefix("#")
        || trimmed.hasPrefix("--")
}

private func scanIndentationSegment(_ rows: [SideRow]) -> [StickyScope] {
    var nonEmpty: [(index: Int, indent: Int, trimmed: String)] = []
    nonEmpty.reserveCapacity(rows.count)
    for row in rows {
        let trimmed = row.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { continue }
        nonEmpty.append((row.index, indentOf(row.text), trimmed))
    }
    guard nonEmpty.count >= 2 else { return [] }

    var scopes: [StickyScope] = []
    var stack: [(headerRow: Int, indent: Int)] = []

    for i in nonEmpty.indices {
        let cur = nonEmpty[i]
        let closing = isClosingLine(cur.trimmed)
        let prevIndex = i > 0 ? nonEmpty[i - 1].index : cur.index

        while let top = stack.last, cur.indent <= top.indent {
            let closed = stack.removeLast()
            let endRow = closing && cur.indent == closed.indent ? cur.index : prevIndex
            if endRow > closed.headerRow {
                scopes.append(StickyScope(headerRow: closed.headerRow, endRow: endRow, depth: stack.count))
            }
            if closing && cur.indent == closed.indent { break }
        }

        if i + 1 < nonEmpty.count, nonEmpty[i + 1].indent > cur.indent, !isCommentOnly(cur.trimmed) {
            stack.append((headerRow: cur.index, indent: cur.indent))
        }
    }

    let lastIndex = nonEmpty[nonEmpty.count - 1].index
    while let closed = stack.popLast() {
        if lastIndex > closed.headerRow {
            scopes.append(StickyScope(headerRow: closed.headerRow, endRow: lastIndex, depth: stack.count))
        }
    }
    return scopes
}

// MARK: - Active sticky stack at a scroll offset

/// Computes which scopes should stick to the top of the viewport at `scrollTop`, together with
/// the smooth push-up offset (in `(-rowHeight, 0]`) for the bottom-most sticky line.
public func activeStickyHeader(
    scopes: [StickyScope],
    scrollTop: Double,
    rowHeight: Double,
    rectForRow: (Int) -> StickyRowRect?,
    maxLines: Int = defaultStickyMaxLines
) -> StickyHeaderState {
    guard !scopes.isEmpty, scrollTop > 0, maxLines > 0 else { return .empty }

    var active: [StickyScope] = []
    var lastEndBottom = Double.infinity
    // Any scope whose endRow is <= an already-passed outer scope's endRow is also above slotY,
    // so we can skip querying its rects completely.
    var closedEndRow = -1

    for scope in scopes {
        if active.count >= maxLines { break }
        if scope.endRow <= closedEndRow { continue }

        if let parent = active.last {
            if scope.headerRow > parent.endRow { break }
            if scope.headerRow <= parent.headerRow || scope.endRow > parent.endRow { continue }
        }

        guard let startRect = rectForRow(scope.headerRow) else { continue }
        let slotY = scrollTop + Double(active.count) * rowHeight
        if startRect.top >= slotY { break }

        guard let endRect = rectForRow(scope.endRow) else { continue }
        if startRect.folded, endRect.folded, startRect.itemIndex == endRect.itemIndex { continue }
        if endRect.bottom <= slotY {
            if scope.endRow > closedEndRow { closedEndRow = scope.endRow }
            continue
        }

        active.append(scope)
        lastEndBottom = endRect.bottom
    }

    guard !active.isEmpty else { return .empty }
    let stackBottom = scrollTop + Double(active.count) * rowHeight
    let offset = lastEndBottom < stackBottom ? max(-rowHeight, lastEndBottom - stackBottom) : 0
    return StickyHeaderState(scopes: active, lastLineOffset: offset)
}
