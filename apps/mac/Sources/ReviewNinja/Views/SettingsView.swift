import ReviewCore
import SwiftUI

struct SettingsView: View {
    let app: AppModel

    var body: some View {
        Form {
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
