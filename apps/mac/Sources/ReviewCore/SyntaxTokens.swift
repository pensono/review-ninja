import Foundation

/// What a stretch of code is, for a syntax theme to color.
public enum TokenKind: Hashable, Sendable {
    case syntax(SyntaxKind)
    /// Lines added and removed in a diff shown as code.
    case inserted, deleted
}

/// A stretch of text that is one kind of code. Offsets are UTF-16.
public struct TokenRun: Equatable, Sendable {
    public var range: NSRange
    public var kind: TokenKind

    public init(range: NSRange, kind: TokenKind) {
        self.range = range
        self.kind = kind
    }
}

public enum HighlightHTML {
    /// The runs of each kind in highlight.js's HTML, in the source text's UTF-16 offsets. Nil if the
    /// HTML's text is not `length` long, since its offsets would then be wrong.
    public static func runs(in html: String, length: Int) -> [TokenRun]? {
        var runs: [TokenRun] = []
        var stack: [String] = []
        var offset = 0
        let scanner = Scanner(string: html)
        scanner.charactersToBeSkipped = nil
        while !scanner.isAtEnd {
            if let text = scanner.scanUpToString("<") {
                let count = (decodeEntities(text) as NSString).length
                if count > 0, let kind = kind(for: stack) {
                    if let last = runs.last, last.kind == kind, NSMaxRange(last.range) == offset {
                        runs[runs.count - 1].range.length += count
                    } else {
                        runs.append(TokenRun(range: NSRange(location: offset, length: count), kind: kind))
                    }
                }
                offset += count
            }
            if scanner.scanString("<span class=\"") != nil {
                stack.append(scanner.scanUpToString("\">") ?? "")
                _ = scanner.scanString("\">")
            } else if scanner.scanString("</span>") != nil {
                _ = stack.popLast()
            } else if scanner.scanString("<") != nil {
                offset += 1
            }
        }
        return offset == length ? runs : nil
    }

    private static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        return text.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#x27;", with: "'")
            .replacingOccurrences(of: "&#39;", with: "'").replacingOccurrences(of: "&amp;", with: "&")
    }

    /// The kind of code inside the spans with these classes, the innermost deciding.
    private static func kind(for stack: [String]) -> TokenKind? {
        for classes in stack.reversed() {
            let parts = classes.split(separator: " ")
            guard let first = parts.first, first.hasPrefix("hljs-") else { continue }
            let modifiers = parts.dropFirst()
            switch first.dropFirst(5) {
            case "comment", "quote": return .syntax(.comment)
            case "keyword", "selector-tag", "meta", "doctag", "section": return .syntax(.keyword)
            case "variable" where modifiers.contains("language_"): return .syntax(.keyword)
            case "variable", "template-variable", "property": return .syntax(.variable)
            case "string", "regexp", "char", "link", "code", "meta-string": return .syntax(.string)
            case "number", "literal", "symbol", "bullet": return .syntax(.number)
            case "title" where modifiers.contains("class_"): return .syntax(.type)
            case "title": return .syntax(.function)
            case "type", "built_in", "builtin-name": return .syntax(.type)
            case "name", "selector-id", "selector-class": return .syntax(.tag)
            case "attr", "attribute", "selector-attr", "selector-pseudo": return .syntax(.attribute)
            case "addition": return .inserted
            case "deletion": return .deleted
            // Code inside a string is not part of the string.
            case "subst": return nil
            default: continue
            }
        }
        return nil
    }
}
