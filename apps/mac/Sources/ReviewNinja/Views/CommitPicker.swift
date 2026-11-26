import AppKit
import ReviewCore
import SwiftUI

/// Chooses which changes are shown: a preset, one commit's, or a run of commits'. A session's commits end with
/// what is staged and what is not.
struct CommitPicker: View {
    let model: PullModel
    let detail: PullDetail
    @State private var open = false
    @State private var anchor: Int?

    private var commits: [PullCommit] { detail.commits }
    private var localCount: Int { commits.filter(\.isLocalChange).count }
    private var firstLocal: Int { commits.count - localCount }

    var body: some View {
        let range = model.pickedRange
        let preset = model.preset
        Button { open.toggle() } label: {
            HStack(spacing: 6) {
                Image(systemName: "circle.and.line.horizontal").foregroundStyle(.tertiary)
                Text(preset?.label ?? range.map { rangeLabel(commits, $0) } ?? ChangePreset.all.label)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                if let summary = summary(range) {
                    Text(summary)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .fixedSize()
                }
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9)).foregroundStyle(.tertiary)
            }
            .font(.system(size: 12))
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(
                preset == .all ? Color.primary.opacity(0.05) : Color.accentColor.opacity(0.12),
                in: RoundedRectangle(cornerRadius: 6)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Choose which changes to show")
        .popover(isPresented: $open, arrowEdge: .bottom) { list(range, preset: preset) }
    }

    /// How many of the commits are picked, leaving out what is staged and what is not.
    private func summary(_ range: CommitRange?) -> String? {
        guard let range else { return nil }
        let picked = commits[range.from...range.to].filter { !$0.isLocalChange }.count
        return picked > 0 ? "\(picked) of \(detail.commitCount - localCount)" : nil
    }

    private func list(_ range: CommitRange?, preset: ChangePreset?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(model.presets, id: \.self) { option in
                        let reason = model.unavailability(of: option)
                        row(selected: preset == option) {
                            guard reason == nil else { return }
                            anchor = nil
                            model.choosePreset(option)
                            open = false
                        } content: {
                            Text(option.label).fontWeight(.medium).foregroundStyle(reason == nil ? .primary : .tertiary)
                            Text(model.help(for: option)).foregroundStyle(.secondary).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .help(model.help(for: option))
                    }
                    if !commits.isEmpty {
                        Divider().padding(.horizontal, 8).padding(.vertical, 4)
                    }
                    if firstLocal > 0, firstLocal < detail.commitCount - localCount {
                        Text("Only the latest \(firstLocal) commits can be chosen.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                    }
                    ForEach(Array(commits.enumerated()), id: \.element.oid) { index, commit in
                        let selected = range.map { index >= $0.from && index <= $0.to } ?? false
                        if commit.isLocalChange, index == firstLocal, firstLocal > 0 {
                            Divider().padding(.horizontal, 8).padding(.vertical, 4)
                        }
                        row(selected: selected, top: index == range?.from, bottom: index == range?.to) {
                            pick(index, extend: NSEvent.modifierFlags.contains(.shift))
                        } content: {
                            if commit.isLocalChange {
                                Image(systemName: "doc.badge.ellipsis")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                Text(commit.headline).lineLimit(1)
                                Spacer(minLength: 8)
                            } else {
                                Text(commit.shortOid)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                Text(commit.headline).lineLimit(1)
                                Spacer(minLength: 8)
                                Avatar(actor: commit.author, size: 14)
                                Ago(commit.date, phrase: true)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .fixedSize()
                            }
                        }
                    }
                }
                .padding(4)
            }
            .frame(maxHeight: 400)
            if !commits.isEmpty {
                Divider()
                Text("Click a commit to see its changes. Shift-click another to include the commits between.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
            }
        }
        .font(.system(size: 13))
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// A run of selected rows reads as one block, rounded only at its ends.
    private func row(
        selected: Bool, top: Bool = true, bottom: Bool = true, action: @escaping () -> Void,
        @ViewBuilder content: () -> some View
    ) -> some View {
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: top ? 5 : 0, bottomLeadingRadius: bottom ? 5 : 0, bottomTrailingRadius: bottom ? 5 : 0,
            topTrailingRadius: top ? 5 : 0)
        return Button(action: action) {
            HStack(spacing: 8, content: content)
                .padding(.horizontal, 8)
                .frame(height: 28)
                .background(selected ? Color.accentColor.opacity(0.15) : .clear, in: shape)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func pick(_ index: Int, extend: Bool) {
        if extend, let anchor {
            model.pickRange(CommitRange(from: anchor, to: index))
        } else {
            anchor = index
            model.pickRange(CommitRange(from: index, to: index))
        }
    }
}
