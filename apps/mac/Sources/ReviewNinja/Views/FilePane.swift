import ReviewCore
import SwiftUI

/// A map of the whole file beside the scroller: where the changes and
/// conversations are, however long the file is. Clicking jumps there.
private struct OverviewRuler: View {
    let items: [DisplayItem]
    /// Conversations shown only as a gutter mark, by row.
    let hiddenThreads: [Int: [ReviewThread]]
    let onJump: (Int) -> Void

    private enum Mark { case add, del, both, thread }

    private var marks: [(start: Int, end: Int, mark: Mark)] {
        var out: [(Int, Int, Mark)] = []
        for (index, item) in items.enumerated() {
            let mark: Mark?
            switch item {
            case .thread: mark = .thread
            case .line(let cell) where hiddenThreads[cell.index] != nil: mark = .thread
            case .line(let cell): mark = cell.row.kind == .add ? .add : cell.row.kind == .del ? .del : nil
            case .pair(let left, let right):
                if [left, right].contains(where: { $0.map { hiddenThreads[$0.index] != nil } ?? false }) {
                    mark = .thread
                } else if left?.index == right?.index {
                    mark = nil
                } else {
                    mark = left != nil && right != nil ? .both : left != nil ? .del : .add
                }
            default: mark = nil
            }
            guard let mark else { continue }
            if let last = out.last, last.1 == index, last.2 == mark {
                out[out.count - 1].1 = index + 1
            } else {
                out.append((index, index + 1, mark))
            }
        }
        return out
    }

    var body: some View {
        GeometryReader { geometry in
            Canvas { context, size in
                let total = CGFloat(max(1, items.count))
                for mark in marks {
                    let y = CGFloat(mark.start) / total * size.height
                    let height = max(2, CGFloat(mark.end - mark.start) / total * size.height)
                    switch mark.mark {
                    case .add:
                        context.fill(Path(CGRect(x: 3, y: y, width: size.width - 6, height: height)), with: .color(.diffAdd))
                    case .del:
                        context.fill(Path(CGRect(x: 3, y: y, width: size.width - 6, height: height)), with: .color(.diffDel))
                    case .both:
                        let half = (size.width - 6) / 2
                        context.fill(Path(CGRect(x: 3, y: y, width: half, height: height)), with: .color(.diffDel))
                        context.fill(Path(CGRect(x: 3 + half, y: y, width: half, height: height)), with: .color(.diffAdd))
                    case .thread:
                        context.fill(
                            Path(roundedRect: CGRect(x: 1, y: y, width: size.width - 2, height: max(3, height)), cornerRadius: 1.5),
                            with: .color(.accentColor))
                    }
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { location in
                guard !items.isEmpty else { return }
                let fraction = location.y / max(1, geometry.size.height)
                onJump(min(items.count - 1, max(0, Int(fraction * CGFloat(items.count)))))
            }
        }
        .frame(width: 12)
        .background(Color.panel)
        .overlay(alignment: .leading) { Divider() }
    }
}

struct Notice: View {
    let symbol: String
    let title: String
    var detail: String?
    var action: (title: String, run: () -> Void)?

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 28)).foregroundStyle(.tertiary)
            Text(title).font(.headline)
            if let detail { Text(detail).foregroundStyle(.secondary).multilineTextAlignment(.center) }
            if let action { Button(action.title, action: action.run) }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: Theme.background))
    }
}

/// One changed file: its header, and the whole file with the changes in place.
struct FilePane: View {
    let app: AppModel
    let model: PullModel
    let file: ChangedFile
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let range = model.commitRange, let detail = model.detail {
                commitsNotice(rangeLabel(detail.commits, range))
                Divider()
            }
            content
        }
    }

    private func commitsNotice(_ label: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "circle.and.line.horizontal").foregroundStyle(.tertiary)
            (Text("Showing ") + Text(label).fontWeight(.medium) + Text(". Comments go on the latest code."))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            Button("Show All Changes") { model.showCommits(nil) }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .frame(height: 26)
        .background(Color.accentColor.opacity(0.08))
    }

    private var header: some View {
        let directory = (file.path as NSString).deletingLastPathComponent
        return HStack(spacing: 8) {
            if isUnchanged {
                Image(systemName: "doc").font(.system(size: 10.5)).foregroundStyle(.secondary).frame(width: 12)
            } else {
                StatusBadge(status: file.status)
            }
            HStack(spacing: 0) {
                if !directory.isEmpty { Text(directory + "/").foregroundStyle(.secondary) }
                Text((file.path as NSString).lastPathComponent).fontWeight(.semibold)
            }
            .font(.system(size: 12, design: .monospaced))
            .lineLimit(1)
            .truncationMode(.head)
            .textSelection(.enabled)
            if let previous = file.previousPath, previous != file.path {
                Text("← \(previous)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            Spacer(minLength: 8)
            if isUnchanged {
                Text("Not changed in this pull request").font(.system(size: 11)).foregroundStyle(.secondary)
            } else {
                DiffStat(additions: file.additions, deletions: file.deletions)
                if model.isInPull(file.path) {
                    Toggle(isOn: Binding(get: { model.isViewed(file.path) }, set: { model.setViewed(file.path, $0) })) {
                        Text(model.isSession ? "Staged" : "Viewed")
                    }
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .help(model.isSession ? "Stage this file once reviewed (V)" : "Mark this file as viewed (V)")
                }
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 34)
        .background(Color.panel)
    }

    /// A file opened from search that the pull request leaves as it is.
    private var isUnchanged: Bool {
        file.status == "unchanged"
    }

    @ViewBuilder private var content: some View {
        switch model.diffState(for: file.path) {
        case .loading:
            SyncSpinner(active: true)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: Theme.background))
        case .unavailable(let reason):
            Notice(
                symbol: "doc", title: reason,
                detail: model.readsCheckout ? nil : "Open the pull request on GitHub to see this file.")
        case .failed(let message):
            Notice(
                symbol: "exclamationmark.triangle", title: "Could not load this file", detail: message,
                action: ("Try Again", { model.retryDiff(file) }))
        case .ready(let diff, let id):
            if diff.rows.isEmpty {
                Notice(
                    symbol: "doc", title: file.status == "renamed" ? "Renamed without changes" : "No changes to show")
            } else {
                ready(diff, id: id)
            }
        }
    }

    private func ready(_ diff: FileDiff, id: Int) -> some View {
        let (layout, version) = model.layout(for: file.path, diff: diff, diffID: id)
        let dark = colorScheme == .dark
        return VStack(spacing: 0) {
            if !isUnchanged, let note = sourceNote(diff.source) {
                Text(note)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .frame(height: 24)
                    .background(Color.warning.opacity(0.12))
                Divider()
            }
            HStack(spacing: 0) {
                DiffTable(
                    model: model, path: file.path, diff: diff, layout: layout, layoutVersion: version,
                    mode: app.viewMode, wrap: app.wrapLines, selection: model.lineSelection,
                    highlight: model.highlights[file.path], scrollRequest: model.scrollRequest, find: model.find, revealRequest: model.revealRequest,
                    splitRatio: app.splitRatio, onSplitChange: { app.setSplitRatio($0) }
                )
                // A different file or a rebuilt diff gets a fresh table, with nothing left over.
                .id(id)
                OverviewRuler(items: layout.items, hiddenThreads: layout.collapsedThreads) {
                    model.requestScroll(.item($0))
                }
            }
            .overlay(alignment: .topTrailing) {
                if model.find != nil {
                    FindBar(model: model).padding(.top, 6).padding(.trailing, 26)
                }
            }
        }
        .task(id: "\(id):\(dark)") {
            model.ensureHighlight(path: file.path, diff: diff, diffID: id, dark: dark)
        }
    }

    private func sourceNote(_ source: FileDiff.Source) -> String? {
        switch source {
        case .patch: nil
        case .computed:
            model.readsCheckout
                ? nil
                : "GitHub sent no diff for this file, so it was compared here. "
                    + "Comments are limited to lines near changes."
        case .hunks: "The rest of this file could not be loaded. Only the changed regions are shown."
        case .content: "This file changed too much to compare. It is shown without change marks."
        }
    }
}
