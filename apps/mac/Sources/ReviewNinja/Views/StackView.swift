import ReviewCore
import SwiftUI

private struct StackRow: View {
    let entry: PullStackEntry
    let isCurrent: Bool
    let onOpen: () -> Void
    @State private var hovering = false

    var body: some View {
        let row = HStack(spacing: 8) {
            PullStateIcon(state: entry.state, isDraft: entry.isDraft, size: 12)
                .frame(width: 14)
            Text(entry.title)
                .fontWeight(isCurrent ? .medium : .regular)
                .foregroundStyle(isCurrent || entry.state == .open ? .primary : .secondary)
                .lineLimit(1)
            Spacer(minLength: 8)
            Text("#\(String(entry.number))")
                .font(.system(size: 11.5))
                .monospacedDigit()
                .foregroundStyle(isCurrent ? .secondary : .tertiary)
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(
            isCurrent
                ? Color.primary.opacity(0.08)
                : hovering ? Color.primary.opacity(0.05) : Color.clear,
            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
        )
        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

        if isCurrent {
            row
        } else {
            Button(action: onOpen) { row }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .onHover { hovering = $0 }
                .handCursor()
                .help("#\(entry.number): \(entry.title)")
        }
    }
}

/// Overview sidebar card listing the pull requests in a stack in order, with click-to-open navigation.
struct StackCard: View {
    let stack: PullStack
    let currentNumber: Int
    let owner: String
    let repo: String
    let onOpen: (PullRef) -> Void

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 1) {
                ForEach(stack.entries) { entry in
                    StackRow(
                        entry: entry,
                        isCurrent: entry.number == currentNumber
                    ) {
                        onOpen(PullRef(owner: owner, repo: repo, number: entry.number))
                    }
                }
            }
            .padding(4)
        }
    }
}

/// Toolbar popover listing every pull request in the current stack for quick navigation from any tab.
struct StackPopover: View {
    let app: AppModel
    let detail: PullDetail
    let stack: PullStack
    let onClose: () -> Void

    private static let rowHeight: CGFloat = 29
    private static let visibleRows = 12

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("Stack").fontWeight(.semibold)
                Spacer()
                Text("\(stack.position) of \(stack.size)")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 6)

            let rows = VStack(alignment: .leading, spacing: 1) {
                ForEach(stack.entries) { entry in
                    StackRow(
                        entry: entry,
                        isCurrent: entry.number == detail.summary.ref.number
                    ) {
                        onClose()
                        app.open(PullRef(owner: detail.summary.ref.owner, repo: detail.summary.ref.repo, number: entry.number))
                    }
                }
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 6)

            if stack.entries.count > Self.visibleRows {
                ScrollView { rows }
                    .frame(height: CGFloat(Self.visibleRows) * Self.rowHeight + 6)
            } else {
                rows
            }
        }
        .font(.system(size: 13))
        .frame(width: 320)
    }
}

/// Informational banner inside `MergePopover` shown only when merging this PR will also merge open PRs below it.
struct StackMergeCallout: View {
    let stack: PullStack

    var body: some View {
        let downstack = stack.openDownstackEntries
        if !downstack.isEmpty {
            let refs = downstack.map { "#\($0.number)" }.joined(separator: ", ")
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "square.stack.3d.up")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(width: 16)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Merges \(downstack.count + 1) PRs into \(stack.baseRefName)")
                        .font(.system(size: 12, weight: .medium))
                    Text("Also merges \(refs) below this one.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
        }
    }
}
