import Foundation

/// An identifier or import path under the pointer that can jump to a definition.
public struct SymbolToken: Equatable, Sendable {
    /// The symbol name (or module specifier when `isImportPath` is true).
    public var name: String
    /// UTF-16 range of `name` within its source line.
    public var range: Range<Int>
    /// Preceding receiver/type/module name for member access (e.g. `Checkout` in `Checkout.search`).
    public var qualifier: String?
    /// True when preceded by `.`, `?.`, `::`, or `->`.
    public var isMemberAccess: Bool
    /// True when the token is a quoted module specifier in an import/export/require statement.
    public var isImportPath: Bool

    public init(
        name: String,
        range: Range<Int>,
        qualifier: String? = nil,
        isMemberAccess: Bool = false,
        isImportPath: Bool = false
    ) {
        self.name = name
        self.range = range
        self.qualifier = qualifier
        self.isMemberAccess = isMemberAccess
        self.isImportPath = isImportPath
    }
}

public enum DefinitionKind: String, Codable, Equatable, Sendable {
    case type
    case function
    case method
    case property
    case constant
    case variable
    case enumCase
    case module

    public var label: String {
        switch self {
        case .type: "Type"
        case .function: "Function"
        case .method: "Method"
        case .property: "Property"
        case .constant: "Constant"
        case .variable: "Variable"
        case .enumCase: "Case"
        case .module: "File"
        }
    }
}

/// One candidate definition location in the repository.
public struct DefinitionTarget: Equatable, Sendable, Identifiable {
    public var path: String
    /// One-based line number.
    public var line: Int
    /// Zero-based UTF-16 column of the defined symbol on `line`.
    public var column: Int
    /// UTF-16 length of the defined symbol.
    public var length: Int
    public var kind: DefinitionKind
    /// Trimmed source line for previewing in a picker.
    public var preview: String
    public var score: Int

    public var id: String { "\(path):\(line):\(column)" }

    public init(
        path: String,
        line: Int,
        column: Int,
        length: Int,
        kind: DefinitionKind,
        preview: String,
        score: Int
    ) {
        self.path = path
        self.line = line
        self.column = column
        self.length = length
        self.kind = kind
        self.preview = preview
        self.score = score
    }
}

public struct DefinitionResult: Equatable, Sendable {
    public var targets: [DefinitionTarget]
    /// True when the clicked line itself defines the symbol and no other definition was found.
    public var alreadyAtDefinition: Bool

    public init(targets: [DefinitionTarget] = [], alreadyAtDefinition: Bool = false) {
        self.targets = targets
        self.alreadyAtDefinition = alreadyAtDefinition
    }

    /// The single target to jump to immediately, or nil when ambiguous (or empty).
    public var immediateTarget: DefinitionTarget? {
        guard let first = targets.first else { return nil }
        if targets.count == 1 { return first }
        let second = targets[1]
        if first.score - second.score >= 150 { return first }
        return nil
    }
}

/// An import binding parsed from the current file.
public struct ImportedBinding: Equatable, Sendable {
    /// The local identifier name in the importing file.
    public var localName: String
    /// The original exported name in the target module (`"default"` for default imports, nil for namespace imports).
    public var exportedName: String?
    /// Raw module specifier (e.g. `./foo`, `@/lib/bar`, `crate::foo::bar`).
    public var specifier: String
    public var isDefault: Bool
    public var isNamespace: Bool

    public init(
        localName: String,
        exportedName: String?,
        specifier: String,
        isDefault: Bool = false,
        isNamespace: Bool = false
    ) {
        self.localName = localName
        self.exportedName = exportedName
        self.specifier = specifier
        self.isDefault = isDefault
        self.isNamespace = isNamespace
    }
}

// MARK: - Keywords & Identifier Extraction

private let nonNavigableKeywords: Set<String> = [
    // Control flow & common keywords across Swift, TS/JS, Python, Go, Rust, Java, C/C++, Ruby
    "if", "else", "elif", "for", "foreach", "while", "do", "switch", "case", "default", "match",
    "break", "continue", "return", "throw", "throws", "rethrows", "try", "catch", "finally",
    "guard", "defer", "repeat", "where", "when", "yield", "await", "async", "goto", "fallthrough",
    "pass", "raise", "except", "with", "lambda", "select", "go", "chan", "range",
    // Declarations & modifiers
    "var", "let", "const", "func", "function", "fn", "fun", "def", "defp", "class", "struct",
    "enum", "interface", "protocol", "actor", "extension", "trait", "impl", "type", "typealias",
    "associatedtype", "namespace", "module", "mod", "package", "record", "union", "typedef",
    "import", "export", "from", "as", "is", "in", "of", "use", "using", "include", "require",
    "public", "private", "fileprivate", "internal", "protected", "open", "pub", "static", "final",
    "abstract", "override", "virtual", "inline", "extern", "mutating", "nonmutating", "nonisolated",
    "readonly", "sealed", "partial", "unsafe", "mut", "ref", "move", "dyn", "crate", "weak",
    "unowned", "lazy", "inout", "some", "any", "convenience", "required", "indirect", "optional",
    "declare", "implements", "extends", "abstract", "volatile", "synchronized", "constexpr",
    "auto", "register", "signed", "unsigned", "extern", "friend", "explicit", "template", "typename",
    "init", "deinit", "subscript", "constructor", "get", "set", "willSet", "didSet",
    // Literals, built-in values & operators
    "true", "false", "True", "False", "null", "nil", "None", "undefined", "NaN", "Infinity",
    "self", "Self", "this", "super", "new", "delete", "typeof", "instanceof", "keyof", "infer",
    "sizeof", "alignof", "decltype", "void", "never", "unknown", "and", "or", "not", "del",
    "end", "then", "begin", "rescue", "ensure", "unless", "until",
    // Built-in primitive types
    "string", "number", "boolean", "bigint", "symbol", "object",
    "int", "int8", "int16", "int32", "int64", "uint", "uint8", "uint16", "uint32", "uint64",
    "float", "float32", "float64", "double", "char", "byte", "short", "long", "bool", "rune",
    "i8", "i16", "i32", "i64", "i128", "isize", "u8", "u16", "u32", "u64", "u128", "usize", "f32", "f64", "str",
]

private func isIdentStart(_ unit: unichar) -> Bool {
    (unit >= 0x41 && unit <= 0x5A) // A-Z
        || (unit >= 0x61 && unit <= 0x7A) // a-z
        || unit == 0x5F // _
        || unit == 0x24 // $
}

private func isIdentContinue(_ unit: unichar) -> Bool {
    isIdentStart(unit) || (unit >= 0x30 && unit <= 0x39) // 0-9
}

private func isImportStatementLine(_ line: String) -> Bool {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    return trimmed.hasPrefix("import ")
        || trimmed.hasPrefix("import{")
        || trimmed.hasPrefix("export ")
        || trimmed.hasPrefix("export{")
        || trimmed.contains("require(")
}

/// Finds a quoted import specifier spanning `offset` on an import/export/require line.
private func importPathAt(line: String, offset: Int) -> SymbolToken? {
    guard isImportStatementLine(line) else { return nil }
    let ns = line as NSString
    let length = ns.length
    guard offset >= 0, offset < length else { return nil }

    // Walk left to find opening quote on the same line.
    var quote: unichar = 0
    var openIndex = -1
    var i = offset
    while i >= 0 {
        let ch = ns.character(at: i)
        if ch == 0x22 || ch == 0x27 { // " or '
            if i == offset { return nil }
            quote = ch
            openIndex = i
            break
        }
        i -= 1
    }
    guard openIndex >= 0 else { return nil }

    // Walk right to find closing quote.
    var closeIndex = -1
    var j = offset
    while j < length {
        let ch = ns.character(at: j)
        if ch == quote {
            closeIndex = j
            break
        }
        j += 1
    }
    guard closeIndex > openIndex + 1 else { return nil }
    let range = (openIndex + 1)..<closeIndex
    let specifier = ns.substring(with: NSRange(location: range.lowerBound, length: range.count))
    guard !specifier.isEmpty, !specifier.contains(" ") else { return nil }

    // Ensure the quoted string follows `from`, `import`, or `require(`.
    let before = ns.substring(to: openIndex).trimmingCharacters(in: .whitespaces)
    guard before.hasSuffix("from") || before.hasSuffix("import") || before.hasSuffix("require(") else {
        return nil
    }
    return SymbolToken(name: specifier, range: range, isImportPath: true)
}

/// Extracts the navigable symbol (or import path) at UTF-16 `offset` in `line`.
public func symbolAt(line: String, offset: Int) -> SymbolToken? {
    let ns = line as NSString
    let length = ns.length
    guard length > 0, offset >= 0, offset <= length else { return nil }

    if offset < length, let importToken = importPathAt(line: line, offset: offset) {
        return importToken
    }

    // Allow cursor right after the last character of an identifier only when not on another ident char.
    var pivot = offset
    if pivot == length || !isIdentContinue(ns.character(at: pivot)) {
        if pivot > 0 && isIdentContinue(ns.character(at: pivot - 1)) {
            pivot -= 1
        } else {
            return nil
        }
    }

    var start = pivot
    while start > 0 && isIdentContinue(ns.character(at: start - 1)) {
        start -= 1
    }
    var end = pivot + 1
    while end < length && isIdentContinue(ns.character(at: end)) {
        end += 1
    }

    guard isIdentStart(ns.character(at: start)) else { return nil }
    let name = ns.substring(with: NSRange(location: start, length: end - start))
    guard !name.isEmpty, !nonNavigableKeywords.contains(name) else { return nil }

    // Detect member access and preceding qualifier (e.g. `foo.bar`, `foo?.bar`, `Foo::bar`, `foo->bar`).
    var sepEnd = start
    while sepEnd > 0 && (ns.character(at: sepEnd - 1) == 0x20 || ns.character(at: sepEnd - 1) == 0x09) {
        sepEnd -= 1
    }
    var isMember = false
    var qualEnd = -1
    if sepEnd >= 1, ns.character(at: sepEnd - 1) == 0x2E { // .
        isMember = true
        qualEnd = sepEnd - 1
        if qualEnd >= 1, ns.character(at: qualEnd - 1) == 0x3F || ns.character(at: qualEnd - 1) == 0x21 { // ?. or !.
            qualEnd -= 1
        }
    } else if sepEnd >= 2, ns.character(at: sepEnd - 1) == 0x3A, ns.character(at: sepEnd - 2) == 0x3A { // ::
        isMember = true
        qualEnd = sepEnd - 2
    } else if sepEnd >= 2, ns.character(at: sepEnd - 1) == 0x3E, ns.character(at: sepEnd - 2) == 0x2D { // ->
        isMember = true
        qualEnd = sepEnd - 2
    }

    var qualifier: String?
    if isMember, qualEnd > 0 {
        while qualEnd > 0 && (ns.character(at: qualEnd - 1) == 0x20 || ns.character(at: qualEnd - 1) == 0x09) {
            qualEnd -= 1
        }
        if qualEnd > 0 && isIdentContinue(ns.character(at: qualEnd - 1)) {
            var qualStart = qualEnd - 1
            while qualStart > 0 && isIdentContinue(ns.character(at: qualStart - 1)) {
                qualStart -= 1
            }
            if isIdentStart(ns.character(at: qualStart)) {
                let q = ns.substring(with: NSRange(location: qualStart, length: qualEnd - qualStart))
                if q != "self", q != "this", q != "super", q != "Self" {
                    qualifier = q
                }
            }
        }
    }

    return SymbolToken(name: name, range: start..<end, qualifier: qualifier, isMemberAccess: isMember)
}

// MARK: - Language Families

private enum DefLang: Equatable {
    case js
    case swift
    case python
    case go
    case rust
    case cfamily
    case ruby
    case css
    case other
}

private func pathExtension(_ path: String) -> String {
    let base = path.split(separator: "/").last.map(String.init) ?? path
    guard let dot = base.lastIndex(of: "."), dot != base.startIndex else { return "" }
    return String(base[base.index(after: dot)...]).lowercased()
}

private func defLang(for path: String) -> DefLang {
    switch pathExtension(path) {
    case "ts", "tsx", "js", "jsx", "mjs", "cjs", "mts", "cts", "vue", "svelte":
        .js
    case "swift":
        .swift
    case "py", "pyi", "pyw":
        .python
    case "go":
        .go
    case "rs":
        .rust
    case "c", "h", "cc", "cpp", "cxx", "hpp", "hh", "m", "mm", "java", "kt", "kts", "cs", "dart", "php", "scala":
        .cfamily
    case "rb", "rake", "gemspec", "ex", "exs":
        .ruby
    case "css", "scss", "less":
        .css
    default:
        .other
    }
}

private func isTestPath(_ path: String) -> Bool {
    let lower = path.lowercased()
    let base = lower.split(separator: "/").last.map(String.init) ?? lower
    return lower.contains("/tests/")
        || lower.contains("/test/")
        || lower.contains("/__tests__/")
        || lower.hasPrefix("tests/")
        || lower.hasPrefix("test/")
        || base.contains(".test.")
        || base.contains(".spec.")
        || base.hasSuffix("tests.swift")
        || base.hasSuffix("test.swift")
        || base.hasSuffix("_test.go")
        || base.hasSuffix("_test.py")
        || base.hasPrefix("test_")
}

private func isVendoredPath(_ path: String) -> Bool {
    let lower = path.lowercased()
    return lower.contains("/vendor/")
        || lower.hasPrefix("vendor/")
        || lower.contains("/node_modules/")
        || lower.hasPrefix("node_modules/")
        || lower.contains("/dist/")
        || lower.hasPrefix("dist/")
        || lower.contains("/.next/")
        || lower.contains("/build/")
        || lower.hasSuffix(".min.js")
        || lower.hasSuffix(".min.css")
}

// MARK: - Import Extraction & Resolution

/// Extracts import bindings from `text` (supports JS/TS, Python, Rust, Go).
public func extractImports(from text: String, path: String) -> [ImportedBinding] {
    switch defLang(for: path) {
    case .js: return extractJSImports(from: text)
    case .python: return extractPythonImports(from: text)
    case .rust: return extractRustImports(from: text)
    case .go: return extractGoImports(from: text)
    default: return []
    }
}

private func extractJSImports(from text: String) -> [ImportedBinding] {
    var bindings: [ImportedBinding] = []
    // Collapse multi-line import/export blocks so named brace lists parse cleanly.
    let pattern =
        #"(?:^|\n)[ \t]*(?:import|export)[ \t]+(?:type[ \t]+)?([\s\S]*?)[ \t]+from[ \t]+["']([^"'\n]+)["']"#
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
    let ns = text as NSString
    let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
    for match in matches {
        guard match.numberOfRanges >= 3 else { continue }
        let clause = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
        let spec = ns.substring(with: match.range(at: 2))
        guard !clause.isEmpty, !clause.contains(";") else { continue }

        // Named imports `{ A, B as C, type D }`
        if let open = clause.firstIndex(of: "{"), let close = clause.lastIndex(of: "}"), open < close {
            let inside = String(clause[clause.index(after: open)..<close])
            for raw in inside.split(separator: ",") {
                var item = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if item.hasPrefix("type ") { item = String(item.dropFirst(5)).trimmingCharacters(in: .whitespaces) }
                guard !item.isEmpty else { continue }
                let parts = item.components(separatedBy: " as ")
                if parts.count == 2 {
                    let orig = parts[0].trimmingCharacters(in: .whitespaces)
                    let local = parts[1].trimmingCharacters(in: .whitespaces)
                    if !orig.isEmpty, !local.isEmpty {
                        bindings.append(ImportedBinding(localName: local, exportedName: orig, specifier: spec))
                    }
                } else {
                    bindings.append(ImportedBinding(localName: item, exportedName: item, specifier: spec))
                }
            }
            // Check for default import before `{` (e.g. `import React, { useState } from "react"`)
            let before = clause[..<open].trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",")))
            if !before.isEmpty, !before.contains(" ") {
                bindings.append(ImportedBinding(localName: before, exportedName: "default", specifier: spec, isDefault: true))
            }
            continue
        }

        // Namespace import `* as ns`
        if let starRange = clause.range(of: "* as ") {
            let nsName = String(clause[starRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !nsName.isEmpty, !nsName.contains(" ") {
                bindings.append(ImportedBinding(localName: nsName, exportedName: nil, specifier: spec, isNamespace: true))
            }
            continue
        }

        // Default import `import Foo from "./foo"`
        if !clause.contains(" "), clause != "*" {
            bindings.append(ImportedBinding(localName: clause, exportedName: "default", specifier: spec, isDefault: true))
        }
    }
    return bindings
}

private func extractPythonImports(from text: String) -> [ImportedBinding] {
    var bindings: [ImportedBinding] = []
    for line in splitLines(text) {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if let m = trimmed.firstMatch(of: #/^from\s+([.\w]+)\s+import\s+(.+)$/#) {
            let mod = String(m.1)
            let list = String(m.2).replacingOccurrences(of: "(", with: "").replacingOccurrences(of: ")", with: "")
            for raw in list.split(separator: ",") {
                let item = raw.trimmingCharacters(in: .whitespaces)
                guard !item.isEmpty, item != "*" else { continue }
                let parts = item.components(separatedBy: " as ")
                if parts.count == 2 {
                    bindings.append(
                        ImportedBinding(
                            localName: parts[1].trimmingCharacters(in: .whitespaces),
                            exportedName: parts[0].trimmingCharacters(in: .whitespaces),
                            specifier: mod))
                } else {
                    bindings.append(ImportedBinding(localName: item, exportedName: item, specifier: mod))
                }
            }
        } else if let m = trimmed.firstMatch(of: #/^import\s+([\w.]+)(?:\s+as\s+(\w+))?/#) {
            let mod = String(m.1)
            let alias = m.2.map(String.init) ?? mod.split(separator: ".").last.map(String.init) ?? mod
            bindings.append(ImportedBinding(localName: alias, exportedName: nil, specifier: mod, isNamespace: true))
        }
    }
    return bindings
}

private func extractRustImports(from text: String) -> [ImportedBinding] {
    var bindings: [ImportedBinding] = []
    for line in splitLines(text) {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("use ") || trimmed.hasPrefix("pub use ") else { continue }
        let body = trimmed
            .replacingOccurrences(of: "pub use ", with: "")
            .replacingOccurrences(of: "use ", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "; "))
        if let open = body.firstIndex(of: "{"), let close = body.lastIndex(of: "}"), open < close {
            let prefix = String(body[..<open]).trimmingCharacters(in: CharacterSet(charactersIn: ": "))
            let inside = String(body[body.index(after: open)..<close])
            for raw in inside.split(separator: ",") {
                let item = raw.trimmingCharacters(in: .whitespaces)
                guard !item.isEmpty, item != "self", item != "*" else { continue }
                let parts = item.components(separatedBy: " as ")
                let orig = parts[0].trimmingCharacters(in: .whitespaces)
                let local = (parts.count == 2 ? parts[1] : parts[0]).trimmingCharacters(in: .whitespaces)
                bindings.append(ImportedBinding(localName: local, exportedName: orig, specifier: prefix))
            }
        } else if let sep = body.range(of: "::", options: .backwards) {
            let prefix = String(body[..<sep.lowerBound])
            let tail = String(body[sep.upperBound...])
            let parts = tail.components(separatedBy: " as ")
            let orig = parts[0].trimmingCharacters(in: .whitespaces)
            let local = (parts.count == 2 ? parts[1] : parts[0]).trimmingCharacters(in: .whitespaces)
            if !orig.isEmpty, orig != "*" {
                bindings.append(ImportedBinding(localName: local, exportedName: orig, specifier: prefix))
            }
        }
    }
    return bindings
}

private func extractGoImports(from text: String) -> [ImportedBinding] {
    var bindings: [ImportedBinding] = []
    for line in splitLines(text) {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if let m = trimmed.firstMatch(of: #/^(?:import\s+)?(?:(\w+)\s+)?"([^"]+)"/#) {
            let spec = String(m.2)
            let alias = m.1.map(String.init) ?? spec.split(separator: "/").last.map(String.init) ?? spec
            bindings.append(ImportedBinding(localName: alias, exportedName: nil, specifier: spec, isNamespace: true))
        }
    }
    return bindings
}

/// Normalizes a POSIX-like relative path (collapsing `.` and `..`).
private func normalizePath(_ raw: String) -> String {
    var parts: [Substring] = []
    for segment in raw.split(separator: "/") {
        if segment == "." || segment.isEmpty { continue }
        if segment == ".." {
            if !parts.isEmpty { parts.removeLast() }
        } else {
            parts.append(segment)
        }
    }
    return parts.joined(separator: "/")
}

/// Resolves an import specifier against `knownPaths` (the repository's file paths).
public func resolveImportPaths(specifier: String, from currentPath: String, knownPaths: Set<String>) -> [String] {
    let dir = (currentPath as NSString).deletingLastPathComponent
    let lang = defLang(for: currentPath)

    var bases: [String] = []
    switch lang {
    case .js:
        if specifier.hasPrefix(".") {
            let joined = dir.isEmpty ? specifier : "\(dir)/\(specifier)"
            bases.append(normalizePath(joined))
        } else if specifier.hasPrefix("@/") || specifier.hasPrefix("~/") {
            let tail = String(specifier.dropFirst(2))
            // Match the closest `src/` ancestor of `currentPath`, plus repo-root `src/`.
            if let srcRange = currentPath.range(of: "/src/") {
                let prefix = String(currentPath[..<srcRange.upperBound])
                bases.append(normalizePath(prefix + tail))
            } else if currentPath.hasPrefix("src/") {
                bases.append(normalizePath("src/" + tail))
            }
            bases.append(normalizePath("src/" + tail))
            bases.append(normalizePath(tail))
        } else {
            bases.append(normalizePath(specifier))
        }

        let exts = ["", ".ts", ".tsx", ".js", ".jsx", ".mts", ".cts", ".mjs", ".cjs"]
        let indexes = ["/index.ts", "/index.tsx", "/index.js", "/index.jsx"]
        var found: [String] = []
        for base in bases {
            // Strip `.js`/`.jsx` extension used in ESM TypeScript imports (`./foo.js` -> `./foo.ts`).
            var stems = [base]
            if base.hasSuffix(".js") { stems.append(String(base.dropLast(3))) }
            if base.hasSuffix(".jsx") { stems.append(String(base.dropLast(4))) }
            for stem in stems {
                for ext in exts {
                    let candidate = stem + ext
                    if knownPaths.contains(candidate), !found.contains(candidate) { found.append(candidate) }
                }
                for idx in indexes {
                    let candidate = stem + idx
                    if knownPaths.contains(candidate), !found.contains(candidate) { found.append(candidate) }
                }
            }
        }
        return found

    case .python:
        var dots = 0
        for ch in specifier { if ch == "." { dots += 1 } else { break } }
        let modTail = String(specifier.dropFirst(dots)).replacingOccurrences(of: ".", with: "/")
        if dots > 0 {
            var baseDir = dir
            for _ in 1..<dots { baseDir = (baseDir as NSString).deletingLastPathComponent }
            let joined = baseDir.isEmpty ? modTail : (modTail.isEmpty ? baseDir : "\(baseDir)/\(modTail)")
            bases.append(normalizePath(joined))
        } else {
            bases.append(normalizePath(modTail))
        }
        var found: [String] = []
        for base in bases where !base.isEmpty {
            for suffix in [".py", "/__init__.py", ".pyi"] {
                let candidate = base + suffix
                if knownPaths.contains(candidate), !found.contains(candidate) { found.append(candidate) }
            }
        }
        return found

    case .rust:
        let parts = specifier.split(separator: ":").map(String.init)
        var rel = ""
        if parts.first == "super" {
            let parent = (dir as NSString).deletingLastPathComponent
            let tail = parts.dropFirst().joined(separator: "/")
            rel = normalizePath(parent.isEmpty ? tail : "\(parent)/\(tail)")
        } else if parts.first == "self" {
            let tail = parts.dropFirst().joined(separator: "/")
            rel = normalizePath(dir.isEmpty ? tail : "\(dir)/\(tail)")
        } else if parts.first == "crate" {
            let tail = parts.dropFirst().joined(separator: "/")
            if let srcRange = currentPath.range(of: "/src/") {
                rel = normalizePath(String(currentPath[..<srcRange.upperBound]) + tail)
            } else {
                rel = normalizePath("src/" + tail)
            }
        }
        guard !rel.isEmpty else { return [] }
        return ["\(rel).rs", "\(rel)/mod.rs"].filter { knownPaths.contains($0) }

    case .go:
        let suffix = "/\(specifier)"
        return knownPaths.filter {
            $0.hasSuffix(".go") && !$0.hasSuffix("_test.go")
                && (("/" + ($0 as NSString).deletingLastPathComponent).hasSuffix(suffix))
        }.sorted()

    default:
        return []
    }
}

// MARK: - Line Definition Classification

private struct LineDefinition {
    var line: Int
    var column: Int
    var kind: DefinitionKind
    var exported: Bool
    var preview: String
}

private func isCommentLine(_ trimmed: String) -> Bool {
    trimmed.hasPrefix("//")
        || trimmed.hasPrefix("/*")
        || trimmed.hasPrefix("*")
        || trimmed.hasPrefix("--")
        || (trimmed.hasPrefix("#") && !trimmed.hasPrefix("#define "))
}

private func wholeWordColumn(of symbol: String, in line: String, after minColumn: Int = 0) -> Int? {
    let ns = line as NSString
    let symNS = symbol as NSString
    let symLen = symNS.length
    guard symLen > 0, ns.length >= symLen else { return nil }

    var searchFrom = max(0, minColumn)
    while searchFrom + symLen <= ns.length {
        let found = ns.range(of: symbol, options: .literal, range: NSRange(location: searchFrom, length: ns.length - searchFrom))
        guard found.location != NSNotFound else { return nil }
        let beforeOK = found.location == 0 || !isIdentContinue(ns.character(at: found.location - 1))
        let afterPos = NSMaxRange(found)
        let afterOK = afterPos == ns.length || !isIdentContinue(ns.character(at: afterPos))
        if beforeOK && afterOK { return found.location }
        searchFrom = found.location + 1
    }
    return nil
}

private func classifyLine(
    _ line: String,
    lineNumber: Int,
    symbol: String,
    escapedSymbol: String,
    lang: DefLang
) -> LineDefinition? {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    guard !trimmed.isEmpty, !isCommentLine(trimmed) else { return nil }

    // Skip import/use statements (they reference symbols rather than defining them).
    if trimmed.hasPrefix("import ") || trimmed.hasPrefix("import{") || trimmed.hasPrefix("use ") { return nil }
    if lang == .python, trimmed.hasPrefix("from "), trimmed.contains(" import ") { return nil }

    // Ensure the symbol appears as a whole word on this line.
    guard wholeWordColumn(of: symbol, in: line) != nil else { return nil }

    switch lang {
    case .js:
        return classifyJSLine(line, trimmed: trimmed, lineNumber: lineNumber, symbol: symbol, escaped: escapedSymbol)
    case .swift:
        return classifySwiftLine(line, trimmed: trimmed, lineNumber: lineNumber, symbol: symbol, escaped: escapedSymbol)
    case .python:
        return classifyPythonLine(line, trimmed: trimmed, lineNumber: lineNumber, symbol: symbol, escaped: escapedSymbol)
    case .go:
        return classifyGoLine(line, trimmed: trimmed, lineNumber: lineNumber, symbol: symbol, escaped: escapedSymbol)
    case .rust:
        return classifyRustLine(line, trimmed: trimmed, lineNumber: lineNumber, symbol: symbol, escaped: escapedSymbol)
    case .cfamily:
        return classifyCFamilyLine(line, trimmed: trimmed, lineNumber: lineNumber, symbol: symbol, escaped: escapedSymbol)
    case .ruby:
        return classifyRubyLine(line, trimmed: trimmed, lineNumber: lineNumber, symbol: symbol, escaped: escapedSymbol)
    case .css:
        return classifyCSSLine(line, trimmed: trimmed, lineNumber: lineNumber, symbol: symbol, escaped: escapedSymbol)
    case .other:
        return classifyGenericLine(line, trimmed: trimmed, lineNumber: lineNumber, symbol: symbol, escaped: escapedSymbol)
    }
}

private func matchFirst(_ pattern: String, in text: String) -> NSTextCheckingResult? {
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
    return regex.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length))
}

private func classifyJSLine(
    _ line: String, trimmed: String, lineNumber: Int, symbol: String, escaped: String
) -> LineDefinition? {
    let exported = trimmed.hasPrefix("export ")

    // Skip re-export lines (`export { foo } from "./bar"`), they're not primary definitions.
    if exported, trimmed.contains(" from "), trimmed.contains("{") { return nil }

    // function / class / interface / type / enum / namespace
    if let m = matchFirst(
        #"^(?:export\s+)?(?:default\s+)?(?:declare\s+)?(?:abstract\s+)?(?:async\s+)?(function\*?|class|interface|type|enum|namespace|module)\s+(\#(escaped))\b"#,
        in: trimmed
    ) {
        let ns = trimmed as NSString
        let kw = ns.substring(with: m.range(at: 1))
        let kind: DefinitionKind = kw.hasPrefix("function") ? .function : .type
        let col = wholeWordColumn(of: symbol, in: line) ?? 0
        return LineDefinition(line: lineNumber, column: col, kind: kind, exported: exported, preview: trimmed)
    }

    // const / let / var declaration (including arrow functions & React components)
    if let m = matchFirst(
        #"^(?:export\s+)?(?:declare\s+)?(const|let|var)\s+(\#(escaped))\b(?:\s*:\s*[^=]+)?(?:\s*=|\s*;|\s*$)"#,
        in: trimmed
    ) {
        let ns = trimmed as NSString
        let kw = ns.substring(with: m.range(at: 1))
        let isFunction = trimmed.contains("=>") || trimmed.contains("function(") || trimmed.contains("function ")
            || trimmed.contains("React.memo(") || trimmed.contains("memo(") || trimmed.contains("forwardRef(")
        let kind: DefinitionKind = isFunction ? .function : (kw == "const" ? .constant : .variable)
        let col = wholeWordColumn(of: symbol, in: line) ?? 0
        return LineDefinition(line: lineNumber, column: col, kind: kind, exported: exported, preview: trimmed)
    }

    // Class / object method: `async foo(...)` / `public static foo<T>(...)` / `get foo()`
    if matchFirst(
        #"^(?:(?:public|private|protected|static|readonly|override|abstract|async|get|set)\s+|\*\s*)*\#(escaped)\s*(?:<[^>]*>)?\s*\([^)]*\)\s*(?::\s*[^=;]+)?\s*\{"#,
        in: trimmed
    ) != nil {
        let col = wholeWordColumn(of: symbol, in: line) ?? 0
        return LineDefinition(line: lineNumber, column: col, kind: .method, exported: false, preview: trimmed)
    }

    // Object literal method/property or interface/type field: `foo: ...` or `foo?: ...` or `foo(...): ...;`
    if matchFirst(
        #"^(?:(?:public|private|protected|static|readonly)\s+)*\#(escaped)\??\s*(?:<[^>]*>)?\s*\([^)]*\)\s*:"#,
        in: trimmed
    ) != nil {
        let col = wholeWordColumn(of: symbol, in: line) ?? 0
        return LineDefinition(line: lineNumber, column: col, kind: .method, exported: false, preview: trimmed)
    }
    if matchFirst(
        #"^(?:(?:public|private|protected|static|readonly)\s+)*\#(escaped)\??\s*:\s*\S"#,
        in: trimmed
    ) != nil {
        // Avoid matching switch `case foo:` or ternary `? a : b`
        if !trimmed.hasPrefix("case ") {
            let isMethod = trimmed.contains("=>") || trimmed.contains("function(") || trimmed.contains("function ")
            let col = wholeWordColumn(of: symbol, in: line) ?? 0
            return LineDefinition(
                line: lineNumber, column: col, kind: isMethod ? .method : .property, exported: false, preview: trimmed)
        }
    }

    // Enum member: `Foo = "foo",` or `Foo,`
    if matchFirst(#"^\#(escaped)\s*(?:=[^=]|,\s*$)"#, in: trimmed) != nil, line.hasPrefix(" ") || line.hasPrefix("\t") {
        let col = wholeWordColumn(of: symbol, in: line) ?? 0
        return LineDefinition(line: lineNumber, column: col, kind: .enumCase, exported: false, preview: trimmed)
    }

    return nil
}

private func classifySwiftLine(
    _ line: String, trimmed: String, lineNumber: Int, symbol: String, escaped: String
) -> LineDefinition? {
    let exported = trimmed.contains("public ") || trimmed.contains("open ")
    let modifiers =
        #"(?:(?:@\w+(?:\([^)]*\))?|public|private|fileprivate|internal|open|static|class|final|override|mutating|nonmutating|nonisolated|indirect|convenience|required|weak|unowned|lazy|consuming|borrowing|distributed|async|package)\s+)*"#

    if let m = matchFirst(
        #"^\#(modifiers)(func|class|struct|enum|protocol|actor|typealias|associatedtype|macro)\s+`?\#(escaped)`?\b"#,
        in: trimmed
    ) {
        let kw = (trimmed as NSString).substring(with: m.range(at: 1))
        let isIndented = line.hasPrefix(" ") || line.hasPrefix("\t")
        let kind: DefinitionKind =
            kw == "func" || kw == "macro" ? (isIndented ? .method : .function) : .type
        let col = wholeWordColumn(of: symbol, in: line) ?? 0
        return LineDefinition(line: lineNumber, column: col, kind: kind, exported: exported, preview: trimmed)
    }

    if let m = matchFirst(
        #"^\#(modifiers)(let|var)\s+`?\#(escaped)`?\b"#,
        in: trimmed
    ) {
        let kw = (trimmed as NSString).substring(with: m.range(at: 1))
        let isIndented = line.hasPrefix(" ") || line.hasPrefix("\t")
        let kind: DefinitionKind = isIndented ? .property : (kw == "let" ? .constant : .variable)
        let col = wholeWordColumn(of: symbol, in: line) ?? 0
        return LineDefinition(line: lineNumber, column: col, kind: kind, exported: exported, preview: trimmed)
    }

    // Enum case: `case foo`, `case a, foo, b`, `indirect case foo(...)`
    if matchFirst(#"^(?:indirect\s+)?case\s+(?:[^:=\n]*,\s*)?`?\#(escaped)`?\b(?:\s*[\(=,]|$)"#, in: trimmed) != nil,
        !trimmed.hasSuffix(":")
    {
        let col = wholeWordColumn(of: symbol, in: line) ?? 0
        return LineDefinition(line: lineNumber, column: col, kind: .enumCase, exported: exported, preview: trimmed)
    }

    return nil
}

private func classifyPythonLine(
    _ line: String, trimmed: String, lineNumber: Int, symbol: String, escaped: String
) -> LineDefinition? {
    let isIndented = line.hasPrefix(" ") || line.hasPrefix("\t")
    if matchFirst(#"^(?:async\s+)?def\s+\#(escaped)\s*\("#, in: trimmed) != nil {
        let col = wholeWordColumn(of: symbol, in: line) ?? 0
        return LineDefinition(
            line: lineNumber, column: col, kind: isIndented ? .method : .function, exported: !symbol.hasPrefix("_"),
            preview: trimmed)
    }
    if matchFirst(#"^class\s+\#(escaped)\b"#, in: trimmed) != nil {
        let col = wholeWordColumn(of: symbol, in: line) ?? 0
        return LineDefinition(
            line: lineNumber, column: col, kind: .type, exported: !symbol.hasPrefix("_"), preview: trimmed)
    }
    if matchFirst(#"^\#(escaped)\s*(?::\s*[^=]+)?=\s*(?!=)"#, in: trimmed) != nil {
        let col = wholeWordColumn(of: symbol, in: line) ?? 0
        let isConst = symbol == symbol.uppercased() && symbol.contains(where: \.isLetter)
        return LineDefinition(
            line: lineNumber, column: col, kind: isConst ? .constant : (isIndented ? .variable : .property),
            exported: !isIndented && !symbol.hasPrefix("_"), preview: trimmed)
    }
    return nil
}

private func classifyGoLine(
    _ line: String, trimmed: String, lineNumber: Int, symbol: String, escaped: String
) -> LineDefinition? {
    let exported = symbol.first?.isUppercase == true
    if matchFirst(#"^func\s+\([^)]+\)\s+\#(escaped)\b"#, in: trimmed) != nil {
        let col = wholeWordColumn(of: symbol, in: line) ?? 0
        return LineDefinition(line: lineNumber, column: col, kind: .method, exported: exported, preview: trimmed)
    }
    if matchFirst(#"^func\s+\#(escaped)\b"#, in: trimmed) != nil {
        let col = wholeWordColumn(of: symbol, in: line) ?? 0
        return LineDefinition(line: lineNumber, column: col, kind: .function, exported: exported, preview: trimmed)
    }
    if matchFirst(#"^type\s+\#(escaped)\b"#, in: trimmed) != nil {
        let col = wholeWordColumn(of: symbol, in: line) ?? 0
        return LineDefinition(line: lineNumber, column: col, kind: .type, exported: exported, preview: trimmed)
    }
    if let m = matchFirst(#"^(const|var)\s+\#(escaped)\b"#, in: trimmed) {
        let kw = (trimmed as NSString).substring(with: m.range(at: 1))
        let col = wholeWordColumn(of: symbol, in: line) ?? 0
        return LineDefinition(
            line: lineNumber, column: col, kind: kw == "const" ? .constant : .variable, exported: exported,
            preview: trimmed)
    }
    // Struct field or grouped const/var entry
    if (line.hasPrefix("\t") || line.hasPrefix(" ")),
        matchFirst(#"^\#(escaped)\s+(?:=|[\w*\[\]])"#, in: trimmed) != nil,
        !trimmed.contains(":=")
    {
        let col = wholeWordColumn(of: symbol, in: line) ?? 0
        return LineDefinition(line: lineNumber, column: col, kind: .property, exported: exported, preview: trimmed)
    }
    if matchFirst(#"^\#(escaped)\s*:="#, in: trimmed) != nil {
        let col = wholeWordColumn(of: symbol, in: line) ?? 0
        return LineDefinition(line: lineNumber, column: col, kind: .variable, exported: false, preview: trimmed)
    }
    return nil
}

private func classifyRustLine(
    _ line: String, trimmed: String, lineNumber: Int, symbol: String, escaped: String
) -> LineDefinition? {
    let exported = trimmed.hasPrefix("pub ") || trimmed.hasPrefix("pub(")
    if let m = matchFirst(
        #"^(?:pub(?:\([^)]*\))?\s+)?(?:(?:async|unsafe|const|default|extern(?:\s+"[^"]+")?)\s+)*(fn|struct|enum|trait|type|const|static|mod)\s+\#(escaped)\b"#,
        in: trimmed
    ) {
        let kw = (trimmed as NSString).substring(with: m.range(at: 1))
        let isIndented = line.hasPrefix(" ") || line.hasPrefix("\t")
        let kind: DefinitionKind = switch kw {
        case "fn": isIndented ? .method : .function
        case "const", "static": .constant
        case "mod": .module
        default: .type
        }
        let col = wholeWordColumn(of: symbol, in: line) ?? 0
        return LineDefinition(line: lineNumber, column: col, kind: kind, exported: exported, preview: trimmed)
    }
    if matchFirst(#"^macro_rules!\s+\#(escaped)\b"#, in: trimmed) != nil {
        let col = wholeWordColumn(of: symbol, in: line) ?? 0
        return LineDefinition(line: lineNumber, column: col, kind: .function, exported: exported, preview: trimmed)
    }
    return nil
}

private func classifyCFamilyLine(
    _ line: String, trimmed: String, lineNumber: Int, symbol: String, escaped: String
) -> LineDefinition? {
    let exported = trimmed.hasPrefix("public ") || trimmed.hasPrefix("export ")
    if matchFirst(#"^#\s*define\s+\#(escaped)\b"#, in: trimmed) != nil {
        let col = wholeWordColumn(of: symbol, in: line) ?? 0
        return LineDefinition(line: lineNumber, column: col, kind: .constant, exported: true, preview: trimmed)
    }
    if matchFirst(
        #"^(?:(?:public|private|protected|internal|static|final|abstract|sealed|data|open|override|virtual|inline|extern|async|suspend|constexpr)\s+)*(?:class|struct|enum|interface|record|union|namespace|object|trait|@interface|@implementation|@protocol)\s+\#(escaped)\b"#,
        in: trimmed
    ) != nil {
        let col = wholeWordColumn(of: symbol, in: line) ?? 0
        return LineDefinition(line: lineNumber, column: col, kind: .type, exported: exported, preview: trimmed)
    }
    if matchFirst(
        #"^(?:(?:public|private|protected|internal|static|final|abstract|override|virtual|inline|extern|async|suspend|fun|def)\s+)+\#(escaped)\s*(?:<[^>]*>)?\s*\("#,
        in: trimmed
    ) != nil {
        let col = wholeWordColumn(of: symbol, in: line) ?? 0
        return LineDefinition(line: lineNumber, column: col, kind: .function, exported: exported, preview: trimmed)
    }
    // C/C++/Java method or function with return type: `Type foo(...) {`
    if !trimmed.contains("="),
        !trimmed.hasPrefix("return "),
        matchFirst(
            #"^(?:[\w:~<>*&\[\]]+\s+){1,4}\#(escaped)\s*(?:<[^>]*>)?\s*\([^;]*\)\s*(?:const\s*)?(?:noexcept\s*)?(?:override\s*)?(?:\{|throws\b)"#,
            in: trimmed
        ) != nil
    {
        let col = wholeWordColumn(of: symbol, in: line) ?? 0
        return LineDefinition(line: lineNumber, column: col, kind: .function, exported: exported, preview: trimmed)
    }
    return nil
}

private func classifyRubyLine(
    _ line: String, trimmed: String, lineNumber: Int, symbol: String, escaped: String
) -> LineDefinition? {
    if matchFirst(#"^(?:def|defp|defmacro)\s+(?:self\.)?\#(escaped)\b"#, in: trimmed) != nil {
        let col = wholeWordColumn(of: symbol, in: line) ?? 0
        return LineDefinition(line: lineNumber, column: col, kind: .function, exported: true, preview: trimmed)
    }
    if matchFirst(#"^(?:class|module|defmodule)\s+(?:[\w:.]+::)?\#(escaped)\b"#, in: trimmed) != nil {
        let col = wholeWordColumn(of: symbol, in: line) ?? 0
        return LineDefinition(line: lineNumber, column: col, kind: .type, exported: true, preview: trimmed)
    }
    return nil
}

private func classifyCSSLine(
    _ line: String, trimmed: String, lineNumber: Int, symbol: String, escaped: String
) -> LineDefinition? {
    if matchFirst(#"^--\#(escaped)\s*:"#, in: trimmed) != nil {
        let col = wholeWordColumn(of: symbol, in: line) ?? 0
        return LineDefinition(line: lineNumber, column: col, kind: .variable, exported: true, preview: trimmed)
    }
    if matchFirst(#"^[.#]\#(escaped)\b"#, in: trimmed) != nil {
        let col = wholeWordColumn(of: symbol, in: line) ?? 0
        return LineDefinition(line: lineNumber, column: col, kind: .type, exported: true, preview: trimmed)
    }
    return nil
}

private func classifyGenericLine(
    _ line: String, trimmed: String, lineNumber: Int, symbol: String, escaped: String
) -> LineDefinition? {
    if matchFirst(
        #"^(?:export\s+|pub\s+|public\s+)?(?:function|func|fn|def|class|struct|enum|interface|type|protocol|trait|module)\s+\#(escaped)\b"#,
        in: trimmed
    ) != nil {
        let col = wholeWordColumn(of: symbol, in: line) ?? 0
        return LineDefinition(line: lineNumber, column: col, kind: .function, exported: false, preview: trimmed)
    }
    return nil
}

// MARK: - Enclosing Type & Proximity Scoring

private func fileStem(_ path: String) -> String {
    let base = path.split(separator: "/").last.map(String.init) ?? path
    if let dot = base.lastIndex(of: ".") { return String(base[..<dot]) }
    return base
}

private func directorySegments(_ path: String) -> [Substring] {
    let dir = (path as NSString).deletingLastPathComponent
    return dir.isEmpty ? [] : dir.split(separator: "/")
}

private func directoryProximityScore(_ path: String, to currentPath: String) -> Int {
    let a = directorySegments(path)
    let b = directorySegments(currentPath)
    if a == b { return 60 }
    var common = 0
    for (x, y) in zip(a, b) {
        if x == y { common += 1 } else { break }
    }
    return common * 8
}

/// Scans backwards from `lineIndex` to see if `qualifier` matches an enclosing class/struct/enum/extension/impl.
private func enclosingTypeMatches(_ qualifier: String, in lines: [String], above lineIndex: Int) -> Bool {
    let escaped = NSRegularExpression.escapedPattern(for: qualifier)
    let pattern = #"(?:class|struct|enum|protocol|actor|extension|interface|impl|object|module|namespace)\s+(?:[^\{\n]*\b)?\#(escaped)\b"#
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return false }
    let start = max(0, lineIndex - 200)
    for i in stride(from: lineIndex, through: start, by: -1) {
        let line = lines[i]
        let ns = line as NSString
        if regex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) != nil {
            return true
        }
    }
    return false
}

/// Follows one level of JS/TS barrel re-exports (`export { Foo } from "./actual"` or `export * from "./actual"`).
private func followBarrelReexport(
    symbol: String,
    in barrelPath: String,
    filesByPath: [String: String],
    knownPaths: Set<String>
) -> [(path: String, symbol: String)] {
    guard let text = filesByPath[barrelPath] else { return [] }
    var out: [(path: String, symbol: String)] = []
    for binding in extractJSImports(from: text) where binding.localName == symbol {
        let resolved = resolveImportPaths(specifier: binding.specifier, from: barrelPath, knownPaths: knownPaths)
        for path in resolved {
            out.append((path, binding.exportedName ?? symbol))
        }
    }
    // Also check `export * from "./sub"`
    let starPattern = #"(?:^|\n)[ \t]*export[ \t]+\*[ \t]+from[ \t]+["']([^"'\n]+)["']"#
    if let regex = try? NSRegularExpression(pattern: starPattern) {
        let ns = text as NSString
        for m in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let spec = ns.substring(with: m.range(at: 1))
            for path in resolveImportPaths(specifier: spec, from: barrelPath, knownPaths: knownPaths) {
                out.append((path, symbol))
            }
        }
    }
    return out
}

// MARK: - Main Definition Lookup

/// Finds and ranks definitions for `token` clicked at `(currentPath, currentLine)` across `files`.
public func findDefinitions(
    in files: [SearchableFile],
    token: SymbolToken,
    currentPath: String,
    currentLine: Int? = nil,
    currentText: String? = nil,
    maxResults: Int = 25
) -> DefinitionResult {
    let knownPaths = Set(files.map(\.path))
    var filesByPath: [String: String] = [:]
    filesByPath.reserveCapacity(files.count)
    for file in files {
        if let text = file.text { filesByPath[file.path] = text }
    }
    if let currentText { filesByPath[currentPath] = currentText }

    // 1. Direct Cmd-click on an import path string -> jump straight to line 1 of the resolved file.
    if token.isImportPath {
        let resolved = resolveImportPaths(specifier: token.name, from: currentPath, knownPaths: knownPaths)
        let targets = resolved.map { path in
            let firstLine = filesByPath[path]?.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? path
            return DefinitionTarget(
                path: path, line: 1, column: 0, length: 0, kind: .module,
                preview: firstLine.trimmingCharacters(in: .whitespaces), score: 2000)
        }
        return DefinitionResult(targets: targets, alreadyAtDefinition: false)
    }

    let sourceText = filesByPath[currentPath] ?? ""
    let imports = extractImports(from: sourceText, path: currentPath)

    // Map target file path -> preferred symbol name to search for in that file (handles `import { Orig as Local }`).
    var importedFileTargets: [String: (symbol: String, isDefault: Bool)] = [:]
    for binding in imports {
        if !token.isMemberAccess, binding.localName == token.name {
            let resolved = resolveImportPaths(specifier: binding.specifier, from: currentPath, knownPaths: knownPaths)
            let targetSym = binding.isDefault ? token.name : (binding.exportedName ?? token.name)
            for path in resolved {
                importedFileTargets[path] = (targetSym, binding.isDefault)
                for reexported in followBarrelReexport(
                    symbol: targetSym, in: path, filesByPath: filesByPath, knownPaths: knownPaths)
                {
                    if importedFileTargets[reexported.path] == nil {
                        importedFileTargets[reexported.path] = (reexported.symbol, false)
                    }
                }
            }
        } else if token.isMemberAccess, let qualifier = token.qualifier, binding.isNamespace, binding.localName == qualifier {
            let resolved = resolveImportPaths(specifier: binding.specifier, from: currentPath, knownPaths: knownPaths)
            for path in resolved {
                importedFileTargets[path] = (token.name, false)
            }
        }
    }

    let currentLang = defLang(for: currentPath)
    let currentIsTest = isTestPath(currentPath)
    let defaultEscaped = NSRegularExpression.escapedPattern(for: token.name)

    var candidates: [DefinitionTarget] = []
    var seen = Set<String>()
    var clickedWasDefinition = false

    func scanFile(path: String, text: String) {
        let importInfo = importedFileTargets[path]
        let searchSymbol = importInfo?.symbol ?? token.name
        let isDefaultImport = importInfo?.isDefault ?? false

        // Quick substring skip before splitting lines.
        let hasSymbol = text.contains(searchSymbol)
        let hasDefaultExport = isDefaultImport && text.contains("export default")
        guard hasSymbol || hasDefaultExport else { return }

        let lang = defLang(for: path)
        let escaped = searchSymbol == token.name ? defaultEscaped : NSRegularExpression.escapedPattern(for: searchSymbol)
        let lines = splitLines(text)
        let isSameFile = path == currentPath
        let isImportedTarget = importInfo != nil
        let isTest = isTestPath(path)
        let isVendored = isVendoredPath(path)
        let qualifierMatchesStem = token.qualifier.map {
            fileStem(path).caseInsensitiveCompare($0) == .orderedSame
        } ?? false

        for (index, line) in lines.enumerated() {
            let lineNumber = index + 1
            var matched = classifyLine(line, lineNumber: lineNumber, symbol: searchSymbol, escapedSymbol: escaped, lang: lang)

            // Handle `export default function (...)` or `export default class ...` when jumped via a default import.
            if matched == nil, isDefaultImport {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("export default ") {
                    let col = wholeWordColumn(of: "default", in: line) ?? 0
                    matched = LineDefinition(line: lineNumber, column: col, kind: .function, exported: true, preview: trimmed)
                }
            }

            guard let def = matched else { continue }

            // Skip the exact line the user clicked on, noting that it is itself a definition.
            if isSameFile, let currentLine, lineNumber == currentLine {
                clickedWasDefinition = true
                continue
            }

            let key = "\(path):\(lineNumber)"
            guard seen.insert(key).inserted else { continue }

            var score = 0
            if isImportedTarget { score += 1000 }
            if isSameFile {
                score += 500
                // Prefer declarations preceding the clicked line in the same file (e.g. local vars/helpers).
                if let currentLine, lineNumber < currentLine {
                    score += 30
                }
            }
            if def.exported { score += 120 }

            switch def.kind {
            case .type: score += 85
            case .function: score += 80
            case .method: score += token.isMemberAccess ? 110 : 70
            case .enumCase: score += token.isMemberAccess ? 105 : 65
            case .property: score += token.isMemberAccess ? 90 : 50
            case .constant: score += token.isMemberAccess ? 85 : 55
            case .variable: score += 25
            case .module: score += 60
            }

            if let qualifier = token.qualifier {
                if qualifierMatchesStem { score += 200 }
                if enclosingTypeMatches(qualifier, in: lines, above: index) { score += 260 }
            }

            if lang == currentLang, lang != .other { score += 100 }
            score += directoryProximityScore(path, to: currentPath)

            if isTest && !currentIsTest { score -= 90 }
            if isVendored { score -= 250 }

            let targetLen = (isDefaultImport && !line.contains(searchSymbol)) ? "default".utf16.count : searchSymbol.utf16.count
            candidates.append(
                DefinitionTarget(
                    path: path,
                    line: def.line,
                    column: def.column,
                    length: targetLen,
                    kind: def.kind,
                    preview: String(def.preview.prefix(160)),
                    score: score))
        }
    }

    // Always scan the current file first (even if not present in `files`, e.g. unsaved/changed content).
    if let currentText = filesByPath[currentPath] {
        scanFile(path: currentPath, text: currentText)
    }

    for file in files where file.path != currentPath {
        guard let text = file.text else { continue }
        scanFile(path: file.path, text: text)
    }

    candidates.sort { a, b in
        if a.score != b.score { return a.score > b.score }
        if a.path != b.path { return a.path < b.path }
        return a.line < b.line
    }

    let trimmed = Array(candidates.prefix(maxResults))
    return DefinitionResult(
        targets: trimmed,
        alreadyAtDefinition: trimmed.isEmpty && clickedWasDefinition)
}

/// Returns candidate file paths for a local checkout definition lookup given the current file's imports.
public func extraDefinitionSymbols(for token: SymbolToken, currentPath: String, currentText: String) -> [String] {
    guard !token.isImportPath else { return [] }
    let imports = extractImports(from: currentText, path: currentPath)
    var symbols: [String] = [token.name]
    for binding in imports where !token.isMemberAccess && binding.localName == token.name {
        if let exported = binding.exportedName, exported != "default", !symbols.contains(exported) {
            symbols.append(exported)
        }
    }
    return symbols
}
