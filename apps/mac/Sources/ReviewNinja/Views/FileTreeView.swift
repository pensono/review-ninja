import CryptoKit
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
        case "unchanged": "·"
        default: "M"
        }
    }

    private var color: Color {
        switch status {
        case "added": .diffAdd
        case "removed": .diffDel
        case "renamed", "copied": .accentColor
        case "unchanged": Color(nsColor: .tertiaryLabelColor)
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

extension FileKind {
    fileprivate var symbol: String {
        switch self {
        case .test: "flask"
        case .source: "chevron.left.forwardslash.chevron.right"
        case .style: "paintpalette"
        case .docs: "doc.text"
        case .config: "gearshape"
        case .asset: "photo"
        case .other: "doc"
        }
    }

    fileprivate var label: String {
        switch self {
        case .test: "Test"
        case .source: "Source"
        case .style: "Style"
        case .docs: "Docs"
        case .config: "Config"
        case .asset: "Asset"
        case .other: "File"
        }
    }

    fileprivate var color: Color {
        switch self {
        case .test: Color(nsColor: .dynamic(light: 0xD4570B, dark: 0xF0883E))
        case .source: Color(nsColor: .dynamic(light: 0x2F6FD0, dark: 0x6AA6FF))
        case .style: Color(nsColor: .dynamic(light: 0xC03F8F, dark: 0xF17AB9))
        case .docs: Color(nsColor: .dynamic(light: 0x1B8189, dark: 0x4EC3CB))
        case .config: .secondary
        case .asset: Color(nsColor: .dynamic(light: 0x8250DF, dark: 0xB28CF7))
        case .other: Color(nsColor: .tertiaryLabelColor)
        }
    }
}

private struct FileIcon: View {
    let path: String

    var body: some View {
        let kind = fileKind(path)
        Image(systemName: kind.symbol)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(kind.color)
            .frame(width: 16)
            .accessibilityLabel(kind.label)
    }
}

private struct LocalBadge: View {
    let kind: LocalChangeKind

    private var label: String {
        switch kind {
        case .uncommitted: "Local"
        case .unpushed: "Unpushed"
        }
    }

    private var color: Color {
        switch kind {
        case .uncommitted: .warning
        case .unpushed: .accentColor
        }
    }

    private var helpText: String {
        switch kind {
        case .uncommitted: "Uncommitted local changes (not pushed)"
        case .unpushed: "In a local commit not yet pushed"
        }
    }

    var body: some View {
        Badge(text: label, color: color)
            .fixedSize()
            .help(helpText)
    }
}

private struct FileRow: View {
    let file: ChangedFile
    let name: String
    let model: PullModel

    var body: some View {
        let unchanged = file.status == "unchanged"
        let viewed = !unchanged && model.isViewed(file.path)
        let threads = unchanged ? 0 : model.threads(for: file.path).filter { !$0.isResolved }.count
        let local = unchanged ? nil : model.localChange(for: file.path)
        let baseHelp = file.previousPath.map { "\($0) → \(file.path)" } ?? file.path
        let rowHelp: String =
            switch local {
            case .uncommitted: "\(baseHelp) — Uncommitted local changes (not pushed)"
            case .unpushed: "\(baseHelp) — In a local commit not yet pushed"
            case nil: baseHelp
            }
        HStack(spacing: 6) {
            FileIcon(path: file.path)
                .opacity(unchanged ? 0.55 : 1)
            Text(name)
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(unchanged || viewed ? .secondary : .primary)
            Spacer(minLength: 4)
            if let local {
                LocalBadge(kind: local)
            }
            if threads > 0 {
                Label(String(threads), systemImage: "bubble.left")
                    .labelStyle(.titleAndIcon)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            if !unchanged {
                let slow = model.isSlow(.viewed(path: file.path, viewed))
                if viewed || slow {
                    SlowSwap(slow: slow) {
                        Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.tertiary)
                    }
                }
            }
            StatusBadge(status: file.status)
        }
        .help(rowHelp)
        .onHover { hovering in
            if hovering { model.prefetch(file) }
        }
    }
}

/// What a right click on a file offers.
private struct FileMenu: View {
    let file: ChangedFile
    let model: PullModel

    var body: some View {
        let unchanged = file.status == "unchanged"
        if !unchanged {
            let viewed = model.isViewed(file.path)
            if model.stagesFiles {
                Button(viewed ? "Unstage" : "Stage") { model.setViewed(file.path, !viewed) }
            } else {
                Button(viewed ? "Mark as Not Viewed" : "Mark as Viewed") { model.setViewed(file.path, !viewed) }
                    .disabled(!model.isInPull(file.path))
            }
            Divider()
        }
        PlaceItems(path: file.path, model: model)
        if !model.isSession, let pull = model.detail?.summary.url {
            if !unchanged, model.isInPull(file.path) {
                // GitHub names each file's place in the changes by the SHA-256 of its path.
                let hash = SHA256.hash(data: Data(file.path.utf8)).map { String(format: "%02x", $0) }.joined()
                if let url = URL(string: "\(pull.absoluteString)/files#diff-\(hash)") {
                    Link("Open on GitHub", destination: url)
                }
            } else if unchanged, let head = model.revision?.head ?? model.detail?.headOid {
                let encoded = file.path.split(separator: "/").map {
                    String($0).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0)
                }.joined(separator: "/")
                if let url = URL(
                    string: "https://github.com/\(model.ref.owner)/\(model.ref.repo)/blob/\(head)/\(encoded)"
                ) {
                    Link("Open on GitHub", destination: url)
                }
            }
        }
    }
}

/// What a right click on a folder offers, for every changed file inside it.
private struct FolderMenu: View {
    let node: TreeNode
    let model: PullModel

    var body: some View {
        if !node.isUnchanged {
            let files = Self.files(in: node).filter {
                $0.status != "unchanged" && (model.stagesFiles || model.isInPull($0.path))
            }
            let allViewed = files.allSatisfy { model.isViewed($0.path) }
            let title = model.stagesFiles
                ? (allViewed ? "Unstage All" : "Stage All")
                : (allViewed ? "Mark All as Not Viewed" : "Mark All as Viewed")
            Button(title) {
                for file in files where model.isViewed(file.path) == allViewed { model.setViewed(file.path, !allViewed) }
            }
            .disabled(files.isEmpty)
            Divider()
            Toggle(
                "Show Unchanged Files",
                isOn: Binding(
                    get: { model.isShowingUnchanged(in: node.path) },
                    set: { _ in model.toggleShowUnchanged(in: node.path) }
                )
            )
            Divider()
        }
        PlaceItems(path: node.path, model: model)
    }

    private static func files(in node: TreeNode) -> [ChangedFile] {
        node.file.map { [$0] } ?? (node.children ?? []).flatMap(files)
    }
}

/// Where a file or folder is: its path, and the place on this Mac when there is a checkout.
private struct PlaceItems: View {
    let path: String
    let model: PullModel

    var body: some View {
        Button("Copy Path") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(path, forType: .string)
        }
        if let folder = model.session?.folder ?? model.branchSession?.folder {
            let url = URL(fileURLWithPath: folder).appendingPathComponent(path)
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                .disabled(!FileManager.default.fileExists(atPath: url.path))
        }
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
                                if node.isUnchanged {
                                    model.expandUnchangedDirectory(node.path)
                                } else {
                                    model.collapsedDirectories.remove(node.path)
                                }
                            } else {
                                model.collapsedDirectories.insert(node.path)
                            }
                        })
                ) {
                    TreeRows(nodes: node.children ?? [], model: model)
                } label: {
                    HStack(spacing: 6) {
                        Label(node.name, systemImage: "folder")
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(node.isUnchanged ? .tertiary : .secondary)
                        Spacer(minLength: 4)
                        if model.collapsedDirectories.contains(node.path),
                            let local = model.localChange(in: node)
                        {
                            Circle()
                                .fill(local == .uncommitted ? Color.warning : Color.accentColor)
                                .frame(width: 5.5, height: 5.5)
                                .help(
                                    local == .uncommitted
                                        ? "Contains uncommitted local changes (not pushed)"
                                        : "Contains unpushed local commits"
                                )
                        }
                        if model.loadingDirectories.contains(node.path) {
                            ProgressView().controlSize(.mini)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .contextMenu { FolderMenu(node: node, model: model) }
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
            guard model.rangeTruncated else { return nil }
            if model.readsCheckout { return "Only the first \(model.files.count) files are listed." }
            return "GitHub lists only the first \(model.files.count) files of these commits."
        }
        guard let detail = model.detail, detail.filesTruncated else { return nil }
        if model.isSession { return "Only the first \(detail.files.count) files are listed." }
        return "GitHub lists only the first \(detail.files.count) files."
    }

    var body: some View {
        VStack(spacing: 0) {
            if model.detail != nil {
                CommitPicker(model: model)
                    .padding(.horizontal, 8)
                    .padding(.top, 8)
            }
            HStack(spacing: 6) {
                Image(systemName: "line.3.horizontal.decrease")
                    .foregroundStyle(.tertiary)
                    .frame(width: 14)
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
            .padding(.horizontal, 16)
            .frame(height: 30)

            let progressFiles = model.showsUncommitted ? model.files : (model.detail?.files ?? [])
            if !progressFiles.isEmpty {
                HStack(spacing: 8) {
                    ProgressView(value: Double(model.viewedCount), total: Double(progressFiles.count))
                        .progressViewStyle(.linear)
                        .controlSize(.small)
                    Text("\(model.viewedCount)/\(progressFiles.count) \(model.stagesFiles ? "staged" : "viewed")")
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
                    TreeRows(nodes: model.displayTree, model: model)
                    if let truncationNote {
                        Text(truncationNote)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .contextMenu(forSelectionType: PullSelection.self) { items in
                if case .file(let path) = items.first, let file = model.displayedFile(at: path) {
                    FileMenu(file: file, model: model)
                }
            }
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
