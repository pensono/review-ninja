import AppKit
import Highlightr
import ReviewCore

/// A stretch of one line drawn in one color. Offsets are UTF-16, within the line.
struct ColorRun {
    var range: NSRange
    var color: NSColor
}

/// Syntax colors for a diff, by row.
final class DiffHighlight {
    let rows: [[ColorRun]]

    init(rows: [[ColorRun]]) {
        self.rows = rows
    }
}

/// Files longer than this are shown without syntax colors.
private let maxHighlightLength = 1_500_000

private let languagesByExtension: [String: String] = [
    "ts": "typescript", "tsx": "typescript", "mts": "typescript", "cts": "typescript",
    "js": "javascript", "jsx": "javascript", "mjs": "javascript", "cjs": "javascript",
    "json": "json", "jsonc": "json", "webmanifest": "json",
    "py": "python", "rb": "ruby", "rake": "ruby", "gemspec": "ruby",
    "go": "go", "rs": "rust", "swift": "swift", "kt": "kotlin", "kts": "kotlin",
    "java": "java", "scala": "scala", "groovy": "groovy", "gradle": "groovy",
    "c": "c", "h": "c", "cpp": "cpp", "cc": "cpp", "cxx": "cpp", "hpp": "cpp", "hh": "cpp",
    "m": "objectivec", "mm": "objectivec", "cs": "csharp", "fs": "fsharp",
    "php": "php", "pl": "perl", "pm": "perl", "lua": "lua", "r": "r", "dart": "dart",
    "ex": "elixir", "exs": "elixir", "erl": "erlang", "hs": "haskell", "ml": "ocaml", "clj": "clojure",
    "sh": "bash", "bash": "bash", "zsh": "bash", "fish": "bash", "ps1": "powershell",
    "yml": "yaml", "yaml": "yaml", "toml": "ini", "ini": "ini", "cfg": "ini", "conf": "ini",
    "md": "markdown", "markdown": "markdown", "mdx": "markdown",
    "html": "xml", "htm": "xml", "xml": "xml", "svg": "xml", "plist": "xml", "vue": "xml",
    "css": "css", "scss": "scss", "less": "less",
    "sql": "sql", "graphql": "graphql", "gql": "graphql", "proto": "protobuf",
    "tf": "ini", "mk": "makefile", "cmake": "cmake", "diff": "diff", "patch": "diff",
]

private let languagesByName: [String: String] = [
    "dockerfile": "dockerfile", "makefile": "makefile", "gemfile": "ruby", "rakefile": "ruby",
    "podfile": "ruby", "brewfile": "ruby", "cmakelists.txt": "cmake", "go.mod": "go",
    ".bashrc": "bash", ".zshrc": "bash", ".gitignore": "ini", ".editorconfig": "ini", ".npmrc": "ini",
]

/// Colors source code with highlight.js. All work happens on one background
/// queue, because the JavaScript engine behind it is not thread-safe.
final class SyntaxHighlighter: @unchecked Sendable {
    static let shared = SyntaxHighlighter()

    private let queue = DispatchQueue(label: "review-ninja.highlight", qos: .userInitiated)
    private var engine: Highlightr?
    private var loadedTheme: String?
    private var supported: Set<String> = []

    private func language(for path: String) -> String? {
        let name = (path as NSString).lastPathComponent.lowercased()
        var candidate = languagesByName[name]
        if candidate == nil, name.hasPrefix("dockerfile") { candidate = "dockerfile" }
        if candidate == nil { candidate = languagesByExtension[(name as NSString).pathExtension] }
        guard let candidate, supported.contains(candidate) else { return nil }
        return candidate
    }

    /// Starts the JavaScript engine ahead of the first file, since starting it takes a while.
    func warmUp() {
        queue.async { self.startEngine() }
    }

    private func startEngine() {
        guard engine == nil else { return }
        engine = Highlightr()
        engine?.ignoreIllegals = true
        supported = Set(engine?.supportedLanguages() ?? [])
    }

    /// Colors each row of a diff. Returns nil when the file's language is
    /// unknown or the file is too large.
    func highlight(_ diff: FileDiff, path: String, dark: Bool) async -> DiffHighlight? {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: self.highlightNow(diff, path: path, dark: dark))
            }
        }
    }

    private func highlightNow(_ diff: FileDiff, path: String, dark: Bool) -> DiffHighlight? {
        startEngine()
        guard let engine, let language = language(for: path) else { return nil }
        let theme = dark ? "xcode-dark" : "xcode"
        if loadedTheme != theme {
            guard engine.setTheme(to: theme) else { return nil }
            loadedTheme = theme
        }

        // Each side of the diff is colored as the continuous file it came from,
        // so that multi-line constructs such as comments carry across rows.
        var rows = [[ColorRun]](repeating: [], count: diff.rows.count)
        let newSide = diff.rows.indices.filter { diff.rows[$0].kind != .del }
        let oldSide = diff.rows.indices.filter { diff.rows[$0].kind == .del }
        let hasDeletions = !oldSide.isEmpty
        guard color(newSide, of: diff, language: language, with: engine, into: &rows) else { return nil }
        if hasDeletions {
            // Deleted lines need the old file around them for the same reason.
            let oldFile = diff.rows.indices.filter { diff.rows[$0].kind != .add }
            var oldRows = [[ColorRun]](repeating: [], count: diff.rows.count)
            if color(oldFile, of: diff, language: language, with: engine, into: &oldRows) {
                for index in oldSide { rows[index] = oldRows[index] }
            }
        }
        return DiffHighlight(rows: rows)
    }

    private func color(
        _ indices: [Int], of diff: FileDiff, language: String, with engine: Highlightr, into rows: inout [[ColorRun]]
    ) -> Bool {
        let text = indices.map { diff.rows[$0].text }.joined(separator: "\n")
        let length = (text as NSString).length
        guard length <= maxHighlightLength else { return false }
        guard let highlighted = engine.highlight(text, as: language) else { return false }
        // Offsets are only meaningful if the highlighter returned the text unchanged.
        guard highlighted.length == length else { return false }

        var lineStarts: [Int] = []
        lineStarts.reserveCapacity(indices.count)
        var offset = 0
        for index in indices {
            lineStarts.append(offset)
            offset += (diff.rows[index].text as NSString).length + 1
        }

        var line = 0
        highlighted.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: length)) { value, range, _ in
            guard let color = value as? NSColor else { return }
            var start = range.location
            let end = range.location + range.length
            // A run can span several lines; give each line its part.
            while start < end, line < indices.count {
                let lineStart = lineStarts[line]
                let lineEnd = lineStart + (diff.rows[indices[line]].text as NSString).length
                if start > lineEnd {
                    line += 1
                    continue
                }
                let stop = min(end, lineEnd)
                if stop > start {
                    rows[indices[line]].append(
                        ColorRun(range: NSRange(location: start - lineStart, length: stop - start), color: color))
                }
                if end > lineEnd {
                    line += 1
                    start = lineEnd + 1
                } else {
                    start = end
                }
            }
        }
        return true
    }
}
