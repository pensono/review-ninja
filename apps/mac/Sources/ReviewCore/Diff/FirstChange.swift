extension FileDiff {
    /// The rows of a block of changes, by its index in `changes`.
    public func rows(ofChange change: Int) -> Range<Int> {
        let start = changes[change]
        var end = start
        while end < rows.count, rows[end].kind != .context { end += 1 }
        return start..<end
    }
}

/// The block of changes a file opens at, by its index in `diff.changes`: the first, or when skipping imports the
/// first that changes more than imports. Nil when nothing changed.
public func firstChangeToShow(_ diff: FileDiff, skippingImports: Bool) -> Int? {
    guard !diff.changes.isEmpty else { return nil }
    guard skippingImports else { return 0 }
    let gaps = Set(diff.gaps.map(\.beforeRow))
    var old = ImportScanner()
    var new = ImportScanner()
    var change = 0
    var imports = 0
    var other = false
    for (index, row) in diff.rows.enumerated() {
        if gaps.contains(index) {
            old = ImportScanner()
            new = ImportScanner()
        }
        let inOld: Bool
        let inNew: Bool
        if row.kind == .context, old.depth == new.depth {
            let result = old.scan(row.text)
            new.depth = old.depth
            inOld = result
            inNew = result
        } else {
            inOld = row.kind != .add && old.scan(row.text)
            inNew = row.kind != .del && new.scan(row.text)
        }
        guard row.kind != .context else { continue }
        if row.kind == .del ? inOld : inNew {
            imports += 1
        } else if !row.text.allSatisfy(\.isWhitespace) {
            other = true
        }
        guard index + 1 == diff.rows.count || diff.rows[index + 1].kind == .context else { continue }
        if other || imports == 0 { return change }
        change += 1
        imports = 0
        other = false
    }
    return 0
}

/// Follows one side of a file line by line, telling which lines belong to statements that bring in other code.
struct ImportScanner {
    /// Brackets left open by the statement under way, which continues until they close.
    var depth = 0

    mutating func scan(_ line: String) -> Bool {
        let text = line.drop { $0 == " " || $0 == "\t" }
        if depth > 0 {
            depth = max(0, depth + brackets(text))
            return true
        }
        guard startsImport(text) else { return false }
        depth = max(0, brackets(text))
        return true
    }

    private func brackets(_ text: Substring) -> Int {
        var count = 0
        for byte in text.utf8 {
            switch byte {
            case UInt8(ascii: "{"), UInt8(ascii: "("): count += 1
            case UInt8(ascii: "}"), UInt8(ascii: ")"): count -= 1
            default: break
            }
        }
        return count
    }

    /// Whether a line begins an import in one of the languages commonly reviewed: JavaScript and TypeScript, Python,
    /// Swift, Go, Java, Kotlin, Rust, C and its relatives, C#, PHP, Ruby, and CSS.
    private func startsImport(_ text: Substring) -> Bool {
        guard let first = text.utf8.first else { return false }
        switch first {
        case UInt8(ascii: "i"):
            return text.contains(#/^import[\s{]/#) || text.contains(#/^include_once\b/#)
        case UInt8(ascii: "@"):
            return text.contains(#/^(?:@\w+\s+)*import[\s{]/#) || text.contains(#/^@(?:import|use|forward)\s/#)
        case UInt8(ascii: "f"):
            return text.contains(#/^from\s+[\w.]+\s+import\s/#)
        case UInt8(ascii: "e"):
            return text.contains(#/^export\s+(?:type\s+)?(?:\*.*\bfrom\b|\{[^}]*\}\s*from\b|\{\s*$)/#)
                || text.contains(#/^extern\s+crate\s/#)
        case UInt8(ascii: "c"), UInt8(ascii: "l"), UInt8(ascii: "v"):
            return text.contains(#/^(?:const|let|var|local)\s+[^=]+=\s*require\b/#)
        case UInt8(ascii: "r"):
            return text.contains(#/^(?:require|require_relative|require_once)\b/#)
        case UInt8(ascii: "#"):
            return text.contains(#/^#\s*(?:include|import)\b/#)
        case UInt8(ascii: "p"):
            return text.contains(#/^pub(?:\([^)]*\))?\s+use\s+[\w:\\{]/#)
        case UInt8(ascii: "u"):
            return text.contains(#/^use\s+[\w:\\{]/#)
                || text.contains(#/^using\s+(?:static\s+)?[\w.]+(?:\s*=\s*[\w.<>,\s]+)?;/#)
        case UInt8(ascii: "g"):
            return text.contains(#/^global\s+using\s+(?:static\s+)?[\w.]+(?:\s*=\s*[\w.<>,\s]+)?;/#)
        default:
            return false
        }
    }
}
