import Foundation
import Testing

@testable import ReviewCore

@Suite
struct LocalSearchTests {
    private func makeRepo() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("review-ninja-search-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try git(root, "init", "-b", "main")
        try git(root, "config", "user.name", "Test")
        try git(root, "config", "user.email", "test@example.com")
        return root
    }

    private func git(_ root: URL, _ args: String...) throws {
        _ = try Checkout.run(root.path, args)
    }

    private func write(_ root: URL, _ path: String, _ content: String) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: url)
    }

    @Test func searchesTrackedAndUntrackedRespectingGitignoreAndFlags() throws {
        let root = try makeRepo()
        defer { try? FileManager.default.removeItem(at: root) }

        try write(root, ".gitignore", "ignored/\n*.log\n")
        try write(root, "src/alpha.ts", "export function greet(name: string) {\n  const flag = '--flag';\n  return a.foo + name;\n}\n")
        try write(root, "ignored/secret.ts", "export function greet() {}\n")
        try write(root, "notes.log", "greet\n")
        try Data([0x00, 0x01, 0x67, 0x72, 0x65, 0x65, 0x74]).write(to: root.appendingPathComponent("bin.dat"))
        try git(root, "add", ".")
        try git(root, "commit", "-m", "initial")

        // Untracked non-ignored file should also be searched.
        try write(root, "src/beta.ts", "const greeting = greet('world');\n")

        let basic = try Checkout.search(in: root.path, query: SearchQuery(text: "greet"), context: 1)
        #expect(basic.files.map(\.path) == ["src/alpha.ts", "src/beta.ts"])
        #expect(basic.matchCount == 3)

        // Whole word matches `greet` but not `greeting`.
        let word = try Checkout.search(
            in: root.path, query: SearchQuery(text: "greet", wholeWord: true), context: 0)
        #expect(word.matchCount == 2)

        // Whole word with leading punctuation (`.foo`) still matches `a.foo`.
        let dotted = try Checkout.search(
            in: root.path, query: SearchQuery(text: ".foo", wholeWord: true), context: 0)
        #expect(dotted.files.map(\.path) == ["src/alpha.ts"])
        #expect(dotted.matchCount == 1)

        // Pattern starting with dashes does not get interpreted as a grep option.
        let dashes = try Checkout.search(in: root.path, query: SearchQuery(text: "--flag"), context: 0)
        #expect(dashes.files.map(\.path) == ["src/alpha.ts"])
        #expect(dashes.matchCount == 1)

        // Lookbehind regex exercises fallback if rg rejects lookarounds.
        let lookbehind = try Checkout.search(
            in: root.path, query: SearchQuery(text: "(?<=a\\.)foo", regex: true), context: 0)
        #expect(lookbehind.files.map(\.path) == ["src/alpha.ts"])
        #expect(lookbehind.matchCount == 1)

        // Invalid regex throws InvalidPattern.
        #expect(throws: InvalidPattern.self) {
            _ = try Checkout.search(in: root.path, query: SearchQuery(text: "(unclosed", regex: true), context: 0)
        }
    }
}
