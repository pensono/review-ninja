import Foundation
import Testing

@testable import ReviewCore

@Suite struct SyntaxThemeTests {
    @Test func presetsHaveUniqueIDsAndIncludeTheDefaults() {
        let ids = SyntaxTheme.presets.map(\.id)
        #expect(Set(ids).count == ids.count)
        #expect(ids.contains(SyntaxTheme.defaultLight))
        #expect(ids.contains(SyntaxTheme.defaultDark))
        for theme in SyntaxTheme.presets {
            #expect(theme.colors.values.allSatisfy { SyntaxTheme.hex($0) == $0 }, "\(theme.name)")
        }
    }

    @Test func readsAVSCodeThemeWithCommentsAndTrailingCommas() throws {
        let json = """
            {
              // A comment
              "name": "Night", "type": "dark",
              "colors": { "editor.foreground": "#CCCCCC", "editor.background": "#101010", },
              "tokenColors": [
                { "scope": "comment", "settings": { "foreground": "#6A9955" } },
                { "scope": ["keyword", "storage.type"], "settings": { "foreground": "#569CD6" } },
                { "scope": "keyword.control", "settings": { "foreground": "#C586C0" } }, /* the last word */
                { "scope": "string, string.quoted", "settings": { "foreground": "#CE9178", }, },
                { "scope": "meta.block variable", "settings": { "foreground": "#FF0000" } },
                { "scope": "variable", "settings": { "foreground": "#ccc" } },
              ],
            }
            """
        let theme = try SyntaxTheme.importing(Data(json.utf8), fileName: "night.json")
        #expect(theme.name == "Night")
        #expect(theme.dark)
        #expect(theme.colors[.comment] == "#6a9955")
        // The more particular scope wins for keywords.
        #expect(theme.colors[.keyword] == "#c586c0")
        #expect(theme.colors[.string] == "#ce9178")
        // The same as the text color, so left uncolored; the nested rule is ignored.
        #expect(theme.colors[.variable] == nil)
        #expect(theme.id.hasPrefix("imported-"))
    }

    @Test func showsSeeThroughColorsAsTheyLookOverTheBackground() throws {
        let json = """
            {
              "type": "dark", "colors": { "editor.foreground": "#F5F5F5", "editor.background": "#191919" },
              "tokenColors": [{ "scope": "comment", "settings": { "foreground": "#F5F5F599" } }]
            }
            """
        #expect(try SyntaxTheme.importing(Data(json.utf8), fileName: "cursor.json").colors == [.comment: "#9d9d9d"])
    }

    @Test func readsATextMateTheme() throws {
        let plist = """
            <?xml version="1.0" encoding="UTF-8"?>
            <plist version="1.0"><dict>
              <key>name</key><string>Paper</string>
              <key>settings</key><array>
                <dict><key>settings</key><dict>
                  <key>background</key><string>#FFFFFF</string><key>foreground</key><string>#333333</string>
                </dict></dict>
                <dict><key>scope</key><string>entity.name.function, support.function</string>
                  <key>settings</key><dict><key>foreground</key><string>#4078F2</string></dict></dict>
                <dict><key>scope</key><string>constant</string>
                  <key>settings</key><dict><key>foreground</key><string>#986801FF</string></dict></dict>
              </array>
            </dict></plist>
            """
        let theme = try SyntaxTheme.importing(Data(plist.utf8), fileName: "paper.tmTheme")
        #expect(theme.name == "Paper")
        #expect(!theme.dark)
        #expect(theme.colors[.function] == "#4078f2")
        #expect(theme.colors[.number] == "#986801")
    }

    @Test func readsAnXcodeTheme() throws {
        let plist = """
            <?xml version="1.0" encoding="UTF-8"?>
            <plist version="1.0"><dict>
              <key>DVTSourceTextBackground</key><string>0.1 0.1 0.12 1</string>
              <key>DVTSourceTextSyntaxColors</key><dict>
                <key>xcode.syntax.plain</key><string>1 1 1 0.85</string>
                <key>xcode.syntax.comment</key><string>0.423 0.475 0.525 1</string>
                <key>xcode.syntax.keyword</key><string>0.988 0.373 0.639 1</string>
                <key>xcode.syntax.identifier.function.system</key><string>0.631 0.404 0.902 1</string>
              </dict>
            </dict></plist>
            """
        let theme = try SyntaxTheme.importing(Data(plist.utf8), fileName: "Midnight.xccolortheme")
        #expect(theme.name == "Midnight")
        #expect(theme.dark)
        #expect(theme.colors[.comment] == "#6c7986")
        #expect(theme.colors[.keyword] == "#fc5fa3")
        #expect(theme.colors[.tag] == "#fc5fa3")
        #expect(theme.colors[.function] == "#a167e6")
    }

    @Test func refusesFilesThatAreNotThemes() {
        #expect(throws: SyntaxThemeError.unreadable) {
            try SyntaxTheme.importing(Data("not a theme".utf8), fileName: "notes.txt")
        }
        #expect(throws: SyntaxThemeError.noColors) {
            try SyntaxTheme.importing(Data(#"{"name": "Base", "include": "./other.json"}"#.utf8), fileName: "a.json")
        }
    }

    @Test func readsTheKindsOfCodeFromHighlightJSHTML() throws {
        let source = "class Foo { run() { this.go('a<b>&', `${y}!`) } } // end"
        let html = """
            <span class="hljs-keyword">class</span> <span class="hljs-title class_">Foo</span> { \
            <span class="hljs-title function_">run</span>() { <span class="hljs-variable language_">this</span>.\
            <span class="hljs-title function_">go</span>(<span class="hljs-string">&#x27;a&lt;b&gt;&amp;&#x27;</span>, \
            <span class="hljs-string">`<span class="hljs-subst">${y}</span>!`</span>) } } \
            <span class="hljs-comment">// end</span>
            """
        let runs = try #require(HighlightHTML.runs(in: html, length: (source as NSString).length))
        let words = runs.map { ((source as NSString).substring(with: $0.range), $0.kind) }
        #expect(words.map(\.0) == ["class", "Foo", "run", "this", "go", "'a<b>&'", "`", "!`", "// end"])
        #expect(words.map(\.1) == [
            .syntax(.keyword), .syntax(.type), .syntax(.function), .syntax(.keyword), .syntax(.function),
            .syntax(.string), .syntax(.string), .syntax(.string), .syntax(.comment),
        ])
        #expect(HighlightHTML.runs(in: html, length: 3) == nil)
    }

    @Test func savesAndLoadsWithKindsAsKeys() throws {
        let theme = SyntaxTheme.presets[0]
        let data = try JSONEncoder().encode(theme)
        #expect(String(decoding: data, as: UTF8.self).contains(#""comment":"#))
        #expect(try JSONDecoder().decode(SyntaxTheme.self, from: data) == theme)
    }
}
