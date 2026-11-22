import ReviewCore
import SwiftUI

/// A check in the popover, highlighted under the pointer like a menu item and opening its run when clicked.
private struct CheckRow: View {
    let check: CheckItem
    @State private var hovering = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        let label = HStack(spacing: 8) {
            CheckStateIcon(state: check.state)
                .font(.system(size: 10, weight: .bold))
                .frame(width: 14)
            Text(check.name).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 8)
            if check.url != nil {
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .opacity(hovering ? 1 : 0)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 26)
        .background(
            hovering && check.url != nil ? Color.primary.opacity(0.08) : Color.clear,
            in: RoundedRectangle(cornerRadius: 5)
        )
        .contentShape(Rectangle())
        .onHover { hovering = $0 }

        if let url = check.url {
            Button { openURL(url) } label: { label }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .help("Open \(check.name)")
                .handCursor()
        } else {
            label
        }
    }
}

/// The checks of the toolbar's popover. What needs attention comes first, and passing
/// checks fold away behind it.
struct ChecksPopover: View {
    let checks: [CheckItem]
    @State private var showPassing = false

    private static let rowHeight: CGFloat = 26
    private static let visibleRows = 16

    private var failing: [CheckItem] { checks.filter { $0.state?.isFailing == true } }
    private var running: [CheckItem] { checks.filter { $0.state == .pending || $0.state == .expected } }
    private var passing: [CheckItem] { checks.filter { $0.state == .success } }
    private var other: [CheckItem] { checks.filter { $0.state == nil } }

    var body: some View {
        let attention = failing + running + other
        let folded = !attention.isEmpty && !passing.isEmpty
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("Checks").fontWeight(.semibold)
                Spacer()
                tally.font(.system(size: 12))
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 6)

            let rows = VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(attention.enumerated()), id: \.offset) { CheckRow(check: $1) }
                if folded {
                    Divider().padding(.vertical, 4).padding(.horizontal, 8)
                    passingToggle
                }
                if !folded || showPassing {
                    ForEach(Array(passing.enumerated()), id: \.offset) { CheckRow(check: $1) }
                }
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 6)

            let shown = attention.count + (folded ? 1 : 0) + (!folded || showPassing ? passing.count : 0)
            if shown > Self.visibleRows {
                ScrollView { rows }
                    .frame(height: CGFloat(Self.visibleRows) * Self.rowHeight + 6)
            } else {
                rows
            }
        }
        .font(.system(size: 13))
        .frame(width: 320)
    }

    /// "2 failing · 1 running", or "All 14 passed". The fold says how many passed otherwise.
    private var tally: Text {
        if failing.isEmpty && running.isEmpty {
            let all = passing.count == checks.count
            return Text(!all ? "\(passing.count) passed" : checks.count == 1 ? "Passed" : "All \(checks.count) passed")
                .foregroundStyle(.secondary)
        }
        var parts: [Text] = []
        if !failing.isEmpty { parts.append(Text("\(failing.count) failing").foregroundStyle(Color.diffDel)) }
        if !running.isEmpty { parts.append(Text("\(running.count) running").foregroundStyle(Color.warning)) }
        return parts.dropFirst().reduce(parts[0]) { $0 + Text(" · ").foregroundStyle(.tertiary) + $1 }
    }

    private var passingToggle: some View {
        Button {
            showPassing.toggle()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                    .rotationEffect(.degrees(showPassing ? 90 : 0))
                    .frame(width: 14)
                Text("\(passing.count) passed")
                Spacer()
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .frame(height: Self.rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .handCursor()
    }
}
