import ReviewCore
import SwiftUI

/// Compact picker shown inside an `NSPopover` when Cmd-clicking a symbol matches multiple definitions.
struct DefinitionPickerView: View {
    let picker: DefinitionPickerState
    let onSelect: (DefinitionTarget) -> Void
    let onDismiss: () -> Void

    @State private var selectedIndex = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text("Definitions of")
                    .foregroundStyle(.secondary)
                Text(picker.symbol)
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text("\(picker.targets.count)")
                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
            .font(.system(size: 11.5))
            .padding(.horizontal, 10)
            .padding(.vertical, 7)

            Divider()

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(picker.targets.enumerated()), id: \.element.id) { index, target in
                            row(target, selected: index == selectedIndex)
                                .id(index)
                                .contentShape(Rectangle())
                                .onTapGesture { onSelect(target) }
                                .onHover { hovering in
                                    if hovering { selectedIndex = index }
                                }
                        }
                    }
                    .padding(.vertical, 4)
                }
                .onChange(of: selectedIndex) { _, next in
                    proxy.scrollTo(next, anchor: .center)
                }
            }
            .frame(maxHeight: 280)
        }
        .frame(width: 440)
        .onKeyPress(.downArrow) {
            selectedIndex = min(picker.targets.count - 1, selectedIndex + 1)
            return .handled
        }
        .onKeyPress(.upArrow) {
            selectedIndex = max(0, selectedIndex - 1)
            return .handled
        }
        .onKeyPress(.return) {
            if picker.targets.indices.contains(selectedIndex) {
                onSelect(picker.targets[selectedIndex])
            }
            return .handled
        }
        .onKeyPress(.escape) {
            onDismiss()
            return .handled
        }
    }

    private func row(_ target: DefinitionTarget, selected: Bool) -> some View {
        let dir = (target.path as NSString).deletingLastPathComponent
        let file = (target.path as NSString).lastPathComponent
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                kindBadge(target.kind)
                HStack(spacing: 0) {
                    Text(file)
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    Text(":\(target.line)")
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(selected ? Color.primary.opacity(0.8) : Color.secondary)
                }
                if !dir.isEmpty {
                    Text(dir)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
                Spacer(minLength: 4)
            }
            Text(target.preview)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(selected ? Color.accentColor.opacity(0.16) : Color.clear)
                .padding(.horizontal, 4)
        )
    }

    private func kindBadge(_ kind: DefinitionKind) -> some View {
        let (letter, color): (String, Color) =
            switch kind {
            case .type: ("T", .purple)
            case .function: ("F", .blue)
            case .method: ("M", .indigo)
            case .property: ("P", .teal)
            case .constant: ("C", .orange)
            case .variable: ("V", .green)
            case .enumCase: ("E", .pink)
            case .module: ("D", .secondary)
            }
        return Text(letter)
            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
            .foregroundStyle(color)
            .frame(width: 16, height: 16)
            .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
    }
}
