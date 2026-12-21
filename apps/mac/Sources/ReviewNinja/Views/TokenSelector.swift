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
            .lineLimit(1)
        } else {
            Text(repo)
                .font(.system(size: fontSize, weight: .medium))
                .foregroundStyle(highlighted ? Color.white : accented ? Color.accentColor : Color.primary)
                .lineLimit(1)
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

/// Direct one-click toggle pills for recent workspace repos, people, and labels, with a searchable `+ More` popover.
struct TogglePillPicker: View {
    let app: AppModel
    let kind: SuggestionKind
    let placeholder: String
    let values: [String]
    var listedRepos: [String] = []
    let onChange: ([String]) -> Void

    @State private var quickSuggestions: [AppModel.SuggestionItem]
    @State private var popoverOpen = false
    @State private var searchText = ""
    @State private var popoverSuggestions: [AppModel.SuggestionItem] = []
    @State private var hoveredValue: String?
    @State private var hoveredPopoverID: String?
    @FocusState private var searchFocused: Bool

    init(
        app: AppModel,
        kind: SuggestionKind,
        placeholder: String,
        values: [String],
        listedRepos: [String] = [],
        onChange: @escaping ([String]) -> Void
    ) {
        self.app = app
        self.kind = kind
        self.placeholder = placeholder
        self.values = values
        self.listedRepos = listedRepos
        self.onChange = onChange
        _quickSuggestions = State(initialValue: app.cachedSuggestionItems(kind, listedRepos: listedRepos))
    }

    private var selectedKeys: Set<String> {
        Set(values.map { $0.lowercased() })
    }

    private var inlineItems: [(value: String, selected: Bool, item: AppModel.SuggestionItem?)] {
        let byKey = Dictionary(
            quickSuggestions.map { ($0.value.lowercased(), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var result: [(value: String, selected: Bool, item: AppModel.SuggestionItem?)] = values.map { value in
            (value, true, byKey[value.lowercased()])
        }
        let unselectedCap = max(2, min(4, 5 - values.count))
        var added = 0
        if kind == .repos {
            // Surface only the top organization in the inline chips; all organizations live in `+ More`.
            if let topOrg = quickSuggestions.first(where: {
                isOrgScope($0.value) && !selectedKeys.contains($0.value.lowercased())
            }) {
                result.append((topOrg.value, false, topOrg))
                added += 1
            }
        }
        for item in quickSuggestions {
            guard added < unselectedCap else { break }
            if kind == .repos && isOrgScope(item.value) { continue }
            if !selectedKeys.contains(item.value.lowercased()) {
                result.append((item.value, false, item))
                added += 1
            }
        }
        return result
    }

    private var shareSingleOwner: Bool {
        guard kind == .repos else { return false }
        let owners = Set(inlineItems.compactMap { entry -> String? in
            let parts = entry.value.split(separator: "/", maxSplits: 1)
            return parts.count == 2 ? String(parts[0]).lowercased() : nil
        })
        return owners.count == 1
    }

    private func toggle(_ value: String) {
        if let existingIndex = values.firstIndex(where: { $0.caseInsensitiveCompare(value) == .orderedSame }) {
            var next = values
            next.remove(at: existingIndex)
            onChange(next)
        } else {
            onChange(values + [value])
        }
    }

    private func parse(_ text: String) -> [String] {
        switch kind {
        case .repos: parseRepos(text)
        case .people: parsePeople(text)
        case .labels: parseLabels(text)
        }
    }

    private func commitSearchInput() {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let exact = popoverSuggestions.first(where: { $0.value.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            toggle(exact.value)
            searchText = ""
            return
        }
        let parsed = parse(trimmed)
        if !parsed.isEmpty, kind != .labels || popoverSuggestions.isEmpty {
            var next = values
            for item in parsed where !next.contains(where: { $0.caseInsensitiveCompare(item) == .orderedSame }) {
                next.append(item)
            }
            onChange(next)
            searchText = ""
            return
        }
        if let first = popoverSuggestions.first {
            toggle(first.value)
            searchText = ""
        }
    }

    private func sectionTitle(for group: ReviewerCandidate.Group?) -> String? {
        switch group {
        case .org: "YOUR TEAM"
        case .participant: "REPO PARTICIPANTS"
        case .github: "OTHER GITHUB USERS"
        case nil: nil
        }
    }

    var body: some View {
        let items = inlineItems
        FlowRow(spacing: 6, verticalAlignment: .center) {
            ForEach(items, id: \.value) { entry in
                pillButton(value: entry.value, selected: entry.selected, item: entry.item)
            }

            Button {
                popoverOpen.toggle()
            } label: {
                Text(items.isEmpty ? "+ Add" : "+ More")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 9)
                    .frame(height: 24)
                    .background(
                        popoverOpen ? Color.primary.opacity(0.06) : Color.clear,
                        in: Capsule()
                    )
                    .overlay {
                        Capsule()
                            .strokeBorder(
                                Color.primary.opacity(popoverOpen ? 0.22 : 0.14),
                                style: StrokeStyle(lineWidth: 1, dash: popoverOpen ? [] : [3, 2.5])
                            )
                    }
            }
            .buttonStyle(.plain)
            .handCursor()
            .popover(isPresented: $popoverOpen, arrowEdge: .bottom) {
                popoverContent
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: listedRepos) {
            if kind == .labels {
                await app.ensureRepoLabels(listedRepos: listedRepos)
            }
            quickSuggestions = await app.suggestionItems(kind, for: "", listedRepos: listedRepos)
        }
    }

    @ViewBuilder
    private func pillButton(value: String, selected: Bool, item: AppModel.SuggestionItem?) -> some View {
        let isHovered = hoveredValue == value
        let labelSwatch: Color? =
            kind == .labels
            ? labelSwatchColor(item?.color ?? app.labelColor(for: value, listedRepos: listedRepos))
            : nil
        let selectedTint: Color = kind == .labels ? (labelSwatch ?? Color.accentColor) : Color.accentColor

        Button {
            toggle(value)
        } label: {
            HStack(spacing: 5) {
                switch kind {
                case .repos:
                    if let org = orgScopeName(value) {
                        Image(systemName: "building.2")
                            .font(.system(size: 10.5))
                            .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                        Text(org)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                            .lineLimit(1)
                    } else if shareSingleOwner, let short = value.split(separator: "/", maxSplits: 1).last {
                        Text(String(short))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                            .lineLimit(1)
                    } else {
                        RepoLabel(repo: value, accented: selected, highlighted: false, fontSize: 12)
                            .opacity(selected ? 1 : 0.72)
                    }
                case .people:
                    Avatar(
                        actor: Actor(login: value, avatarURL: item?.avatarURL ?? app.avatarURL(for: value)),
                        size: 16
                    )
                    Text(value)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                        .lineLimit(1)
                case .labels:
                    Circle()
                        .fill(labelSwatch ?? (selected ? Color.accentColor : Color.secondary.opacity(0.45)))
                        .frame(width: 7, height: 7)
                    Text(value)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(
                            selected
                                ? (labelSwatch != nil ? Color.primary : Color.accentColor)
                                : Color.secondary
                        )
                        .lineLimit(1)
                }
            }
            .padding(.leading, kind == .people ? 4 : 9)
            .padding(.trailing, 9)
            .frame(height: 24)
            .background(
                selected
                    ? selectedTint.opacity(isHovered ? 0.22 : (labelSwatch != nil ? 0.18 : 0.15))
                    : (isHovered ? Color.primary.opacity(0.055) : Color.clear),
                in: Capsule()
            )
            .overlay {
                Capsule()
                    .strokeBorder(
                        selected
                            ? selectedTint.opacity(labelSwatch != nil ? 0.46 : 0.42)
                            : Color.primary.opacity(isHovered ? 0.18 : 0.12)
                    )
            }
        }
        .buttonStyle(.plain)
        .help(
            kind == .repos
                ? (orgScopeName(value).map { "All repositories in \($0)" } ?? value)
                : (selected ? "Remove \(value)" : "Select \(value)")
        )
        .onHover { inside in
            if inside { hoveredValue = value } else if hoveredValue == value { hoveredValue = nil }
        }
        .handCursor()
    }

    private var popoverContent: some View {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let customCandidates: [String] = {
            guard !trimmed.isEmpty else { return [] }
            let parsed = parse(trimmed)
            return parsed.filter { candidate in
                !popoverSuggestions.contains { $0.value.caseInsensitiveCompare(candidate) == .orderedSame }
            }
        }()
        let showPeopleGroups = kind == .people && popoverSuggestions.contains { $0.group != nil }
        let showRepoGroups = kind == .repos && popoverSuggestions.contains { isOrgScope($0.value) }

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12))
                    .foregroundStyle(.tertiary)
                TextField(placeholder, text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .focused($searchFocused)
                    .onSubmit(commitSearchInput)
                    .onExitCommand { popoverOpen = false }
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .padding(.horizontal, 10)
            .padding(.top, 10)

            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(customCandidates, id: \.self) { candidate in
                        let rowID = "add:\(candidate)"
                        let isHovered = hoveredPopoverID == rowID
                        Button {
                            toggle(candidate)
                            searchText = ""
                        } label: {
                            HStack(spacing: 7) {
                                Image(systemName: "plus")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                Text("Add \"\(candidate)\"")
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(.primary)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(
                                isHovered ? Color.primary.opacity(0.08) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .onHover { inside in
                            hoveredPopoverID = inside ? rowID : (hoveredPopoverID == rowID ? nil : hoveredPopoverID)
                        }
                        .handCursor()
                    }

                    if popoverSuggestions.isEmpty && customCandidates.isEmpty {
                        Text("No matches")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 10)
                    } else {
                        ForEach(Array(popoverSuggestions.enumerated()), id: \.element.id) { index, suggestion in
                            if showPeopleGroups {
                                let prevGroup = index > 0 ? popoverSuggestions[index - 1].group : nil
                                if index == 0 || suggestion.group != prevGroup,
                                   let title = sectionTitle(for: suggestion.group)
                                {
                                    if index > 0 {
                                        Divider().padding(.vertical, 5).padding(.horizontal, 8)
                                    }
                                    Text(title)
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(.tertiary)
                                        .padding(.horizontal, 8)
                                        .padding(.top, index == 0 ? 2 : 0)
                                        .padding(.bottom, 2)
                                }
                            } else if showRepoGroups {
                                let isOrg = isOrgScope(suggestion.value)
                                let prevIsOrg = index > 0 ? isOrgScope(popoverSuggestions[index - 1].value) : nil
                                if index == 0 || isOrg != prevIsOrg {
                                    if index > 0 {
                                        Divider().padding(.vertical, 5).padding(.horizontal, 8)
                                    }
                                    Text(isOrg ? "ORGANIZATIONS" : "REPOSITORIES")
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(.tertiary)
                                        .padding(.horizontal, 8)
                                        .padding(.top, index == 0 ? 2 : 0)
                                        .padding(.bottom, 2)
                                }
                            }

                            let isSelected = selectedKeys.contains(suggestion.value.lowercased())
                            let rowID = suggestion.id
                            let isHovered = hoveredPopoverID == rowID
                            Button {
                                toggle(suggestion.value)
                            } label: {
                                HStack(spacing: 8) {
                                    switch kind {
                                    case .repos:
                                        if let org = orgScopeName(suggestion.value) {
                                            Image(systemName: "building.2")
                                                .font(.system(size: 11.5))
                                                .foregroundStyle(.secondary)
                                            Text(org)
                                                .font(.system(size: 12.5, weight: .medium))
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                            Text("All repos")
                                                .font(.system(size: 11))
                                                .foregroundStyle(.tertiary)
                                            Spacer(minLength: 0)
                                        } else {
                                            RepoLabel(repo: suggestion.value, fontSize: 12.5)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                            Spacer(minLength: 0)
                                        }
                                    case .people:
                                        PersonCandidateRow(
                                            login: suggestion.value,
                                            name: suggestion.name,
                                            avatarURL: suggestion.avatarURL ?? app.avatarURL(for: suggestion.value),
                                            showAtPrefix: false,
                                            avatarSize: 20
                                        )
                                    case .labels:
                                        let swatch = labelSwatchColor(suggestion.color)
                                        Circle()
                                            .fill(swatch ?? Color.secondary.opacity(0.45))
                                            .frame(width: 8, height: 8)
                                        Text(suggestion.value)
                                            .font(.system(size: 12.5, weight: .medium))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Spacer(minLength: 0)
                                    }

                                    if isSelected {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundStyle(Color.accentColor)
                                    }
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(
                                    isHovered
                                        ? Color.primary.opacity(0.08)
                                        : (isSelected ? Color.primary.opacity(0.045) : Color.clear),
                                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .onHover { inside in
                                hoveredPopoverID = inside ? rowID : (hoveredPopoverID == rowID ? nil : hoveredPopoverID)
                            }
                            .handCursor()
                        }
                    }
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 320, height: 340)
        .onAppear {
            searchText = ""
            hoveredPopoverID = nil
            if popoverSuggestions.isEmpty {
                popoverSuggestions = quickSuggestions
            }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(30))
                searchFocused = true
            }
        }
        .task(id: "\(searchText)|\(listedRepos.joined(separator: ","))") {
            if !searchText.isEmpty {
                try? await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled else { return }
            }
            let found = await app.suggestionItems(kind, for: searchText, listedRepos: listedRepos)
            if !Task.isCancelled {
                popoverSuggestions = found
            }
        }
    }
}

/// Shared editor card shell used by Sidebar custom sections (`SectionEditor`) and Triage lists (`TriageListEditor`).
struct FilterEditorCard<Content: View, LeadingFooter: View>: View {
    static var labelWidth: CGFloat { 82 }

    var bordered: Bool = true
    var deleteTitle: String? = nil
    var onDelete: (() -> Void)? = nil
    let onDone: () -> Void
    @ViewBuilder let leadingFooter: () -> LeadingFooter
    @ViewBuilder let content: () -> Content

    @State private var doneHovered = false

    init(
        bordered: Bool = true,
        deleteTitle: String? = nil,
        onDelete: (() -> Void)? = nil,
        onDone: @escaping () -> Void,
        @ViewBuilder leadingFooter: @escaping () -> LeadingFooter,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.bordered = bordered
        self.deleteTitle = deleteTitle
        self.onDelete = onDelete
        self.onDone = onDone
        self.leadingFooter = leadingFooter
        self.content = content
    }

    init(
        bordered: Bool = true,
        deleteTitle: String? = nil,
        onDelete: (() -> Void)? = nil,
        onDone: @escaping () -> Void,
        @ViewBuilder content: @escaping () -> Content
    ) where LeadingFooter == EmptyView {
        self.init(
            bordered: bordered,
            deleteTitle: deleteTitle,
            onDelete: onDelete,
            onDone: onDone,
            leadingFooter: { EmptyView() },
            content: content
        )
    }

    static func rowLabel(_ title: String, help: String? = nil, topPadding: CGFloat = 0) -> some View {
        Text(title)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .frame(width: labelWidth, alignment: .trailing)
            .padding(.top, topPadding)
            .help(help ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content()
                .padding(.horizontal, 14)
                .padding(.vertical, 12)

            Rectangle().fill(Color.primary.opacity(0.07)).frame(height: 1)

            HStack(spacing: 14) {
                leadingFooter()

                if let deleteTitle, let onDelete {
                    Button(action: onDelete) {
                        Text(deleteTitle)
                            .font(.system(size: 12))
                            .foregroundStyle(Color.diffDel)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .handCursor()
                }

                Spacer()

                Button(action: onDone) {
                    Text("Done")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .frame(height: 22)
                        .background(
                            Color.accentColor.opacity(doneHovered ? 0.9 : 1),
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                        )
                        .shadow(color: Color.black.opacity(0.18), radius: 1, y: 0.5)
                }
                .buttonStyle(.plain)
                .onHover { doneHovered = $0 }
                .handCursor()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if bordered {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(0.028))
            } else {
                Rectangle()
                    .fill(Color.primary.opacity(0.028))
            }
        }
        .overlay {
            if bordered {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08))
            }
        }
    }
}

/// Content-sized segmented control whose segments size to their own labels rather than stretching every segment
/// to the widest label (which overflows narrow settings panes when options vary in length).
struct CompactSegmentedPicker<Option: Hashable & Identifiable>: View {
    let options: [Option]
    let selection: Option
    let label: (Option) -> String
    let onSelect: (Option) -> Void

    @State private var hoveredID: Option.ID?

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options) { option in
                let active = option == selection
                let hovered = hoveredID == option.id
                Button {
                    if !active { onSelect(option) }
                } label: {
                    Text(label(option))
                        .font(.system(size: 12, weight: active ? .medium : .regular))
                        .foregroundStyle(active ? Color.white : (hovered ? Color.primary : Color.secondary))
                        .lineLimit(1)
                        .padding(.horizontal, 9)
                        .frame(height: 22)
                        .background(
                            active
                                ? Color.accentColor
                                : (hovered ? Color.primary.opacity(0.06) : Color.clear),
                            in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                }
                .buttonStyle(.plain)
                .onHover { inside in
                    if inside {
                        hoveredID = option.id
                    } else if hoveredID == option.id {
                        hoveredID = nil
                    }
                }
                .handCursor()
            }
        }
        .padding(2)
        .background(Color.primary.opacity(0.065), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.07))
        }
        .fixedSize()
    }
}
