import Foundation

/// What a file is for, judged from its path alone.
public enum FileKind: Sendable {
    case test, source, style, docs, config, asset, other
}

private let testDirectories: Set<String> = [
    "__tests__", "__mocks__", "__snapshots__", "test", "tests", "spec", "specs", "e2e", "testdata", "fixtures",
]
private let configNames: Set<String> = ["dockerfile", "makefile", "procfile", "gemfile", "podfile", "brewfile", "justfile"]
private let docsNames: Set<String> = ["readme", "license", "licence", "changelog", "contributing", "authors", "notice"]

private let kindByExtension: [String: FileKind] = {
    let groups: [(FileKind, [String])] = [
        (.config, ["json", "jsonc", "json5", "yaml", "yml", "toml", "ini", "cfg", "conf", "lock", "env", "plist", "xcconfig"]),
        (.docs, ["md", "mdx", "markdown", "txt", "rst", "adoc"]),
        (.style, ["css", "scss", "sass", "less", "styl", "pcss"]),
        (
            .asset,
            ["png", "jpg", "jpeg", "gif", "svg", "webp", "ico", "avif", "bmp"]
                + ["woff", "woff2", "ttf", "otf", "eot"]
                + ["mp3", "mp4", "mov", "wav", "webm", "pdf", "zip", "csv", "tsv"]
        ),
        (
            .source,
            ["ts", "tsx", "mts", "cts", "js", "jsx", "mjs", "cjs", "vue", "svelte", "astro", "html", "htm"]
                + ["swift", "m", "mm", "c", "h", "cc", "cpp", "hpp", "cs", "java", "kt", "kts", "scala", "go", "rs", "zig"]
                + ["py", "rb", "php", "lua", "dart", "ex", "exs", "erl", "hs", "ml", "clj", "elm", "r", "jl"]
                + ["sh", "bash", "zsh", "fish", "sql", "graphql", "gql", "proto"]
        ),
    ]
    return Dictionary(groups.flatMap { kind, extensions in extensions.map { ($0, kind) } }, uniquingKeysWith: { $1 })
}()

public func fileKind(_ path: String) -> FileKind {
    let original = path.split(separator: "/").last.map(String.init) ?? path
    var parts = path.lowercased().split(separator: "/").map(String.init)
    let name = parts.popLast() ?? ""
    let dot = name.lastIndex(of: ".").flatMap { $0 > name.startIndex ? $0 : nil }
    let ext = dot.map { String(name[name.index(after: $0)...]) } ?? ""
    let stem = dot.map { String(name[..<$0]) } ?? name

    if parts.contains(where: testDirectories.contains)
        || name.contains(/\.(test|spec|e2e)\./)
        || name.contains(/_test\.\w+$/)
        || name.contains(/^test_.+\.py$/)
        // XCTest's convention, where case keeps "latest.swift" out.
        || original.contains(/Tests?\.swift$/)
        || ext == "snap"
    {
        return .test
    }
    if name.hasPrefix(".") || configNames.contains(name) || name.contains(/\.config\.\w+$/) { return .config }
    if docsNames.contains(stem) { return .docs }
    return kindByExtension[ext] ?? .other
}
