import ReviewCore
import SwiftUI
import UniformTypeIdentifiers

/// The choice of syntax themes for light and dark mode, with a preview of each and the themes the viewer imported.
struct SyntaxSettings: View {
    let app: AppModel

    var body: some View {
        Section {
            picker("Light mode", dark: false)
            picker("Dark mode", dark: true)
            HStack(spacing: 8) {
                SyntaxPreview(theme: app.syntaxTheme(dark: false)).environment(\.colorScheme, .light)
                SyntaxPreview(theme: app.syntaxTheme(dark: true)).environment(\.colorScheme, .dark)
            }
            ForEach(app.importedSyntaxThemes) { theme in
                LabeledContent(theme.name) {
                    Button("Remove") { app.removeSyntaxTheme(theme.id) }
                }
            }
            Button("Import Theme…", action: importTheme)
        } header: {
            Text("Syntax Colors")
        } footer: {
            Text("Import a VS Code theme (.json), a TextMate theme (.tmTheme), or an Xcode theme (.xccolortheme).")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    /// Asks for a theme file and imports it, saying why if it can't.
    private func importTheme() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = Self.themeTypes
        panel.message = "Choose a VS Code, TextMate, or Xcode theme."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try app.importSyntaxTheme(try Data(contentsOf: url), fileName: url.lastPathComponent)
        } catch {
            let alert = NSAlert()
            alert.messageText = "Could not import the theme"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    private static let themeTypes: [UTType] =
        [.json] + ["tmTheme", "xccolortheme"].compactMap { UTType(filenameExtension: $0) } + [.propertyList]

    private func picker(_ label: String, dark: Bool) -> some View {
        let selection = Binding(get: { app.syntaxTheme(dark: dark).id }, set: { app.setSyntaxTheme($0, dark: dark) })
        return Picker(label, selection: selection) {
            // Themes made for the mode come first.
            ForEach([dark, !dark], id: \.self) { group in
                Section(group ? "Dark" : "Light") {
                    ForEach(app.syntaxThemes.filter { $0.dark == group }) { Text($0.name).tag($0.id) }
                }
            }
        }
    }
}

/// A few lines of code in a theme's colors, on the diff's background.
private struct SyntaxPreview: View {
    let theme: SyntaxTheme

    private static let lines: [[(String, SyntaxKind?)]] = [
        [("// Says hello", .comment)],
        [("func", .keyword), (" ", nil), ("greet", .function), ("(", nil), ("name", .variable), (": ", nil),
         ("String", .type), (") {", nil)],
        [("    let", .keyword), (" count = ", nil), ("42", .number)],
        [("    print", .function), ("(", nil), ("\"Hello\"", .string), (")", nil)],
        [("}", nil)],
    ]

    var body: some View {
        let colors = SyntaxColors(theme)
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Self.lines.indices, id: \.self) { index in
                Self.lines[index].reduce(Text("")) { text, part in
                    let color = part.1.flatMap { colors.color(.syntax($0)) }.map(Color.init(nsColor:)) ?? .primary
                    return text + Text(part.0).foregroundColor(color)
                }
            }
        }
        .font(.system(size: 11, design: .monospaced))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(Color(nsColor: Theme.background), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
        .accessibilityLabel("Preview of \(theme.name)")
    }
}
