import AppKit
import ReviewCore
import SwiftUI

/// One row of the results list: a file, a line in it, or a break between runs of lines.
private enum ResultRow: Identifiable {
    case file(SearchFileResult, collapsed: Bool)
    case line(path: String, SearchLine)
    case gap(path: String, after: Int)

    var id: String {
        switch self {
        case .file(let file, _): "file:\(file.path)"
        case .line(let path, let line): "line:\(line.number):\(path)"
        case .gap(let path, let after): "gap:\(after):\(path)"
        }
    }
}

/// Search across every file of the pull request's head commit, shown below the
/// file pane with results grouped by file.
struct SearchPanel: View {
    let app: AppModel
    @Bindable var model: PullModel
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var fieldFocused: Bool
    @FocusState private var listFocused: Bool
    @State private var collapsed: Set<String> = []
    @State private var selection: String?
    @State private var tokenRuns: [String: [Int: [TokenRun]]] = [:]

    private struct SearchKey: Equatable {
        var query: SearchQuery
        var context: Int
        var scope: String?
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            results
        }
        .background(Color(nsColor: Theme.background))
        .task(id: SearchKey(query: model.searchQuery, context: app.searchContext, scope: model.searchScope)) {
            await model.search(model.searchQuery, context: app.searchContext)
        }
        .task(id: model.searchResults?.files ?? []) {
            await highlightResults(model.searchResults?.files ?? [])
        }
        .onAppear { fieldFocused = true }
        .onChange(of: model.searchFocus) { fieldFocused = true }
        .onChange(of: model.searchedQuery) { collapsed = [] }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Search")
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("SEARCH")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            QueryField(
                query: $model.searchQuery, prompt: "Search in repository", invalid: isInvalid,
                focused: $fieldFocused
            )
            .frame(maxWidth: 420)
            .onKeyPress(.downArrow) {
                guard let first = rows.first(where: { if case .line = $0 { true } else { false } }) else {
                    return .ignored
                }
                selection = first.id
                listFocused = true
                return .handled
            }
            status
            Spacer(minLength: 8)
            SettingsLink {
                Text(app.searchContext == 1 ? "1 line of context" : "\(app.searchContext) lines of context")
                    .font(.system(size: 11))
            }
            .buttonStyle(.link)
            .help("Change in Settings (⌘,)")
            Button {
                if let files = model.searchResults?.files {
                    collapsed = collapsed.isEmpty ? Set(files.map(\.path)) : []
                }
            } label: {
                Image(systemName: collapsed.isEmpty ? "rectangle.compress.vertical" : "rectangle.expand.vertical")
            }
            .help(collapsed.isEmpty ? "Collapse All" : "Expand All")
            .accessibilityLabel(collapsed.isEmpty ? "Collapse All" : "Expand All")
            .disabled(model.searchResults?.files.isEmpty ?? true)
            Button {
                model.closeSearch()
            } label: {
                Image(systemName: "xmark")
            }
            .help("Close Search (⌘J)")
            .accessibilityLabel("Close Search")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 10)
        .frame(height: 34)
        .background(Color.panel)
    }

    private var isInvalid: Bool {
        model.searchError != nil && model.searchQuery.regex
    }

    @ViewBuilder private var status: some View {
        Group {
            if model.searchQuery.text.isEmpty {
                EmptyView()
            } else if let error = model.searchError {
                Text(error).foregroundStyle(Color.diffDel)
            } else if let results = model.searchResults {
                let files = results.files.count
                let summary =
                    results.matchCount == 0
                    ? "No results"
                    : "\(results.matchCount)\(results.truncated ? "+" : "") \(results.matchCount == 1 ? "result" : "results") in \(files) \(files == 1 ? "file" : "files")"
                HStack(spacing: 6) {
                    Text(summary)
                    if model.isSearching { ProgressView().controlSize(.mini) }
                }
                .help(
                    results.skippedFiles > 0
                        ? "\(results.skippedFiles) binary or very large files were not searched" : "")
            } else if model.isSearching {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text("Searching…")
                }
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }

    private var rows: [ResultRow] {
        guard let results = model.searchResults else { return [] }
        var rows: [ResultRow] = []
        for file in results.files {
            let isCollapsed = collapsed.contains(file.path)
            rows.append(.file(file, collapsed: isCollapsed))
            guard !isCollapsed else { continue }
            var previous: Int?
            for line in file.lines {
                if let previous, line.number > previous + 1 { rows.append(.gap(path: file.path, after: previous)) }
                rows.append(.line(path: file.path, line))
                previous = line.number
            }
        }
        return rows
    }

    @ViewBuilder private var results: some View {
        let rows = rows
        if rows.isEmpty {
            Color.clear
        } else {
            let firstID = rows.first?.id
            let syntax = app.syntaxColors(dark: colorScheme == .dark)
            List(rows, selection: $selection) { row in
                Group {
                    switch row {
                    case .file(let file, let isCollapsed):
                        FileResultRow(model: model, file: file, collapsed: isCollapsed) { toggle(file.path) }
                            .overlay(alignment: .top) {
                                if row.id != firstID { Divider().offset(y: -3) }
                            }
                    case .line(let path, let line):
                        LineResultRow(line: line, tokens: tokenRuns[path]?[line.number] ?? [], syntax: syntax)
                    case .gap:
                        Color.clear.frame(height: 4).selectionDisabled()
                    }
                }
                .listRowSeparator(.hidden)
            }
            .listStyle(.plain)
            .focused($listFocused)
            .environment(\.defaultMinListRowHeight, 4)
            .scrollContentBackground(.hidden)
            .contextMenu(forSelectionType: String.self, menu: { _ in }) { ids in
                if let id = ids.first { activate(id) }
            }
            .onChange(of: selection) { _, id in
                if let id { open(id) }
            }
            .accessibilityLabel("Search Results")
        }
    }

    private func toggle(_ path: String) {
        if collapsed.contains(path) { collapsed.remove(path) } else { collapsed.insert(path) }
    }

    /// Return or a double click: a file opens or closes; a line is shown.
    private func activate(_ id: String) {
        guard let row = rows.first(where: { $0.id == id }) else { return }
        if case .file(let file, _) = row { toggle(file.path) } else { open(id) }
    }

    private func open(_ id: String) {
        guard let row = rows.first(where: { $0.id == id }), case .line(let path, let line) = row else { return }
        model.openSearchResult(path: path, line: line.number, start: line.matches.first.map { line.offset + $0.lowerBound })
    }

    private func highlightResults(_ files: [SearchFileResult]) async {
        guard !files.isEmpty else {
            tokenRuns = [:]
            return
        }
        let inputs: [(path: String, groups: [[String]])] = files.map { file in
            var groups: [[String]] = []
            var current: [String] = []
            var previous: Int?
            for line in file.lines {
                if let previous, line.number > previous + 1, !current.isEmpty {
                    groups.append(current)
                    current = []
                }
                current.append(line.text)
                previous = line.number
            }
            if !current.isEmpty { groups.append(current) }
            return (file.path, groups)
        }
        let highlighted = await SyntaxHighlighter.shared.highlightSnippets(inputs)
        guard !Task.isCancelled else { return }
        var byFile: [String: [Int: [TokenRun]]] = [:]
        byFile.reserveCapacity(highlighted.count)
        for file in files {
            guard let runs = highlighted[file.path], runs.count == file.lines.count else { continue }
            var byLine: [Int: [TokenRun]] = [:]
            byLine.reserveCapacity(file.lines.count)
            for (line, lineRuns) in zip(file.lines, runs) where !lineRuns.isEmpty {
                byLine[line.number] = lineRuns
            }
            byFile[file.path] = byLine
        }
        tokenRuns = byFile
    }
}

private struct FileResultRow: View {
    let model: PullModel
    let file: SearchFileResult
    let collapsed: Bool
    let toggle: () -> Void

    var body: some View {
        let name = (file.path as NSString).lastPathComponent
        let directory = (file.path as NSString).deletingLastPathComponent
        HStack(spacing: 6) {
            Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 12)
                .contentShape(Rectangle())
                .onTapGesture(perform: toggle)
            if let changed = model.file(at: file.path) {
                StatusBadge(status: changed.status)
            }
            Text(name).font(.system(size: 12, weight: .medium)).lineLimit(1)
            Text(directory).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
            Spacer(minLength: 4)
            Text(String(file.matchCount))
                .font(.system(size: 10, weight: .medium))
                .monospacedDigit()
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(Color.secondary.opacity(0.18), in: Capsule())
        }
        .padding(.top, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(file.path), \(file.matchCount) \(file.matchCount == 1 ? "result" : "results")")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: collapsed ? "Expand" : "Collapse", toggle)
    }
}

private struct LineResultRow: View {
    let line: SearchLine
    let tokens: [TokenRun]
    let syntax: SyntaxColors

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(String(line.number))
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.tertiary)
                .frame(width: 44, alignment: .trailing)
            Text(highlighted)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(.primary)
                .opacity(line.matches.isEmpty ? 0.62 : 1)
                .lineLimit(1)
        }
        .padding(.leading, 6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Line \(line.number)")
        .accessibilityValue(line.text)
    }

    private var highlighted: AttributedString {
        let length = (line.text as NSString).length
        let attributed = NSMutableAttributedString(string: line.text)
        for run in tokens {
            guard let color = syntax.color(run.kind) else { continue }
            let start = max(0, min(length, run.range.location))
            let end = max(start, min(length, NSMaxRange(run.range)))
            if end > start {
                attributed.addAttribute(.foregroundColor, value: color, range: NSRange(location: start, length: end - start))
            }
        }
        for match in line.matches where match.lowerBound >= 0 && match.upperBound <= length && match.lowerBound < match.upperBound {
            attributed.addAttribute(
                .backgroundColor, value: Theme.findMatch,
                range: NSRange(location: match.lowerBound, length: match.count))
        }
        return AttributedString(attributed)
    }
}
