import AppKit
import ReviewCore
import SwiftUI

/// A small switch beside a query, like the match-case button of a text editor.
private struct OptionToggle: View {
    let label: String
    let name: String
    @Binding var isOn: Bool

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            Text(label)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .frame(width: 22, height: 18)
                .foregroundStyle(isOn ? Color.white : Color.secondary)
                .background(isOn ? Color.accentColor : Color.clear, in: RoundedRectangle(cornerRadius: 4))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(name)
        .accessibilityLabel(name)
        .accessibilityValue(isOn ? "on" : "off")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Native single-line text field that reliably takes first responder (and selects its text)
/// as soon as it enters the window or whenever `focusRequest` increments.
private struct QueryTextField: NSViewRepresentable {
    @Binding var text: String
    let prompt: String
    let accessibilityLabel: String
    let focusRequest: Int
    var onSubmit: () -> Void = {}
    var onCancel: (() -> Void)? = nil
    var onDownArrow: (() -> Bool)? = nil

    func makeNSView(context: Context) -> FocusTextField {
        let field = FocusTextField()
        field.delegate = context.coordinator
        field.placeholderString = prompt
        field.setAccessibilityLabel(accessibilityLabel)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 12)
        field.textColor = .labelColor
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingHead
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.stringValue = text
        field.onDidMoveToWindow = { [weak coordinator = context.coordinator, weak field] in
            guard let coordinator, let field else { return }
            coordinator.applyPendingFocusIfPossible(on: field)
        }
        if focusRequest > 0 {
            context.coordinator.requestFocus(focusRequest, on: field)
        }
        return field
    }

    func updateNSView(_ field: FocusTextField, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        field.placeholderString = prompt
        field.setAccessibilityLabel(accessibilityLabel)
        let composing = (field.currentEditor() as? NSTextView)?.hasMarkedText() == true
        if !composing, field.stringValue != text {
            field.stringValue = text
        }
        if focusRequest > 0, focusRequest != coordinator.appliedFocusRequest {
            coordinator.requestFocus(focusRequest, on: field)
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: QueryTextField
        var appliedFocusRequest = 0
        private var pendingFocusRequest: Int?

        init(parent: QueryTextField) {
            self.parent = parent
        }

        func requestFocus(_ request: Int, on field: NSTextField) {
            pendingFocusRequest = request
            applyPendingFocusIfPossible(on: field)
        }

        func applyPendingFocusIfPossible(on field: NSTextField) {
            guard let request = pendingFocusRequest, let window = field.window else { return }
            appliedFocusRequest = request
            pendingFocusRequest = nil
            if window.makeFirstResponder(field) {
                field.currentEditor()?.selectAll(nil)
            }
            // If AppKit rejected first responder mid-layout or SwiftUI cleared it right after mount,
            // finish focusing on the next turn without clobbering anything already typed.
            DispatchQueue.main.async { [weak self, weak field, weak window] in
                guard let self, let field, let window,
                    self.appliedFocusRequest == request,
                    field.window === window,
                    field.currentEditor() == nil
                else { return }
                if window.makeFirstResponder(field) {
                    field.currentEditor()?.selectAll(nil)
                }
            }
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            let value = field.stringValue
            if parent.text != value {
                parent.text = value
            }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                parent.onSubmit()
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                if let onCancel = parent.onCancel {
                    onCancel()
                    return true
                }
                return false
            case #selector(NSResponder.moveDown(_:)):
                return parent.onDownArrow?() ?? false
            default:
                return false
            }
        }
    }

    final class FocusTextField: NSTextField {
        var onDidMoveToWindow: (() -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                onDidMoveToWindow?()
            }
        }
    }
}

/// A text field for a search, with its match-case, whole-word, and regular-expression switches.
struct QueryField: View {
    @Binding var query: SearchQuery
    let prompt: String
    var accessibilityLabel: String? = nil
    var invalid = false
    var focusRequest: Int = 0
    var onSubmit: () -> Void = {}
    var onCancel: (() -> Void)? = nil
    var onDownArrow: (() -> Bool)? = nil

    var body: some View {
        HStack(spacing: 2) {
            QueryTextField(
                text: $query.text,
                prompt: prompt,
                accessibilityLabel: accessibilityLabel ?? prompt,
                focusRequest: focusRequest,
                onSubmit: onSubmit,
                onCancel: onCancel,
                onDownArrow: onDownArrow
            )
            OptionToggle(label: "Aa", name: "Match Case", isOn: $query.matchCase)
            OptionToggle(label: "ab", name: "Match Whole Word", isOn: $query.wholeWord)
            OptionToggle(label: ".*", name: "Use Regular Expression", isOn: $query.regex)
        }
        .padding(.leading, 7)
        .padding(.trailing, 3)
        .frame(height: 24)
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 5))
        .overlay {
            RoundedRectangle(cornerRadius: 5)
                .strokeBorder(invalid ? Color.diffDel : Color(nsColor: .separatorColor))
        }
    }
}

/// Find within the open file, floating over the top of the code.
struct FindBar: View {
    let model: PullModel

    var body: some View {
        let highlights = model.findHighlights()
        HStack(spacing: 6) {
            QueryField(
                query: Binding(get: { model.find?.query ?? SearchQuery() }, set: { model.setFindQuery($0) }),
                prompt: "Find",
                accessibilityLabel: "Find in file",
                invalid: highlights?.error != nil,
                focusRequest: model.findFocus,
                onSubmit: {
                    model.stepFind(NSEvent.modifierFlags.contains(.shift) ? -1 : 1)
                },
                onCancel: {
                    model.closeFind()
                }
            )
            .frame(width: 260)
            Text(status(highlights))
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(highlights?.error != nil || highlights?.matches.isEmpty == true ? Color.diffDel : .secondary)
                .frame(minWidth: 70, alignment: .leading)
                .lineLimit(1)
            Button {
                model.stepFind(-1)
            } label: {
                Image(systemName: "chevron.up")
            }
            .help("Previous Match (⇧⌘G)")
            .accessibilityLabel("Previous Match")
            Button {
                model.stepFind(1)
            } label: {
                Image(systemName: "chevron.down")
            }
            .help("Next Match (⌘G)")
            .accessibilityLabel("Next Match")
            Button {
                model.closeFind()
            } label: {
                Image(systemName: "xmark")
            }
            .help("Close (Esc)")
            .accessibilityLabel("Close Find")
        }
        .buttonStyle(.borderless)
        .disabled(model.find == nil)
        .padding(6)
        .floatingGlass(cornerRadius: 10, shadowRadius: 6)
        .onExitCommand { model.closeFind() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Find in File")
    }

    private func status(_ highlights: FindHighlights?) -> String {
        guard let highlights, let query = model.find?.query, !query.text.isEmpty else { return "" }
        if highlights.error != nil { return "Invalid pattern" }
        guard let current = highlights.current, let index = highlights.matches.firstIndex(of: current) else {
            return "No results"
        }
        return "\(index + 1) of \(highlights.matches.count)"
    }
}
