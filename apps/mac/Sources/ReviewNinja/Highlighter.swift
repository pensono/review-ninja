import AppKit
import Highlightr
import ReviewCore

/// The kinds of code in a diff, by row, with offsets within each row.
final class DiffHighlight: Sendable {
    let rows: [[TokenRun]]

    init(rows: [[TokenRun]]) {
        self.rows = rows
    }
}

/// A syntax theme's colors, ready to draw with.
struct SyntaxColors: Equatable {
    let theme: SyntaxTheme
    private let colors: [SyntaxKind: NSColor]

    init(_ theme: SyntaxTheme) {
        self.theme = theme
        colors = theme.colors.compactMapValues { hex in
            SyntaxTheme.rgb(hex).map { NSColor(srgbRed: $0.red, green: $0.green, blue: $0.blue, alpha: 1) }
        }
    }

    func color(_ kind: TokenKind) -> NSColor? {
        switch kind {
        case .syntax(let kind): colors[kind]
        case .inserted: Theme.addText
        case .deleted: Theme.delText
        }
    }

    static func == (lhs: SyntaxColors, rhs: SyntaxColors) -> Bool { lhs.theme == rhs.theme }

    /// The themes chosen in Settings, for text drawn outside a diff. Changing them posts `changed`.
    @MainActor static var current = (
        light: SyntaxColors(defaultTheme(dark: false)), dark: SyntaxColors(defaultTheme(dark: true))
    ) {
        didSet { NotificationCenter.default.post(name: changed, object: nil) }
    }

    @MainActor static func current(dark: Bool) -> SyntaxColors { dark ? current.dark : current.light }

    static let changed = Notification.Name("SyntaxColorsChanged")

    static func defaultTheme(dark: Bool) -> SyntaxTheme {
        let id = dark ? SyntaxTheme.defaultDark : SyntaxTheme.defaultLight
        return SyntaxTheme.presets.first { $0.id == id } ?? SyntaxTheme.presets[0]
    }
}

/// Files longer than this are shown without syntax colors.
private let maxHighlightLength = 1_500_000
/// Background low-priority warming skips files larger than this so they don't clog the single JS queue
/// ahead of the active file; opening them still highlights immediately at high priority.
private let maxLowPriorityHighlightBytes = 250_000
/// Above this size, deleted lines are highlighted using ±40-line context windows instead of re-tokenizing
/// the entire old file a second time.
private let windowedOldSideThresholdBytes = 200_000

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

/// Names for a code block's language that highlight.js knows by another name.
private let languagesByFence: [String: String] = [
    "shell": "bash", "console": "bash", "shellscript": "bash", "jsonc": "json", "html": "xml", "objc": "objectivec",
    "c++": "cpp", "c#": "csharp", "golang": "go", "docker": "dockerfile",
]

private let languagesByName: [String: String] = [
    "dockerfile": "dockerfile", "makefile": "makefile", "gemfile": "ruby", "rakefile": "ruby",
    "podfile": "ruby", "brewfile": "ruby", "cmakelists.txt": "cmake", "go.mod": "go",
    ".bashrc": "bash", ".zshrc": "bash", ".gitignore": "ini", ".editorconfig": "ini", ".npmrc": "ini",
]

enum HighlightPriority: Sendable {
    /// The file currently open on screen; jumps ahead of prefetched files and cancels older high-priority jobs.
    case high
    /// A neighboring file warmed ahead of time in the background.
    case low
}

enum HighlightOutcome: Sendable {
    case done(DiffHighlight?)
    case cancelled
}

/// Finds the kinds of code in source text with highlight.js. All work happens on one background
/// queue, because the JavaScript engine behind it is not thread-safe.
final class SyntaxHighlighter: @unchecked Sendable {
    static let shared = SyntaxHighlighter()

    private struct PendingJob {
        var ticket: Int
        var priority: HighlightPriority
        var diff: FileDiff
        var path: String
        var continuation: CheckedContinuation<HighlightOutcome, Never>
    }

    private let queue = DispatchQueue(label: "review-ninja.highlight", qos: .userInitiated)
    private var engine: Highlightr?
    private var supported: Set<String> = []
    /// Code blocks by line, keyed by language and code. An empty list means the language is unknown.
    private var blocks: [String: [[TokenRun]]] = [:]
    private let blocksLock = NSLock()
    private let jobsLock = NSLock()
    private var pendingHigh: [PendingJob] = []
    private var pendingLow: [PendingJob] = []
    private var nextTicket = 0
    private var draining = false

    private func language(forFence fence: String) -> String? {
        let name = fence.lowercased()
        let candidate = supported.contains(name) ? name : languagesByFence[name] ?? languagesByExtension[name]
        return candidate.flatMap { supported.contains($0) ? $0 : nil }
    }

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

    /// Finds the kinds of code on each row of a diff. Active (`.high`) requests jump ahead of
    /// prefetched (`.low`) requests and cancel superseded `.high` jobs so rapid file switching never backs up.
    func highlight(_ diff: FileDiff, path: String, priority: HighlightPriority = .high) async -> HighlightOutcome {
        if priority == .low {
            var bytes = 0
            for row in diff.rows {
                bytes += row.text.utf8.count + 1
                if bytes > maxLowPriorityHighlightBytes { return .cancelled }
            }
        }
        return await withCheckedContinuation { continuation in
            var dropped: [PendingJob] = []
            var startDrain = false
            jobsLock.withLock {
                nextTicket += 1
                let job = PendingJob(
                    ticket: nextTicket, priority: priority, diff: diff, path: path, continuation: continuation)
                switch priority {
                case .high:
                    // Any earlier high-priority job still waiting has been superseded by a newer file selection.
                    dropped = pendingHigh
                    pendingHigh = [job]
                case .low:
                    pendingLow.append(job)
                    if pendingLow.count > 300 {
                        dropped.append(pendingLow.removeFirst())
                    }
                }
                if !draining {
                    draining = true
                    startDrain = true
                }
            }
            for stale in dropped { stale.continuation.resume(returning: .cancelled) }
            if startDrain {
                queue.async { self.drainJobs() }
            }
        }
    }

    private func drainJobs() {
        while true {
            let next: PendingJob? = jobsLock.withLock {
                if !pendingHigh.isEmpty { return pendingHigh.removeLast() }
                if !pendingLow.isEmpty { return pendingLow.removeFirst() }
                draining = false
                return nil
            }
            guard let job = next else { return }
            let result = highlightNow(job.diff, path: job.path)
            job.continuation.resume(returning: .done(result))
        }
    }

    /// Tokenizes snippets of search results grouped by file path, keeping disjoint line runs
    /// separate so multi-line tokens never bleed across gaps.
    func highlightSnippets(
        _ files: [(path: String, groups: [[String]])]
    ) async -> [String: [[TokenRun]]] {
        await withCheckedContinuation { continuation in
            queue.async {
                self.startEngine()
                guard let engine = self.engine else {
                    continuation.resume(returning: [:])
                    return
                }
                var out: [String: [[TokenRun]]] = [:]
                for entry in files {
                    guard let language = self.language(for: entry.path) else { continue }
                    var fileRuns: [[TokenRun]] = []
                    for group in entry.groups {
                        if let runs = self.tokenLines(group, language: language, with: engine) {
                            fileRuns.append(contentsOf: runs)
                        } else {
                            fileRuns.append(contentsOf: repeatElement([], count: group.count))
                        }
                    }
                    out[entry.path] = fileRuns
                }
                continuation.resume(returning: out)
            }
        }
    }

    /// The kinds of code in a block from Markdown, by line: nil until `highlight(blocks:)` has
    /// looked at it, and empty when its language is unknown.
    func tokens(of code: String, language: String) -> [[TokenRun]]? {
        blocksLock.withLock { blocks[blockKey(code, language)] }
    }

    /// Looks at code blocks from Markdown, for `tokens(of:language:)` to return.
    func highlight(blocks requested: [(code: String, language: String)]) async {
        await withCheckedContinuation { continuation in
            queue.async {
                for block in requested {
                    let lines = self.highlightNow(block.code, fence: block.language) ?? []
                    self.blocksLock.withLock {
                        // Descriptions and comments are few; this only stops the cache growing without end.
                        if self.blocks.count > 2000 { self.blocks.removeAll() }
                        self.blocks[self.blockKey(block.code, block.language)] = lines
                    }
                }
                continuation.resume()
            }
        }
    }

    private func blockKey(_ code: String, _ language: String) -> String {
        "\(language)\u{0}\(code)"
    }

    private func highlightNow(_ code: String, fence: String) -> [[TokenRun]]? {
        startEngine()
        guard let engine, let language = language(forFence: fence) else { return nil }
        return tokenLines(code.components(separatedBy: "\n"), language: language, with: engine)
    }

    private func highlightNow(_ diff: FileDiff, path: String) -> DiffHighlight? {
        startEngine()
        guard let engine, let language = language(for: path) else { return nil }

        // Each side of the diff is read as the continuous file it came from,
        // so that multi-line constructs such as comments carry across rows.
        var rows = [[TokenRun]](repeating: [], count: diff.rows.count)
        let newSide = diff.rows.indices.filter { diff.rows[$0].kind != .del }
        guard let newLines = tokenLines(newSide.map { diff.rows[$0].text }, language: language, with: engine) else {
            return nil
        }
        for (index, runs) in zip(newSide, newLines) { rows[index] = runs }
        if diff.rows.contains(where: { $0.kind == .del }) {
            // Deleted lines need the old file around them so multi-line constructs color accurately.
            let oldFile = diff.rows.indices.filter { diff.rows[$0].kind != .add }
            let oldBytes = oldFile.reduce(0) { $0 + diff.rows[$1].text.utf8.count + 1 }
            if oldBytes > windowedOldSideThresholdBytes {
                // For large files, tokenize only merged ±40-line windows around deletions instead of
                // running highlight.js across the entire file a second time.
                let pad = 40
                var windows: [Range<Int>] = []
                for (pos, rowIndex) in oldFile.enumerated() where diff.rows[rowIndex].kind == .del {
                    let start = max(0, pos - pad)
                    let end = min(oldFile.count, pos + pad + 1)
                    if let last = windows.last, start <= last.upperBound {
                        windows[windows.count - 1] = last.lowerBound..<max(last.upperBound, end)
                    } else {
                        windows.append(start..<end)
                    }
                }
                for window in windows {
                    let slice = oldFile[window]
                    if let windowLines = tokenLines(slice.map { diff.rows[$0].text }, language: language, with: engine) {
                        for (index, runs) in zip(slice, windowLines) where diff.rows[index].kind == .del {
                            rows[index] = runs
                        }
                    }
                }
            } else if let oldLines = tokenLines(oldFile.map { diff.rows[$0].text }, language: language, with: engine) {
                for (index, runs) in zip(oldFile, oldLines) where diff.rows[index].kind == .del { rows[index] = runs }
            }
        }
        return DiffHighlight(rows: rows)
    }

    /// Reads lines as one continuous text, and gives each line its runs.
    private func tokenLines(_ lines: [String], language: String, with engine: Highlightr) -> [[TokenRun]]? {
        let text = lines.joined(separator: "\n")
        let length = (text as NSString).length
        guard length <= maxHighlightLength, let html = engine.html(text, as: language) else { return nil }
        guard let runs = HighlightHTML.runs(in: html, length: length) else { return nil }

        let lengths = lines.map { ($0 as NSString).length }
        var lineStarts: [Int] = []
        lineStarts.reserveCapacity(lines.count)
        var offset = 0
        for lineLength in lengths {
            lineStarts.append(offset)
            offset += lineLength + 1
        }

        var rows = [[TokenRun]](repeating: [], count: lines.count)
        var line = 0
        for run in runs {
            var start = run.range.location
            let end = NSMaxRange(run.range)
            // A run can span several lines; give each line its part.
            while start < end, line < lines.count {
                let lineStart = lineStarts[line]
                let lineEnd = lineStart + lengths[line]
                if start > lineEnd {
                    line += 1
                    continue
                }
                let stop = min(end, lineEnd)
                if stop > start {
                    let range = NSRange(location: start - lineStart, length: stop - start)
                    rows[line].append(TokenRun(range: range, kind: run.kind))
                }
                if end > lineEnd {
                    line += 1
                    start = lineEnd + 1
                } else {
                    start = end
                }
            }
        }
        return rows
    }
}
