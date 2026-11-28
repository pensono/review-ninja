import Foundation

/// The kinds of code a syntax theme colors. Anything else is drawn in the text color.
public enum SyntaxKind: String, CaseIterable, Codable, CodingKeyRepresentable, Sendable {
    case comment, keyword, string, number, function, type, variable, tag, attribute

    public var title: String {
        switch self {
        case .comment: "Comments"
        case .keyword: "Keywords"
        case .string: "Strings"
        case .number: "Numbers and constants"
        case .function: "Functions"
        case .type: "Types"
        case .variable: "Variables and properties"
        case .tag: "Tags"
        case .attribute: "Attributes"
        }
    }
}

/// Colors for code, as `#rrggbb` by kind.
public struct SyntaxTheme: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    /// Whether it is made for a dark background.
    public var dark: Bool
    public var colors: [SyntaxKind: String]

    public init(id: String, name: String, dark: Bool, colors: [SyntaxKind: String]) {
        self.id = id
        self.name = name
        self.dark = dark
        self.colors = colors
    }
}

public enum SyntaxThemeError: LocalizedError, Equatable {
    case unreadable
    case noColors

    public var errorDescription: String? {
        switch self {
        case .unreadable:
            "The file is not a theme this app can read. Use a VS Code theme (.json), a TextMate theme (.tmTheme), "
                + "or an Xcode theme (.xccolortheme)."
        case .noColors:
            "The theme has no colors for code. If it builds on another theme, import that theme instead."
        }
    }
}

extension SyntaxTheme {
    public static let defaultLight = "xcode-light"
    public static let defaultDark = "xcode-dark"

    private static func preset(_ id: String, _ name: String, dark: Bool, _ colors: [String]) -> SyntaxTheme {
        SyntaxTheme(
            id: id, name: name, dark: dark,
            colors: Dictionary(uniqueKeysWithValues: zip(SyntaxKind.allCases, colors).filter { !$0.1.isEmpty }))
    }

    /// Colors in the order of `SyntaxKind.allCases`; an empty one leaves that kind in the text color.
    public static let presets: [SyntaxTheme] = [
        preset("xcode-light", "Xcode Light", dark: false, [
            "#5d6c79", "#9b2393", "#c41a16", "#1c00cf", "#326d74", "#3900a0", "#6c36a9", "#9b2393", "#815f03",
        ]),
        preset("xcode-dark", "Xcode Dark", dark: true, [
            "#6c7986", "#fc5fa3", "#fc6a5d", "#d0bf69", "#67b7a4", "#d0a8ff", "#a167e6", "#fc5fa3", "#bf8555",
        ]),
        preset("github-light", "GitHub Light", dark: false, [
            "#59636e", "#cf222e", "#0a3069", "#0550ae", "#8250df", "#953800", "#953800", "#116329", "#0550ae",
        ]),
        preset("github-dark", "GitHub Dark", dark: true, [
            "#8b949e", "#ff7b72", "#a5d6ff", "#79c0ff", "#d2a8ff", "#ffa657", "#ffa657", "#7ee787", "#79c0ff",
        ]),
        // VS Code's Light Modern and Dark Modern color code as Light+ and Dark+ do.
        preset("vscode-light", "VS Code Light", dark: false, [
            "#008000", "#0000ff", "#a31515", "#098658", "#795e26", "#267f99", "#001080", "#800000", "#e50000",
        ]),
        preset("vscode-dark", "VS Code Dark", dark: true, [
            "#6a9955", "#569cd6", "#ce9178", "#b5cea8", "#dcdcaa", "#4ec9b0", "#9cdcfe", "#569cd6", "#9cdcfe",
        ]),
        preset("cursor-light", "Cursor Light", dark: false, [
            "#777777", "#8e1921", "#7547d0", "#881551", "#c14c00", "#054991", "#054991", "#00723e", "#3d2270",
        ]),
        preset("cursor-dark", "Cursor Dark", dark: true, [
            "#9d9d9d", "#ff9690", "#ad90ff", "#ffaccb", "#ff8750", "#accfff", "#accfff", "#73d697", "#ded6ff",
        ]),
        // Cursor's original dark colors, which Cursor Dark High Contrast keeps.
        preset("cursor-classic", "Cursor Classic", dark: true, [
            "#b4b4b4", "#83d6c5", "#e394dc", "#ebc88d", "#efb080", "#87c3ff", "#aa9bf5", "#87c3ff", "#aaa0fa",
        ]),
        preset("solarized-light", "Solarized Light", dark: false, [
            "#93a1a1", "#859900", "#2aa198", "#d33682", "#268bd2", "#b58900", "#cb4b16", "#268bd2", "#b58900",
        ]),
        preset("solarized-dark", "Solarized Dark", dark: true, [
            "#586e75", "#859900", "#2aa198", "#d33682", "#268bd2", "#b58900", "#cb4b16", "#268bd2", "#b58900",
        ]),
        preset("one-light", "One Light", dark: false, [
            "#a0a1a7", "#a626a4", "#50a14f", "#986801", "#4078f2", "#c18401", "#e45649", "#e45649", "#986801",
        ]),
        preset("one-dark", "One Dark", dark: true, [
            "#7f848e", "#c678dd", "#98c379", "#d19a66", "#61afef", "#e5c07b", "#e06c75", "#e06c75", "#d19a66",
        ]),
        preset("dracula", "Dracula", dark: true, [
            "#6272a4", "#ff79c6", "#f1fa8c", "#bd93f9", "#50fa7b", "#8be9fd", "#ffb86c", "#ff79c6", "#50fa7b",
        ]),
        preset("monokai", "Monokai", dark: true, [
            "#88846f", "#f92672", "#e6db74", "#ae81ff", "#a6e22e", "#66d9ef", "#fd971f", "#f92672", "#a6e22e",
        ]),
        preset("nord", "Nord", dark: true, [
            "#616e88", "#81a1c1", "#a3be8c", "#b48ead", "#88c0d0", "#8fbcbb", "", "#81a1c1", "#8fbcbb",
        ]),
    ]

    // MARK: Importing

    /// Reads a VS Code theme (JSON, comments allowed), a TextMate theme (.tmTheme), or an Xcode theme
    /// (.xccolortheme). `fileName` names the theme when the file doesn't.
    public static func importing(_ data: Data, fileName: String) throws -> SyntaxTheme {
        let fallbackName = (fileName as NSString).deletingPathExtension
        let id = "imported-\(UUID().uuidString)"
        if let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            if let xcode = plist["DVTSourceTextSyntaxColors"] as? [String: String] {
                return try fromXcode(xcode, background: plist["DVTSourceTextBackground"] as? String, name: fallbackName,
                    id: id)
            }
            if let settings = plist["settings"] as? [[String: Any]] {
                return try fromTextMate(
                    rules: settings, name: plist["name"] as? String ?? fallbackName, type: nil, colors: [:], id: id)
            }
        }
        guard let text = String(data: data, encoding: .utf8),
            let json = try? JSONSerialization.jsonObject(with: Data(withoutJSONComments(text).utf8)) as? [String: Any]
        else { throw SyntaxThemeError.unreadable }
        let rules = (json["tokenColors"] ?? json["settings"]) as? [[String: Any]] ?? []
        return try fromTextMate(
            rules: rules, name: json["name"] as? String ?? fallbackName, type: json["type"] as? String,
            colors: json["colors"] as? [String: Any] ?? [:], id: id)
    }

    /// The scopes that stand for each kind, most telling first.
    private static let scopes: [SyntaxKind: [String]] = [
        .comment: ["comment"],
        .keyword: ["keyword.control", "keyword", "storage.type", "storage"],
        .string: ["string"],
        .number: ["constant.numeric", "constant.language", "constant"],
        .function: ["entity.name.function", "support.function"],
        .type: ["entity.name.type", "entity.name.class", "support.type", "support.class"],
        .variable: ["variable.other.property", "variable.parameter", "variable"],
        .tag: ["entity.name.tag"],
        .attribute: ["entity.other.attribute-name"],
    ]

    private static func fromTextMate(
        rules: [[String: Any]], name: String, type: String?, colors: [String: Any], id: String
    ) throws -> SyntaxTheme {
        var foreground = (colors["editor.foreground"] as? String).flatMap { hex($0) }
        var background = (colors["editor.background"] as? String).flatMap { hex($0) }
        var rulesByScope: [(scope: String, color: String)] = []
        for rule in rules {
            let settings = rule["settings"] as? [String: Any] ?? [:]
            let color = (settings["foreground"] as? String).flatMap { hex($0, keepAlpha: true) }
            let scopes: [String] =
                if let list = rule["scope"] as? [String] { list }
                else if let text = rule["scope"] as? String { text.components(separatedBy: ",") }
                else { [] }
            if scopes.isEmpty {
                // A rule without scopes holds the theme's own colors.
                foreground = foreground ?? (settings["foreground"] as? String).flatMap { hex($0) }
                background = background ?? (settings["background"] as? String).flatMap { hex($0) }
                continue
            }
            guard let color else { continue }
            for scope in scopes {
                let scope = scope.trimmingCharacters(in: .whitespaces)
                // Rules for scopes inside other scopes are too particular to stand for a whole kind.
                if !scope.isEmpty, !scope.contains(" ") { rulesByScope.append((scope, color)) }
            }
        }

        let dark =
            type.map { $0.lowercased().contains("dark") || $0.lowercased() == "hc-black" }
            ?? background.map(isDark) ?? foreground.map { !isDark($0) } ?? false
        let backdrop = background ?? (dark ? "#1e1e1e" : "#ffffff")

        var result: [SyntaxKind: String] = [:]
        for kind in SyntaxKind.allCases {
            for target in scopes[kind] ?? [] {
                // The rule naming the most of the scope wins, a later rule over an earlier one.
                let match = rulesByScope.enumerated()
                    .filter { target == $0.element.scope || target.hasPrefix($0.element.scope + ".") }
                    .max { ($0.element.scope.count, $0.offset) < ($1.element.scope.count, $1.offset) }
                if let color = match.map({ over($0.element.color, backdrop) }) {
                    if color != foreground { result[kind] = color }
                    break
                }
            }
        }
        guard !result.isEmpty else { throw SyntaxThemeError.noColors }
        return SyntaxTheme(id: id, name: name, dark: dark, colors: result)
    }

    private static let xcodeKeys: [SyntaxKind: [String]] = [
        .comment: ["xcode.syntax.comment"],
        .keyword: ["xcode.syntax.keyword"],
        .string: ["xcode.syntax.string"],
        .number: ["xcode.syntax.number"],
        .function: ["xcode.syntax.identifier.function", "xcode.syntax.identifier.function.system"],
        .type: ["xcode.syntax.identifier.type", "xcode.syntax.identifier.class", "xcode.syntax.identifier.type.system"],
        .variable: ["xcode.syntax.identifier.variable", "xcode.syntax.identifier.variable.system"],
        .tag: ["xcode.syntax.keyword"],
        .attribute: ["xcode.syntax.attribute"],
    ]

    private static func fromXcode(
        _ colors: [String: String], background: String?, name: String, id: String
    ) throws -> SyntaxTheme {
        let plain = colors["xcode.syntax.plain"].flatMap(xcodeHex)
        var result: [SyntaxKind: String] = [:]
        for kind in SyntaxKind.allCases {
            let color = xcodeKeys[kind]?.lazy.compactMap { colors[$0].flatMap(xcodeHex) }.first
            if let color, color != plain { result[kind] = color }
        }
        guard !result.isEmpty else { throw SyntaxThemeError.noColors }
        let dark = background.flatMap(xcodeHex).map(isDark) ?? plain.map { !isDark($0) } ?? false
        return SyntaxTheme(id: id, name: name, dark: dark, colors: result)
    }

    // MARK: Colors

    /// `#rgb`, `#rgba`, `#rrggbb` or `#rrggbbaa` as `#rrggbb`, or as `#rrggbbaa` if see-through and `keepAlpha`.
    static func hex(_ text: String, keepAlpha: Bool = false) -> String? {
        var digits = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard digits.hasPrefix("#") else { return nil }
        digits.removeFirst()
        guard digits.allSatisfy(\.isHexDigit) else { return nil }
        if digits.count == 3 || digits.count == 4 { digits = digits.map { "\($0)\($0)" }.joined() }
        guard digits.count == 6 || digits.count == 8 else { return nil }
        return "#" + (keepAlpha && !digits.hasSuffix("ff") ? digits : String(digits.prefix(6)))
    }

    /// A color from `hex` as it looks over an opaque `backdrop`.
    private static func over(_ color: String, _ backdrop: String) -> String {
        guard color.count == 9, let value = UInt32(color.dropFirst(), radix: 16), let base = rgb(backdrop) else {
            return color
        }
        let alpha = Double(value & 0xff) / 255
        let top = [value >> 24 & 0xff, value >> 16 & 0xff, value >> 8 & 0xff].map { Double($0) / 255 }
        let blended = zip(top, [base.red, base.green, base.blue]).map { $0 * alpha + $1 * (1 - alpha) }
        return "#" + blended.map { String(format: "%02x", Int(($0 * 255).rounded())) }.joined()
    }

    /// Xcode writes colors as red, green, blue and alpha from 0 to 1.
    static func xcodeHex(_ text: String) -> String? {
        let parts = text.split(separator: " ").compactMap { Double($0) }
        guard parts.count >= 3 else { return nil }
        return "#" + parts.prefix(3).map { String(format: "%02x", Int(($0 * 255).rounded()).clamped(0, 255)) }.joined()
    }

    public static func rgb(_ hex: String) -> (red: Double, green: Double, blue: Double)? {
        guard hex.count == 7, let value = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        return (Double(value >> 16 & 0xff) / 255, Double(value >> 8 & 0xff) / 255, Double(value & 0xff) / 255)
    }

    private static func isDark(_ hex: String) -> Bool {
        guard let (red, green, blue) = rgb(hex) else { return false }
        return 0.2126 * red + 0.7152 * green + 0.0722 * blue < 0.5
    }

    /// JSON with the comments and trailing commas VS Code allows in theme files removed.
    static func withoutJSONComments(_ text: String) -> String {
        let uncommented = outsideStrings(text) { character, rest in
            if character == "/", rest.first == "/" {
                while let next = rest.first, next != "\n" { rest.removeFirst() }
                return ""
            }
            if character == "/", rest.first == "*" {
                rest.removeFirst()
                while let next = rest.popFirst() {
                    if next == "*", rest.first == "/" {
                        rest.removeFirst()
                        break
                    }
                }
                return ""
            }
            return String(character)
        }
        return outsideStrings(uncommented) { character, rest in
            guard character == "," else { return String(character) }
            let next = rest.first { !$0.isWhitespace }
            return next == "}" || next == "]" ? "" : ","
        }
    }

    /// Copies JSON text, replacing each character outside strings with what `replace` returns for it. `replace` may
    /// consume characters after it.
    private static func outsideStrings(
        _ text: String, _ replace: (Character, inout ArraySlice<Character>) -> String
    ) -> String {
        var output = ""
        var characters = Array(text)[...]
        var inString = false
        while let character = characters.popFirst() {
            if inString {
                output.append(character)
                if character == "\\", let escaped = characters.popFirst() {
                    output.append(escaped)
                } else if character == "\"" {
                    inString = false
                }
            } else if character == "\"" {
                inString = true
                output.append(character)
            } else {
                output += replace(character, &characters)
            }
        }
        return output
    }
}

extension Comparable {
    fileprivate func clamped(_ lower: Self, _ upper: Self) -> Self { min(max(self, lower), upper) }
}
