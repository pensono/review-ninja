import AppKit
import ReviewCore
import SwiftUI

/// Chooses which changes are shown: a preset, one commit's, or a run of commits'. A session's commits end with
/// what is staged and what is not, as do a pull request's when a session works on its branch.
struct CommitPicker: View {
    let model: PullModel
    @State private var open = false
    @State private var anchor: Int?

    private var commits: [PullCommit] { model.pickableCommits }
    private var localCount: Int { commits.filter(\.isLocalChange).count }
    private var firstLocal: Int { commits.count - localCount }
    /// Where a divider goes: before what is not on GitHub yet, or before what is staged and what is not.
    private var divideAt: Int { model.pendingFrom ?? firstLocal }

    var body: some View {
        let range = model.pickedRange
        let preset = model.preset
        Button { open.toggle() } label: {
            HStack(spacing: 6) {
                Image(systemName: "circle.and.line.horizontal").foregroundStyle(.tertiary)
                Text(preset.map(model.label) ?? range.map { rangeLabel(commits, $0) } ?? ChangePreset.all.label)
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
        return picked > 0 ? "\(picked) of \(model.pickableTotal - localCount)" : nil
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
                            Text(model.label(for: option)).fontWeight(.medium).foregroundStyle(reason == nil ? .primary : .tertiary)
                            Text(model.help(for: option)).foregroundStyle(.secondary).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .help(model.help(for: option))
                    }
                    if !commits.isEmpty {
                        Divider().padding(.horizontal, 8).padding(.vertical, 4)
                    }
                    if firstLocal > 0, firstLocal < model.pickableTotal - localCount {
                        caption("Only the latest \(firstLocal) commits can be chosen.")
                    }
                    ForEach(Array(commits.enumerated()), id: \.element.oid) { index, commit in
                        let selected = range.map { index >= $0.from && index <= $0.to } ?? false
                        if index == divideAt, index > 0 {
                            Divider().padding(.horizontal, 8).padding(.vertical, 4)
                            if index == model.pendingFrom {
                                caption("Not on GitHub yet")
                            }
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
                    if let note = model.pendingNote {
                        Divider().padding(.horizontal, 8).padding(.vertical, 4)
                        caption(note).fixedSize(horizontal: false, vertical: true)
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

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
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
