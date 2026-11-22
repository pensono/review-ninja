import ReviewCore
import SwiftUI

struct StatusBadge: View {
    let status: String

    private var letter: String {
        switch status {
        case "added": "A"
        case "removed": "D"
        case "renamed": "R"
        case "copied": "C"
        default: "M"
        }
    }

    private var color: Color {
        switch status {
        case "added": .diffAdd
        case "removed": .diffDel
        case "renamed", "copied": .accentColor
        default: .warning
        }
    }

    var body: some View {
        Text(letter)
            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
            .foregroundStyle(color)
            .frame(width: 12)
    }
}

private struct FileRow: View {
    let file: ChangedFile
    let name: String
    let model: PullModel

    var body: some View {
        let viewed = model.isViewed(file.path)
        let threads = model.threads(for: file.path).filter { !$0.isResolved }.count
        HStack(spacing: 6) {
            StatusBadge(status: file.status)
            Text(name)
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(viewed ? .secondary : .primary)
            Spacer(minLength: 4)
            if threads > 0 {
                Label(String(threads), systemImage: "bubble.left")
                    .labelStyle(.titleAndIcon)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            if viewed {
                Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.tertiary)
            }
        }
        .help(file.previousPath.map { "\($0) → \(file.path)" } ?? file.path)
    }
}

private struct TreeRows: View {
    let nodes: [TreeNode]
    let model: PullModel

    var body: some View {
        ForEach(nodes) { node in
            if let file = node.file {
                FileRow(file: file, name: node.name, model: model).tag(PullSelection.file(file.path))
            } else {
                DisclosureGroup(
                    isExpanded: Binding(
                        get: { !model.collapsedDirectories.contains(node.path) },
                        set: { expanded in
                            if expanded {
                                model.collapsedDirectories.remove(node.path)
                            } else {
                                model.collapsedDirectories.insert(node.path)
                            }
                        })
                ) {
                    TreeRows(nodes: node.children ?? [], model: model)
                } label: {
                    Label(node.name, systemImage: "folder")
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// The pull request's changed files, as a tree, with review progress.
struct FileTreeView: View {
    @Bindable var model: PullModel
    @FocusState private var filterFocused: Bool

    private var matches: [ChangedFile]? {
        let filter = model.fileFilter.trimmingCharacters(in: .whitespaces)
        guard !filter.isEmpty else { return nil }
        return model.orderedFiles
            .compactMap { file in fuzzyScore(filter, file.path).map { (file, $0) } }
            .sorted { $0.1 > $1.1 }
            .map(\.0)
    }

    private var truncationNote: String? {
        if model.showsCommits {
            return model.rangeTruncated ? "GitHub lists only the first \(model.files.count) files of these commits." : nil
        }
        guard let detail = model.detail, detail.filesTruncated else { return nil }
        return "GitHub lists only the first \(detail.files.count) files."
    }

    var body: some View {
        VStack(spacing: 0) {
            if let detail = model.detail, !detail.commits.isEmpty {
                CommitPicker(model: model, detail: detail)
                    .padding(.horizontal, 8)
                    .padding(.top, 8)
            }
            HStack(spacing: 6) {
                Image(systemName: "line.3.horizontal.decrease").foregroundStyle(.tertiary)
                TextField("Filter files", text: $model.fileFilter)
                    .textFieldStyle(.plain)
                    .focused($filterFocused)
                    .onExitCommand {
                        model.fileFilter = ""
                        filterFocused = false
                    }
                    .onSubmit {
                        // Return opens the best match, the way a quick-open box does.
                        if let first = matches?.first { model.select(.file(first.path)) }
                        filterFocused = false
                    }
            }
            .font(.system(size: 12))
            .padding(.horizontal, 10)
            .frame(height: 30)

            if let files = model.detail?.files, !files.isEmpty {
                HStack(spacing: 8) {
                    ProgressView(value: Double(model.viewedCount), total: Double(files.count))
                        .progressViewStyle(.linear)
                        .controlSize(.small)
                    Text("\(model.viewedCount)/\(files.count) viewed")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 6)
            }
            Divider()

            List(selection: Binding(get: { model.selection }, set: { model.select($0) })) {
                if let matches {
                    ForEach(matches) { file in
                        FileRow(file: file, name: file.path, model: model).tag(PullSelection.file(file.path))
                    }
                    if matches.isEmpty { Text("No matching files").foregroundStyle(.tertiary) }
                } else {
                    TreeRows(nodes: model.tree, model: model)
                    if let truncationNote {
                        Text(truncationNote)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .id(model.treeID)
        }
        .background(Color.panel)
        .task(id: model.focusFileFilter) {
            guard model.focusFileFilter != model.handledFileFilterFocus else { return }
            model.handledFileFilterFocus = model.focusFileFilter
            filterFocused = true
        }
    }
}
