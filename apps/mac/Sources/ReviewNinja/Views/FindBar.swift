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

/// A text field for a search, with its match-case, whole-word, and regular-expression switches.
struct QueryField: View {
    @Binding var query: SearchQuery
    let prompt: String
    var invalid = false
    var focused: FocusState<Bool>.Binding
    var onSubmit: () -> Void = {}

    var body: some View {
        HStack(spacing: 2) {
            TextField(prompt, text: $query.text)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .focused(focused)
                .onSubmit(onSubmit)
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
    @FocusState private var focused: Bool

    var body: some View {
        let highlights = model.findHighlights()
        HStack(spacing: 6) {
            QueryField(
                query: Binding(get: { model.find?.query ?? SearchQuery() }, set: { model.setFindQuery($0) }),
                prompt: "Find", invalid: highlights?.error != nil, focused: $focused
            ) {
                model.stepFind(NSEvent.modifierFlags.contains(.shift) ? -1 : 1)
            }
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
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: .separatorColor)) }
        .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
        .onExitCommand { model.closeFind() }
        .onAppear { if model.takeFindFocus() { focused = true } }
        .onChange(of: model.findFocus) { if model.takeFindFocus() { focused = true } }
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
