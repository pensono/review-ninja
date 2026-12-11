import ReviewCore
import SwiftUI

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
            if let turnRange = model.pickedTurnRange {
                turnsNotice(turnRangeLabel(model.pickableTurns, turnRange))
                Divider()
            } else if let range = model.commitRange, let detail = model.detail {
                commitsNotice(rangeLabel(detail.commits, range))
                Divider()
            }
            content
        }
    }

    private func turnsNotice(_ label: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "sparkles").foregroundStyle(Color.accentColor)
            (Text("Showing ") + Text(label).fontWeight(.medium) + Text("."))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            Button("Show All Changes") { model.choosePreset(.all) }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .frame(height: 26)
        .background(Color.accentColor.opacity(0.08))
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

    private var styledPath: AttributedString {
        let directory = (file.path as NSString).deletingLastPathComponent
        let filename = (file.path as NSString).lastPathComponent
        var result = AttributedString()
        if !directory.isEmpty {
            var dir = AttributedString(directory + "/")
            dir.foregroundColor = .secondary
            result.append(dir)
        }
        var name = AttributedString(filename)
        name.font = .system(size: 12, weight: .semibold, design: .monospaced)
        result.append(name)
        return result
    }

    private var header: some View {
        HStack(spacing: 8) {
            if isUnchanged {
                Image(systemName: "doc").font(.system(size: 10.5)).foregroundStyle(.secondary).frame(width: 12)
            } else {
                StatusBadge(status: file.status)
            }
            Text(styledPath)
                .font(.system(size: 12, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.head)
                .textSelection(.enabled)
            if let previous = file.previousPath, previous != file.path {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.left")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.tertiary)
                    Text(previous)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.head)
                        .textSelection(.enabled)
                }
            }
            Spacer(minLength: 8)
            if isUnchanged {
                Text(model.isSession ? "Not changed in this view" : "Not changed in this pull request")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            } else {
                DiffStat(additions: file.additions, deletions: file.deletions)
                if model.stagesFiles || model.isInPull(file.path) {
                    let label = model.stagesFiles ? "Staged" : "Viewed"
                    let viewed = Binding(get: { model.isViewed(file.path) }, set: { model.setViewed(file.path, $0) })
                    // The box alone turns into a spinner, so the label is beside it rather than in it.
                    HStack(spacing: 4) {
                        SlowSwap(slow: model.isSlow(.viewed(path: file.path, viewed.wrappedValue))) {
                            Toggle(label, isOn: viewed).toggleStyle(.checkbox).labelsHidden()
                        }
                        Text(label).onTapGesture { viewed.wrappedValue.toggle() }.accessibilityHidden(true)
                    }
                    .controlSize(.small)
                    .help(model.stagesFiles ? "Stage this file once reviewed (V / .)" : "Mark this file as viewed (V / .)")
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
        case .ready(let diff, let id, let isPreview):
            if diff.rows.isEmpty {
                Notice(
                    symbol: "doc", title: file.status == "renamed" ? "Renamed without changes" : "No changes to show")
            } else {
                ready(diff, id: id, isPreview: isPreview)
            }
        }
    }

    private func ready(_ diff: FileDiff, id: Int, isPreview: Bool) -> some View {
        let (layout, version) = model.layout(for: file.path, diff: diff, diffID: id)
        let metrics = model.metrics(for: diff, diffID: id)
        let stickyScopes = model.stickyScopes(for: file.path, diff: diff, diffID: id)
        let dark = colorScheme == .dark
        return VStack(spacing: 0) {
            if !isUnchanged, !isPreview, let note = sourceNote(diff.source) {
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
                    model: model, path: file.path, diff: diff, diffID: id, isPreview: isPreview, metrics: metrics,
                    stickyScopes: stickyScopes, layout: layout, layoutVersion: version,
                    mode: app.viewMode, wrap: app.wrapLines, skipImports: app.skipImports,
                    floatingComments: app.commentDisplayStyle == .floating,
                    stickySignatures: app.stickySignatures, stickyModel: app.stickyModel,
                    stickyMaxLines: app.stickyMaxLines, stickyScrollWithEditor: app.stickyScrollWithEditor,
                    selection: model.lineSelection,
                    highlight: model.highlight(for: file.path, diffID: id), syntax: app.syntaxColors(dark: dark),
                    scrollRequest: model.scrollRequest, find: model.find, revealRequest: model.revealRequest,
                    definitionHighlight: model.definitionHighlight, definitionPicker: model.definitionPicker,
                    splitRatio: app.splitRatio, onSplitChange: { app.setSplitRatio($0) }
                )
                .equatable()
            }
            .overlay(alignment: .topTrailing) {
                if model.find != nil {
                    FindBar(model: model).padding(.top, 6).padding(.trailing, 26)
                }
            }
        }
        .task(id: id) {
            model.ensureHighlight(path: file.path, diff: diff, diffID: id, priority: .high)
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
