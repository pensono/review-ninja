import AppKit
import ReviewCore
import SwiftUI

/// Chooses whether the changes are the whole pull request's, one commit's, or a run of commits'.
struct CommitPicker: View {
    let model: PullModel
    let detail: PullDetail
    @State private var open = false
    @State private var anchor: Int?

    private var total: Int { detail.commitCount }
    private var totalText: String { "\(total) \(total == 1 ? "commit" : "commits")" }

    var body: some View {
        let range = model.commitRange
        Button { open.toggle() } label: {
            HStack(spacing: 6) {
                Image(systemName: "circle.and.line.horizontal").foregroundStyle(.tertiary)
                Text(range.map { rangeLabel(detail.commits, $0) } ?? "All changes")
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                Text(range.map { "\($0.count) of \(total)" } ?? totalText)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .fixedSize()
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9)).foregroundStyle(.tertiary)
            }
            .font(.system(size: 12))
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(
                range == nil ? Color.primary.opacity(0.05) : Color.accentColor.opacity(0.12),
                in: RoundedRectangle(cornerRadius: 6)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Choose the commits whose changes to show")
        .popover(isPresented: $open, arrowEdge: .bottom) { list(range) }
    }

    private func list(_ range: CommitRange?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    row(selected: range == nil) {
                        anchor = nil
                        model.showCommits(nil)
                        open = false
                    } content: {
                        Text("All changes").fontWeight(.medium)
                        Text(totalText).foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                    }
                    if detail.commits.count < total {
                        Text("Only the latest \(detail.commits.count) commits can be chosen.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                    }
                    ForEach(Array(detail.commits.enumerated()), id: \.element.oid) { index, commit in
                        let selected = range.map { index >= $0.from && index <= $0.to } ?? false
                        row(selected: selected, top: index == range?.from, bottom: index == range?.to) {
                            pick(index, extend: NSEvent.modifierFlags.contains(.shift))
                        } content: {
                            Text(commit.shortOid).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                            Text(commit.headline).lineLimit(1)
                            Spacer(minLength: 8)
                            Avatar(actor: commit.author, size: 14)
                            Text(timeAgoPhrase(commit.date)).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize()
                        }
                    }
                }
                .padding(4)
            }
            .frame(maxHeight: 360)
            Divider()
            Text("Click a commit to see its changes. Shift-click another to include the commits between.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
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
            model.showCommits(CommitRange(from: anchor, to: index))
        } else {
            anchor = index
            model.showCommits(CommitRange(from: index, to: index))
        }
    }
}
