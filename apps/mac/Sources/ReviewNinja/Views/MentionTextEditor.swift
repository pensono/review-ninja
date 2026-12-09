import AppKit
import ReviewCore
import SwiftUI

/// Multi-line comment editor with caret-anchored `@mention` typeahead.
struct MentionTextEditor: View {
    @Binding var text: String
    let model: PullModel
    let placeholder: String
    var height: CGFloat = 84
    var disabled: Bool = false
    var autoFocus: Bool = false
    var showFocusRing: Bool = true
    var onCancel: (() -> Void)? = nil
    var onFocusChange: ((Bool) -> Void)? = nil

    @State private var focused = false

    var body: some View {
        MentionTextViewRepresentable(
            text: $text,
            candidates: model.mentionCandidates,
            isLoading: model.isLoadingMentionCandidates,
            owner: model.ref.owner,
            disabled: disabled,
            autoFocus: autoFocus,
            onRequestCandidates: { model.ensureMentionCandidatesLoaded() },
            onCancel: onCancel,
            onFocusChange: { isFocused in
                focused = isFocused
                onFocusChange?(isFocused)
            }
        )
        .frame(height: height)
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
        .overlay(alignment: .topLeading) {
            if text.isEmpty {
                Text(placeholder)
                    .font(.system(size: 13))
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .allowsHitTesting(false)
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(showFocusRing && focused ? Color.accentColor : Color(nsColor: .separatorColor))
        }
        .opacity(disabled ? 0.6 : 1)
    }
}

private struct MentionTextViewRepresentable: NSViewRepresentable {
    @Binding var text: String
    let candidates: [MentionCandidate]
    let isLoading: Bool
    let owner: String
    let disabled: Bool
    let autoFocus: Bool
    let onRequestCandidates: () -> Void
    let onCancel: (() -> Void)?
    let onFocusChange: (Bool) -> Void

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder

        let textView = MentionNSTextView()
        textView.delegate = context.coordinator
        textView.coordinator = context.coordinator
        textView.font = .systemFont(ofSize: 13)
        textView.textColor = .labelColor
        textView.insertionPointColor = .labelColor
        textView.drawsBackground = false
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isEditable = !disabled
        textView.isSelectable = !disabled
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainerInset = NSSize(width: 4, height: 6)
        textView.textContainer?.lineFragmentPadding = 4
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        textView.string = text

        scroll.documentView = textView
        context.coordinator.textView = textView

        if autoFocus {
            DispatchQueue.main.async { [weak textView] in
                guard let textView, let window = textView.window, textView.isEditable else { return }
                window.makeFirstResponder(textView)
            }
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        guard let textView = scroll.documentView as? MentionNSTextView else { return }
        textView.isEditable = !disabled
        textView.isSelectable = !disabled
        if disabled {
            coordinator.hideSuggestions()
        }
        if !textView.hasMarkedText(), textView.string != text {
            textView.string = text
            let end = (text as NSString).length
            textView.setSelectedRange(NSRange(location: end, length: 0))
            coordinator.dismissedStart = nil
            coordinator.hideSuggestions()
        } else if coordinator.hasActiveMention {
            // Refresh open suggestions when loading state or async candidates change.
            coordinator.updateSuggestions()
        }
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        coordinator.hideSuggestions()
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: MentionTextViewRepresentable
        weak var textView: MentionNSTextView?

        private var panel: MentionSuggestionPanel?
        private var host: MentionFirstMouseHostingView<MentionSuggestionList>?
        private var activeRange: MentionRange?
        private var matches: [MentionCandidate] = []
        private var highlight = 0
        var dismissedStart: Int?

        var hasActiveMention: Bool {
            activeRange != nil
        }

        var isShowingSuggestions: Bool {
            panel?.isVisible == true && (!matches.isEmpty || parent.isLoading)
        }

        init(parent: MentionTextViewRepresentable) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let textView else { return }
            let value = textView.string
            if parent.text != value {
                parent.text = value
            }
            updateSuggestions()
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            updateSuggestions()
        }

        func textDidBeginEditing(_ notification: Notification) {
            parent.onFocusChange(true)
        }

        func textDidEndEditing(_ notification: Notification) {
            parent.onFocusChange(false)
            hideSuggestions()
        }

        func handleFocusChanged(_ focused: Bool) {
            parent.onFocusChange(focused)
            if !focused {
                hideSuggestions()
            }
        }

        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if isShowingSuggestions {
                switch commandSelector {
                case #selector(NSResponder.moveUp(_:)) where !matches.isEmpty:
                    moveHighlight(by: -1)
                    return true
                case #selector(NSResponder.moveDown(_:)) where !matches.isEmpty:
                    moveHighlight(by: 1)
                    return true
                case #selector(NSResponder.insertTab(_:)) where !matches.isEmpty,
                     #selector(NSResponder.insertNewline(_:)) where !matches.isEmpty:
                    if matches.indices.contains(highlight) {
                        accept(matches[highlight])
                        return true
                    }
                case #selector(NSResponder.cancelOperation(_:)):
                    dismissedStart = activeRange?.start
                    hideSuggestions()
                    return true
                default:
                    break
                }
            } else if commandSelector == #selector(NSResponder.cancelOperation(_:)),
                      let onCancel = parent.onCancel
            {
                onCancel()
                return true
            }
            return false
        }

        func updateSuggestions() {
            guard let textView, !parent.disabled, !textView.hasMarkedText() else {
                hideSuggestions()
                return
            }
            // Only show while this text view is the active first responder.
            guard textView.window?.firstResponder === textView else {
                hideSuggestions()
                return
            }
            let selection = textView.selectedRange()
            guard selection.length == 0 else {
                dismissedStart = nil
                hideSuggestions()
                return
            }
            guard let range = activeMention(in: textView.string, cursor: selection.location) else {
                dismissedStart = nil
                hideSuggestions()
                return
            }
            if dismissedStart == range.start {
                hideSuggestions()
                return
            }
            dismissedStart = nil
            parent.onRequestCandidates()

            let previousQuery = activeRange?.query
            activeRange = range
            let ranked = rankMentionCandidates(
                parent.candidates, query: range.query, owner: parent.owner, limit: 8)
            matches = ranked
            if ranked.isEmpty && !parent.isLoading {
                hidePanelOnly()
                return
            }
            if previousQuery != range.query {
                highlight = 0
            } else if highlight >= ranked.count {
                highlight = 0
            }
            showPanel(at: range.start)
        }

        private func moveHighlight(by delta: Int) {
            guard !matches.isEmpty else { return }
            highlight = (highlight + delta + matches.count) % matches.count
            if let start = activeRange?.start {
                showPanel(at: start)
            }
        }

        private func accept(_ candidate: MentionCandidate) {
            guard let textView, let range = activeRange else { return }
            let handle = candidate.handle(owner: parent.owner)
            let original = textView.string
            let result = applyingMention(range, handle: handle, in: original)
            let replaceRange = NSRange(location: range.start, length: range.end - range.start)
            let ns = original as NSString
            let hasTrailingSpace: Bool = {
                guard range.end < ns.length else { return false }
                let next = ns.character(at: range.end)
                return next == 0x20 || next == 0x09 || next == 0x0A || next == 0x0D
            }()
            let replacement = hasTrailingSpace ? "@\(handle)" : "@\(handle) "
            // Use shouldChangeText + replaceCharacters so native Cmd+Z undo restores the typed query.
            if textView.shouldChangeText(in: replaceRange, replacementString: replacement) {
                textView.textStorage?.replaceCharacters(in: replaceRange, with: replacement)
                textView.didChangeText()
            } else {
                textView.string = result.text
                parent.text = result.text
            }
            let clamped = min(result.cursor, (textView.string as NSString).length)
            textView.setSelectedRange(NSRange(location: clamped, length: 0))
            hideSuggestions()
        }

        private func showPanel(at mentionStart: Int) {
            guard let textView, let window = textView.window else { return }
            let panelWidth: CGFloat = 264
            let list = MentionSuggestionList(
                candidates: matches,
                isLoading: parent.isLoading,
                owner: parent.owner,
                highlight: highlight,
                width: panelWidth,
                onHover: { [weak self] index in
                    guard let self, self.highlight != index else { return }
                    self.highlight = index
                    if let start = self.activeRange?.start {
                        self.showPanel(at: start)
                    }
                },
                onPick: { [weak self] candidate in
                    self?.accept(candidate)
                }
            )
            let host = self.host ?? MentionFirstMouseHostingView(rootView: list)
            host.rootView = list
            let panel = self.panel ?? MentionSuggestionPanel(content: host)
            self.host = host
            self.panel = panel

            let height = host.fittingSize.height
            let textLen = (textView.string as NSString).length
            let anchorLoc = min(max(mentionStart, 0), textLen)
            let anchorLen = anchorLoc < textLen ? 1 : 0
            var caretScreen = textView.firstRect(
                forCharacterRange: NSRange(location: anchorLoc, length: anchorLen),
                actualRange: nil
            )
            if caretScreen == .zero {
                let fallback = window.convertToScreen(textView.convert(textView.bounds, to: nil))
                caretScreen = NSRect(x: fallback.minX + 6, y: fallback.maxY - 22, width: 1, height: 18)
            }

            let visible = (window.screen ?? NSScreen.main)?.visibleFrame
            var x = caretScreen.minX
            var y = caretScreen.minY - 4 - height
            if let visible {
                if y < visible.minY + 8 {
                    let aboveY = caretScreen.maxY + 4
                    if aboveY + height <= visible.maxY - 8 {
                        y = aboveY
                    } else {
                        y = max(visible.minY + 8, visible.maxY - height - 8)
                    }
                }
                x = min(max(x, visible.minX + 8), visible.maxX - panelWidth - 8)
            }

            panel.setFrame(NSRect(x: x, y: y, width: panelWidth, height: height), display: true)
            if panel.parent !== window {
                panel.parent?.removeChildWindow(panel)
                window.addChildWindow(panel, ordered: .above)
            }
            panel.orderFront(nil)
        }

        private func hidePanelOnly() {
            guard let panel, panel.isVisible else { return }
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
        }

        func hideSuggestions() {
            activeRange = nil
            matches = []
            highlight = 0
            hidePanelOnly()
        }
    }
}

private final class MentionNSTextView: NSTextView {
    weak var coordinator: MentionTextViewRepresentable.Coordinator?

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became {
            coordinator?.handleFocusChanged(true)
            coordinator?.updateSuggestions()
        }
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            coordinator?.handleFocusChanged(false)
        }
        return resigned
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // Dismiss open mention suggestions before Cmd+Return submits the comment.
        if event.modifierFlags.contains(.command), event.keyCode == 36 || event.keyCode == 76 {
            coordinator?.hideSuggestions()
        }
        return super.performKeyEquivalent(with: event)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            coordinator?.hideSuggestions()
        }
        super.viewWillMove(toWindow: newWindow)
    }
}

/// Never key, so typing stays in the comment editor while mention suggestions show.
private final class MentionSuggestionPanel: NSPanel {
    init(content: NSView) {
        super.init(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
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

/// Accepts the first click to pick a suggestion even though its panel is never key.
private final class MentionFirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct MentionSuggestionList: View {
    let candidates: [MentionCandidate]
    let isLoading: Bool
    let owner: String
    let highlight: Int
    let width: CGFloat
    let onHover: (Int) -> Void
    let onPick: (MentionCandidate) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(Array(candidates.enumerated()), id: \.element.id) { index, candidate in
                let active = index == highlight
                let handle = candidate.handle(owner: owner)
                Button {
                    onPick(candidate)
                } label: {
                    HStack(spacing: 8) {
                        if candidate.isTeam && candidate.avatarURL == nil {
                            Circle()
                                .fill(Color.primary.opacity(0.08))
                                .frame(width: 18, height: 18)
                                .overlay {
                                    Image(systemName: "person.2.fill")
                                        .font(.system(size: 9))
                                        .foregroundStyle(.secondary)
                                }
                        } else {
                            Avatar(
                                actor: Actor(login: candidate.login, avatarURL: candidate.avatarURL),
                                size: 18
                            )
                        }
                        HStack(spacing: 5) {
                            Text(handle)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(active ? .white : .primary)
                                .lineLimit(1)
                            if let name = candidate.name, !name.isEmpty, name != candidate.login {
                                Text(name)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(active ? Color.white.opacity(0.8) : .secondary)
                                    .lineLimit(1)
                            }
                        }
                        .truncationMode(.tail)
                        Spacer(minLength: 0)
                        if candidate.isTeam {
                            Text("Team")
                                .font(.system(size: 10.5))
                                .foregroundStyle(active ? Color.white.opacity(0.75) : .secondary)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        active ? Color.accentColor : Color.clear,
                        in: RoundedRectangle(cornerRadius: 5)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    if hovering { onHover(index) }
                }
            }
            if isLoading {
                if !candidates.isEmpty {
                    Divider()
                        .padding(.vertical, 2)
                }
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.mini)
                    Text(candidates.isEmpty ? "Loading people…" : "Loading more…")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
            }
        }
        .padding(4)
        .frame(width: width)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(Color(nsColor: .separatorColor))
        }
    }
}
