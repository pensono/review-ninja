import AppKit
import ReviewCore
import SwiftUI

/// Converts a 6-digit GitHub label hex color (e.g. `"d73a4a"`) into a SwiftUI `Color`.
func labelSwatchColor(_ hex: String?) -> Color? {
    guard let raw = hex?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
    let clean = raw.hasPrefix("#") ? String(raw.dropFirst()) : raw
    guard clean.count == 6, let value = UInt32(clean, radix: 16) else { return nil }
    return Color(
        red: Double((value >> 16) & 0xFF) / 255,
        green: Double((value >> 8) & 0xFF) / 255,
        blue: Double(value & 0xFF) / 255
    )
}

/// Compact pill for displaying a GitHub label with its swatch color dot and subtle tinted capsule.
struct LabelPill: View {
    let name: String
    var colorHex: String? = nil

    var body: some View {
        let swatch = labelSwatchColor(colorHex)
        HStack(spacing: 4) {
            if let swatch {
                Circle()
                    .fill(swatch)
                    .frame(width: 6, height: 6)
            }
            Text(name)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.primary.opacity(0.85))
                .lineLimit(1)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 1.5)
        .background(
            swatch?.opacity(0.13) ?? Color.primary.opacity(0.06),
            in: Capsule()
        )
        .overlay {
            Capsule()
                .strokeBorder(swatch?.opacity(0.30) ?? Color.primary.opacity(0.10))
        }
        .fixedSize()
    }
}

/// Formats `owner/repo` with a muted owner prefix and crisp repo name.
struct RepoLabel: View {
    let repo: String
    var accented = false
    var highlighted = false
    var fontSize: CGFloat = 12

    var body: some View {
        let parts = repo.split(separator: "/", maxSplits: 1)
        if parts.count == 2 {
            HStack(spacing: 0) {
                Text("\(parts[0])/")
                    .foregroundStyle(
                        highlighted
                            ? Color.white.opacity(0.78)
                            : accented ? Color.accentColor.opacity(0.72) : Color.secondary.opacity(0.75)
                    )
                Text(String(parts[1]))
                    .fontWeight(.medium)
                    .foregroundStyle(
                        highlighted ? Color.white : accented ? Color.accentColor : Color.primary
                    )
            }
            .font(.system(size: fontSize))
        } else {
            Text(repo)
                .font(.system(size: fontSize, weight: .medium))
                .foregroundStyle(highlighted ? Color.white : accented ? Color.accentColor : Color.primary)
        }
    }
}

/// Token-chip selector with a floating recency-sorted dropdown panel.
/// Used across Triage list editing and Sidebar section configuration.
struct TokenSelector: View {
    let app: AppModel
    let kind: SuggestionKind
    let label: String
    let placeholder: String
    let values: [String]
    var listedRepos: [String] = []
    var excluded = false
    let onChange: ([String]) -> Void

    @State private var input = ""
    @State private var focused = false
    @State private var dismissed = false
    @State private var highlight = 0
    @State private var suggestions: [AppModel.SuggestionItem] = []
    @State private var anchorBox = AnchorBox()
    @State private var focusTick = 0

    private struct Lookup: Equatable {
        var input: String
        var focused: Bool
        var values: [String]
        var listedRepos: [String]
    }

    private var open: Bool { focused && !dismissed && !suggestions.isEmpty }
    private var active: Int { suggestions.isEmpty ? 0 : min(highlight, suggestions.count - 1) }

    private func parse(_ text: String) -> [String] {
        switch kind {
        case .repos: parseRepos(text)
        case .people: parsePeople(text)
        case .labels: parseLabels(text)
        }
    }

    private func add(_ raw: String) {
        let parsed = parse(raw)
        guard !parsed.isEmpty else { return }
        var next = values
        for item in parsed where !next.contains(where: { $0.caseInsensitiveCompare(item) == .orderedSame }) {
            next.append(item)
        }
        onChange(next)
        input = ""
        dismissed = false
        highlight = 0
    }

    private func remove(_ item: String) {
        onChange(values.filter { $0 != item })
    }

    private func removeLast() {
        guard !values.isEmpty else { return }
        onChange(Array(values.dropLast()))
    }

    private func handle(_ key: InlineTokenTextField.Key) -> Bool {
        switch key {
        case .up, .down:
            guard !suggestions.isEmpty else { return false }
            if dismissed {
                dismissed = false
                highlight = 0
                return true
            }
            highlight = (active + (key == .down ? 1 : -1) + suggestions.count) % suggestions.count
            return true
        case .tab:
            guard open else { return false }
            if !input.trimmingCharacters(in: .whitespaces).isEmpty {
                add(suggestions[active].value)
                return true
            }
            return false
        case .submit:
            if open, !input.trimmingCharacters(in: .whitespaces).isEmpty || highlight < suggestions.count {
                // If the user typed an exact valid token that isn't in suggestions, commit what they typed.
                let trimmed = input.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty,
                   !suggestions.contains(where: { $0.value.caseInsensitiveCompare(trimmed) == .orderedSame }),
                   !parse(trimmed).isEmpty,
                   kind != .labels
                {
                    add(trimmed)
                } else {
                    add(suggestions[active].value)
                }
                return true
            }
            if !input.trimmingCharacters(in: .whitespaces).isEmpty {
                add(input)
                return true
            }
            return false
        case .cancel:
            if open {
                dismissed = true
                return true
            }
            return false
        case .deleteBackward:
            if input.isEmpty && !values.isEmpty {
                removeLast()
                return true
            }
            return false
        }
    }

    var body: some View {
        HStack(alignment: .center, spacing: 6) {
            FlowRow(spacing: 5, verticalAlignment: .center) {
                ForEach(values, id: \.self) { value in
                    chip(value)
                }

                InlineTokenTextField(
                    text: Binding(
                        get: { input },
                        set: { next in
                            // Comma acts as quick delimiter for repos and people.
                            if kind != .labels, next.contains(",") {
                                let parts = next.split(separator: ",", omittingEmptySubsequences: false)
                                let committed = parts.dropLast().joined(separator: ",")
                                if !committed.trimmingCharacters(in: .whitespaces).isEmpty {
                                    add(committed)
                                    input = String(parts.last ?? "").trimmingCharacters(in: .whitespaces)
                                    return
                                }
                            }
                            input = next
                            dismissed = false
                            highlight = 0
                        }
                    ),
                    label: label,
                    prompt: values.isEmpty ? placeholder : "Add…",
                    kind: kind,
                    suggestions: open ? suggestions : [],
                    highlight: active,
                    anchorBox: anchorBox,
                    focusTick: focusTick,
                    onFocus: { isFocused in
                        focused = isFocused
                        if isFocused {
                            dismissed = false
                            highlight = 0
                        } else if !input.trimmingCharacters(in: .whitespaces).isEmpty {
                            add(input)
                        }
                    },
                    onKey: handle,
                    onPick: { picked in
                        add(picked)
                    },
                    onDismiss: {
                        dismissed = true
                    }
                )
                .frame(minWidth: values.isEmpty ? 160 : 80, maxWidth: .infinity)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                if open {
                    dismissed = true
                } else {
                    dismissed = false
                    focusTick += 1
                }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(focused ? Color.secondary : Color.secondary.opacity(0.6))
                    .rotationEffect(.degrees(open ? 180 : 0))
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Show suggestions")
            .handCursor()
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .frame(minHeight: 24, alignment: .leading)
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(
                    focused ? Color(nsColor: .keyboardFocusIndicatorColor) : Color(nsColor: .separatorColor),
                    lineWidth: focused ? 1 : 0.75
                )
        }
        .overlay {
            if focused {
                RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                    .stroke(Color(nsColor: .keyboardFocusIndicatorColor).opacity(0.35), lineWidth: 2.5)
                    .padding(-1.5)
            }
        }
        .background {
            AnchorView(box: anchorBox)
        }
        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .onTapGesture {
            dismissed = false
            focusTick += 1
        }
        .task(id: listedRepos) {
            guard kind == .labels, !values.isEmpty else { return }
            await app.ensureRepoLabels(listedRepos: listedRepos)
        }
        .task(id: Lookup(input: input, focused: focused, values: values, listedRepos: listedRepos)) {
            guard focused else {
                suggestions = []
                return
            }
            if !input.isEmpty {
                try? await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled else { return }
            }
            let found = await app.suggestionItems(kind, for: input, listedRepos: listedRepos, excluding: values)
            if !Task.isCancelled {
                suggestions = found
                highlight = 0
            }
        }
    }

    @ViewBuilder
    private func chip(_ value: String) -> some View {
        let labelSwatch = kind == .labels ? labelSwatchColor(app.labelColor(for: value, listedRepos: listedRepos)) : nil
        let tint: Color = excluded ? Color.diffDel : (labelSwatch ?? Color.accentColor)
        HStack(spacing: 4.5) {
            switch kind {
            case .repos:
                RepoLabel(repo: value, accented: true, fontSize: 11.5)
            case .people:
                Text(excluded ? "−@\(value)" : "@\(value)")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(excluded ? Color.diffDel : Color.accentColor)
            case .labels:
                if excluded {
                    Text("−")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.diffDel)
                }
                if let labelSwatch {
                    Circle()
                        .fill(labelSwatch)
                        .frame(width: 7, height: 7)
                }
                Text(value)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(
                        excluded
                            ? (labelSwatch != nil ? Color.primary : Color.diffDel)
                            : (labelSwatch != nil ? Color.primary : Color.accentColor)
                    )
            }
            Button {
                remove(value)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(
                        labelSwatch != nil && !excluded ? Color.secondary : tint.opacity(0.75)
                    )
            }
            .buttonStyle(.plain)
            .help("Remove \(value)")
            .handCursor()
        }
        .padding(.horizontal, 6.5)
        .padding(.vertical, 2)
        .background(
            (excluded ? Color.diffDel : (labelSwatch ?? Color.accentColor))
                .opacity(labelSwatch != nil && !excluded ? 0.14 : 0.11),
            in: RoundedRectangle(cornerRadius: 5, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .strokeBorder(
                    (excluded ? Color.diffDel : (labelSwatch ?? Color.accentColor))
                        .opacity(labelSwatch != nil && !excluded ? 0.34 : 0.28)
                )
        }
    }
}

/// Shared row for displaying a GitHub person or org team with avatar, login, optional display name, and badge.
/// Used by both `TokenSelector`'s people dropdown and `AddReviewerPicker`.
struct PersonCandidateRow: View {
    let login: String
    var name: String? = nil
    var avatarURL: URL? = nil
    var isTeam = false
    var showAtPrefix = false
    var badge: String? = nil
    var avatarSize: CGFloat = 18
    var highlighted = false

    private var primaryText: String {
        if isTeam { return name ?? login }
        return showAtPrefix ? "@\(login)" : login
    }

    private var secondaryText: String? {
        if isTeam {
            return (name != nil && name != login) ? login : nil
        }
        guard let name, !name.isEmpty, name != login else { return nil }
        return name
    }

    var body: some View {
        HStack(spacing: 8) {
            if isTeam && avatarURL == nil {
                Image(systemName: "person.2.fill")
                    .font(.system(size: max(9, avatarSize * 0.48)))
                    .foregroundStyle(highlighted ? Color.white : Color.secondary)
                    .frame(width: avatarSize, height: avatarSize)
                    .background(
                        highlighted ? Color.white.opacity(0.2) : Color.primary.opacity(0.08),
                        in: Circle()
                    )
            } else {
                Avatar(
                    actor: Actor(login: name ?? login, avatarURL: avatarURL),
                    size: avatarSize
                )
            }

            HStack(spacing: 5) {
                Text(primaryText)
                    .font(.system(size: avatarSize >= 20 ? 12.5 : 12, weight: .medium))
                    .foregroundStyle(highlighted ? Color.white : Color.primary)
                    .lineLimit(1)
                if let secondaryText {
                    Text(secondaryText)
                        .font(.system(size: 11.5))
                        .foregroundStyle(highlighted ? Color.white.opacity(0.8) : Color.secondary)
                        .lineLimit(1)
                }
            }
            .truncationMode(.tail)

            Spacer(minLength: 6)

            if let badge {
                Text(badge)
                    .font(.system(size: 10.5))
                    .foregroundStyle(highlighted ? Color.white.opacity(0.75) : Color.secondary.opacity(0.75))
            }
        }
    }
}

private struct TokenSuggestionDropdown: View {
    let kind: SuggestionKind
    let suggestions: [AppModel.SuggestionItem]
    let highlight: Int
    let width: CGFloat
    let onPick: (String) -> Void

    @State private var hovered: Int?

    private func sectionTitle(for group: ReviewerCandidate.Group?) -> String? {
        switch group {
        case .org: "YOUR TEAM"
        case .participant: "REPO PARTICIPANTS"
        case .github: "OTHER GITHUB USERS"
        case nil: nil
        }
    }

    var body: some View {
        let showGroups = kind == .people && suggestions.contains { $0.group != nil }
        let sectionCount = showGroups
            ? suggestions.indices.filter { $0 == 0 || suggestions[$0].group != suggestions[$0 - 1].group }.count
            : 0
        let scrollable = (suggestions.count + sectionCount) > 9
        ScrollView {
            VStack(alignment: .leading, spacing: 1) {
                ForEach(Array(suggestions.enumerated()), id: \.element.id) { index, suggestion in
                    if showGroups {
                        let prevGroup = index > 0 ? suggestions[index - 1].group : nil
                        if index == 0 || suggestion.group != prevGroup,
                           let title = sectionTitle(for: suggestion.group)
                        {
                            if index > 0 {
                                Divider().padding(.vertical, 4).padding(.horizontal, 6)
                            }
                            Text(title)
                                .font(.system(size: 10, weight: .semibold))
                                .tracking(0.3)
                                .foregroundStyle(.tertiary)
                                .padding(.horizontal, 8)
                                .padding(.top, index == 0 ? 3 : 0)
                                .padding(.bottom, 2)
                        }
                    }

                    let active = hovered == index || (hovered == nil && index == highlight)
                    Group {
                        switch kind {
                        case .repos:
                            HStack(spacing: 6) {
                                RepoLabel(repo: suggestion.value, highlighted: active, fontSize: 12)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer(minLength: 0)
                            }
                        case .people:
                            PersonCandidateRow(
                                login: suggestion.value,
                                name: suggestion.name,
                                avatarURL: suggestion.avatarURL,
                                showAtPrefix: true,
                                avatarSize: 18,
                                highlighted: active
                            )
                        case .labels:
                            let swatch = labelSwatchColor(suggestion.color)
                            HStack(spacing: 7) {
                                Circle()
                                    .fill(swatch ?? Color.secondary.opacity(0.45))
                                    .frame(width: 8, height: 8)
                                    .overlay {
                                        Circle()
                                            .strokeBorder(
                                                active ? Color.white.opacity(0.55) : Color.primary.opacity(0.14),
                                                lineWidth: 0.75
                                            )
                                    }
                                Text(suggestion.value)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(active ? Color.white : Color.primary)
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        active ? Color.accentColor : Color.clear,
                        in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                    )
                    .contentShape(Rectangle())
                    .onHover { inside in
                        if inside { hovered = index } else if hovered == index { hovered = nil }
                    }
                    .onTapGesture { onPick(suggestion.value) }
                }
            }
            .padding(4)
        }
        .frame(width: width)
        .frame(height: scrollable ? 280 : nil)
        .frame(maxHeight: 280)
        .fixedSize(horizontal: false, vertical: !scrollable)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor))
        }
    }
}

private final class AnchorBox {
    weak var view: NSView?
}

private struct AnchorView: NSViewRepresentable {
    let box: AnchorBox

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        box.view = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        box.view = nsView
    }
}

/// Borderless AppKit text field inside `TokenSelector` that intercepts arrows, Return, Tab, Escape,
/// and Backspace, and floats the recency dropdown panel cleanly beneath the token well.
private struct InlineTokenTextField: NSViewRepresentable {
    enum Key { case up, down, tab, submit, cancel, deleteBackward }

    @Binding var text: String
    let label: String
    let prompt: String
    let kind: SuggestionKind
    let suggestions: [AppModel.SuggestionItem]
    let highlight: Int
    let anchorBox: AnchorBox
    let focusTick: Int
    let onFocus: (Bool) -> Void
    let onKey: (Key) -> Bool
    let onPick: (String) -> Void
    let onDismiss: () -> Void

    func makeNSView(context: Context) -> FocusField {
        let field = FocusField()
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: NSFont.systemFontSize)
        field.placeholderString = prompt
        field.setAccessibilityLabel(label)
        field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.delegate = context.coordinator
        field.stringValue = text
        return field
    }

    func updateNSView(_ field: FocusField, context: Context) {
        context.coordinator.parent = self
        field.onFocus = { onFocus(true) }
        if field.placeholderString != prompt {
            field.placeholderString = prompt
        }
        if field.stringValue != text {
            field.stringValue = text
            field.currentEditor()?.selectedRange = NSRange(location: (text as NSString).length, length: 0)
        }
        if context.coordinator.lastFocusTick != focusTick {
            context.coordinator.lastFocusTick = focusTick
            DispatchQueue.main.async {
                field.window?.makeFirstResponder(field)
            }
        }
        if suggestions.isEmpty {
            context.coordinator.hideSuggestions()
        } else {
            context.coordinator.showSuggestions(below: anchorBox.view ?? field, field: field) { width in
                TokenSuggestionDropdown(
                    kind: kind,
                    suggestions: suggestions,
                    highlight: highlight,
                    width: width,
                    onPick: onPick
                )
            }
        }
    }

    static func dismantleNSView(_ field: FocusField, coordinator: Coordinator) {
        coordinator.hideSuggestions()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: FocusField, context: Context) -> CGSize? {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 120
        let height = ceil(nsView.intrinsicContentSize.height)
        return CGSize(width: max(60, width), height: max(15, height))
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: InlineTokenTextField
        var lastFocusTick = 0
        private var panel: DropdownPanel?
        private var host: FirstMouseDropdownHostingView<TokenSuggestionDropdown>?
        private weak var anchorView: NSView?
        private weak var field: FocusField?
        private var outsideClickMonitor: Any?

        init(parent: InlineTokenTextField) { self.parent = parent }

        deinit {
            if let monitor = outsideClickMonitor {
                NSEvent.removeMonitor(monitor)
            }
        }

        func showSuggestions(
            below anchor: NSView,
            field: FocusField,
            content: (CGFloat) -> TokenSuggestionDropdown
        ) {
            guard let window = anchor.window else { return }
            self.anchorView = anchor
            self.field = field
            let anchorInWindow = anchor.convert(anchor.bounds, to: nil)
            let screenRect = window.convertToScreen(anchorInWindow)
            let width = max(220, screenRect.width)
            let view = content(width)
            let host = self.host ?? FirstMouseDropdownHostingView(rootView: view)
            host.rootView = view
            let panel = self.panel ?? DropdownPanel(content: host)
            self.host = host
            self.panel = panel
            let height = min(280, max(36, host.fittingSize.height))
            let originX = screenRect.minX
            let belowY = screenRect.minY - 4 - height
            let screenBottom = (window.screen?.visibleFrame.minY ?? 0) + 8
            let originY = belowY >= screenBottom ? belowY : screenRect.maxY + 4
            panel.setFrame(
                NSRect(x: originX, y: originY, width: width, height: height),
                display: true
            )
            if panel.parent !== window {
                panel.parent?.removeChildWindow(panel)
                window.addChildWindow(panel, ordered: .above)
            }
            panel.orderFront(nil)
            installOutsideClickMonitor()
        }

        func hideSuggestions() {
            removeOutsideClickMonitor()
            guard let panel, panel.isVisible else { return }
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
        }

        private func installOutsideClickMonitor() {
            guard outsideClickMonitor == nil else { return }
            outsideClickMonitor = NSEvent.addLocalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
            ) { [weak self] event in
                guard let self, let panel = self.panel, panel.isVisible else { return event }
                if event.window === panel { return event }
                if let anchor = self.anchorView, event.window === anchor.window {
                    let pt = anchor.convert(event.locationInWindow, from: nil)
                    if anchor.bounds.contains(pt) { return event }
                }
                self.hideSuggestions()
                self.parent.onDismiss()
                // After AppKit routes the click, resign first responder if this field is still editing
                // (clicking non-focusable SwiftUI background does not resign NSTextField automatically).
                let field = self.field
                DispatchQueue.main.async {
                    if let field, field.currentEditor() != nil {
                        field.window?.makeFirstResponder(nil)
                    }
                }
                return event
            }
        }

        private func removeOutsideClickMonitor() {
            if let monitor = outsideClickMonitor {
                NSEvent.removeMonitor(monitor)
                outsideClickMonitor = nil
            }
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        func controlTextDidBeginEditing(_ notification: Notification) {
            parent.onFocus(true)
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            parent.onFocus(false)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.moveUp(_:)): parent.onKey(.up)
            case #selector(NSResponder.moveDown(_:)): parent.onKey(.down)
            case #selector(NSResponder.insertTab(_:)): parent.onKey(.tab)
            case #selector(NSResponder.insertNewline(_:)): parent.onKey(.submit)
            case #selector(NSResponder.cancelOperation(_:)): parent.onKey(.cancel)
            case #selector(NSResponder.deleteBackward(_:)): parent.onKey(.deleteBackward)
            default: false
            }
        }
    }

    final class FocusField: NSTextField {
        var onFocus: (() -> Void)?

        override func becomeFirstResponder() -> Bool {
            let became = super.becomeFirstResponder()
            if became { onFocus?() }
            return became
        }
    }

    final class DropdownPanel: NSPanel {
        init(content: NSView) {
            super.init(
                contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
            contentView = content
            isOpaque = false
            backgroundColor = .clear
            hasShadow = true
            isReleasedWhenClosed = false
            hidesOnDeactivate = true
        }

        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    final class FirstMouseDropdownHostingView<Content: View>: NSHostingView<Content> {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }
}
