import ReviewCore
import SwiftUI

struct SettingsView: View {
    let app: AppModel

    private func setPriority(_ change: (inout PriorityRules) -> Void) {
        var rules = app.priorityRules
        change(&rules)
        app.setPriorityRules(rules)
    }

    var body: some View {
        Form {
            Section {
                Toggle(
                    isOn: Binding(
                        get: { app.priorityRules.requestedByName },
                        set: { value in setPriority { $0.requestedByName = value } })
                ) {
                    Text("Asked for by name")
                    Text("Your review was requested directly, not through a team.")
                }
                RuleField(
                    "From these people", prompt: "alice, bob", value: app.priorityRules.people.joined(separator: ", ")
                ) { text in setPriority { $0.people = parsePeople(text) } }
                RuleField(
                    "In these repositories", prompt: "owner/repo, owner/other",
                    value: app.priorityRules.repos.joined(separator: ", ")
                ) { text in setPriority { $0.repos = parseRepos(text) } }
                RuleField(
                    "With these labels", prompt: "urgent, p0", value: app.priorityRules.labels.joined(separator: ", ")
                ) { text in setPriority { $0.labels = parseLabels(text) } }
                RuleField("Matching this search", prompt: "org:acme label:hotfix", value: app.priorityRules.query) {
                    text in setPriority { $0.query = text.trimmingCharacters(in: .whitespaces) }
                }
                .font(.system(.body, design: .monospaced))
            } header: {
                Text("High Priority")
            } footer: {
                Text(
                    "Pull requests matching any of these are listed under High Priority, at the top of the sidebar. "
                        + "People and repositories count every open pull request, drafts included; labels count "
                        + "those waiting for your review; the search can be any GitHub search, limited to open pull "
                        + "requests."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Section {
                Picker(
                    "Context lines",
                    selection: Binding(get: { app.searchContext }, set: { app.setSearchContext($0) })
                ) {
                    ForEach(0...maxSearchContext, id: \.self) { Text(String($0)).tag($0) }
                }
            } header: {
                Text("Search")
            } footer: {
                Text("Lines shown above and below each match when searching the repository.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Diff") {
                Picker("Layout", selection: Binding(get: { app.viewMode }, set: { app.setViewMode($0) })) {
                    Text("Unified").tag(ViewMode.unified)
                    Text("Split").tag(ViewMode.split)
                }
                Toggle(
                    "Collapse unchanged lines",
                    isOn: Binding(get: { app.collapseUnchanged }, set: { app.setCollapseUnchanged($0) }))
            }
        }
        .formStyle(.grouped)
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// A text field that applies its value on Return or when left, rather than on every keystroke.
private struct RuleField: View {
    let label: String
    let prompt: String
    let value: String
    let onCommit: (String) -> Void
    @State private var text: String
    @FocusState private var focused: Bool

    init(_ label: String, prompt: String, value: String, onCommit: @escaping (String) -> Void) {
        self.label = label
        self.prompt = prompt
        self.value = value
        self.onCommit = onCommit
        _text = State(initialValue: value)
    }

    var body: some View {
        TextField(label, text: $text, prompt: Text(prompt))
            .focused($focused)
            .onSubmit(commit)
            .onChange(of: focused) { if !focused { commit() } }
            // Shows the saved value once parsed, such as without entries that were not valid.
            .onChange(of: value) { text = value }
    }

    private func commit() {
        if text != value { onCommit(text) }
    }
}
