import Foundation
import Testing

@testable import ReviewCore

private func ranges(_ line: String, _ query: SearchQuery) throws -> [Range<Int>] {
    matches(in: line, try #require(try compileQuery(query)))
}

private func file(_ path: String, _ lines: [String]) -> SearchableFile {
    SearchableFile(path: path, text: lines.joined(separator: "\n") + "\n")
}

@Suite struct CompileQueryTests {
    @Test func emptyQueryCompilesToNothing() throws {
        #expect(try compileQuery(SearchQuery()) == nil)
    }

    @Test func plainTextIsLiteral() throws {
        #expect(try ranges("a.b axb (a.b)", SearchQuery(text: "a.b")) == [0..<3, 9..<12])
    }

    @Test func caseIsIgnoredUnlessAsked() throws {
        #expect(try ranges("Foo foo FOO", SearchQuery(text: "foo")).count == 3)
        #expect(try ranges("Foo foo FOO", SearchQuery(text: "foo", matchCase: true)) == [4..<7])
    }

    @Test func wholeWordsMatchAtWordBoundaries() throws {
        #expect(try ranges("store stores restore store_", SearchQuery(text: "store", wholeWord: true)) == [0..<5])
    }

    @Test func boundariesApplyOnlyBesideWordCharacters() throws {
        #expect(try ranges("a.foo(x)", SearchQuery(text: ".foo(", wholeWord: true)) == [1..<6])
    }

    @Test func regularExpressions() throws {
        #expect(try ranges("getStores(props, context)", SearchQuery(text: "get\\w+\\(", regex: true)) == [0..<10])
    }

    @Test func invalidRegularExpressionIsReported() {
        #expect(throws: InvalidPattern.self) { try compileQuery(SearchQuery(text: "(", regex: true)) }
    }

    @Test func emptyMatchesAreSkipped() throws {
        #expect(try ranges("abc", SearchQuery(text: "x*", regex: true)) == [])
    }

    @Test func rangesCountUTF16() throws {
        #expect(try ranges("😀 needle", SearchQuery(text: "needle")) == [3..<9])
    }
}

@Suite struct SearchFilesTests {
    @Test func groupsMatchesByFileWithContext() throws {
        let results = try searchFiles(
            [file("a.js", ["one", "two", "needle", "three", "four", "five", "six", "needle", "seven"])],
            query: SearchQuery(text: "needle"), context: 1)
        #expect(results.matchCount == 2)
        let lines = try #require(results.files.first).lines
        #expect(lines.map(\.number) == [2, 3, 4, 7, 8, 9])
        #expect(lines.map(\.matches) == [[], [0..<6], [], [], [0..<6], []])
    }

    @Test func overlappingContextMerges() throws {
        let results = try searchFiles([file("a.js", ["x", "x", "x"])], query: SearchQuery(text: "x"), context: 2)
        #expect(results.files[0].lines.map(\.number) == [1, 2, 3])
    }

    @Test func sharedIndentationIsRemoved() throws {
        let results = try searchFiles(
            [file("a.js", ["    if (a) {", "      needle();", "    }"])], query: SearchQuery(text: "needle"), context: 1)
        let lines = results.files[0].lines
        #expect(lines.map(\.text) == ["if (a) {", "  needle();", "}"])
        #expect(lines[1].offset == 4)
        #expect(lines[1].matches == [2..<8])
    }

    @Test func longLinesAreCutAroundTheFirstMatch() throws {
        let long = String(repeating: "x", count: 1000) + "needle" + String(repeating: "y", count: 1000)
        let line = try searchFiles([file("a.js", [long])], query: SearchQuery(text: "needle"), context: 0)
            .files[0].lines[0]
        #expect(line.offset > 0)
        #expect(line.text.utf16.count <= 300)
        let match = try #require(line.matches.first)
        let full = long as NSString
        #expect(full.substring(with: NSRange(location: line.offset + match.lowerBound, length: match.count)) == "needle")
    }

    @Test func unreadableFilesAreCounted() throws {
        let results = try searchFiles(
            [SearchableFile(path: "image.png", text: nil), file("a.js", ["needle"])],
            query: SearchQuery(text: "needle"), context: 0)
        #expect(results.skippedFiles == 1)
        #expect(results.files.map(\.path) == ["a.js"])
    }

    @Test func stopsAtTheMatchLimit() throws {
        let results = try searchFiles(
            [file("a.js", ["x x", "x"]), file("b.js", ["x"])], query: SearchQuery(text: "x"), context: 0,
            maxMatches: 2)
        #expect(results.matchCount == 2)
        #expect(results.truncated)
        #expect(results.files.map(\.path) == ["a.js"])
    }

    @Test func reachingTheLimitExactlyIsNotTruncation() throws {
        let results = try searchFiles(
            [file("a.js", ["x x"]), file("b.js", ["y"])], query: SearchQuery(text: "x"), context: 0, maxMatches: 2)
        #expect(!results.truncated)
    }
}

@Suite struct ExtractTarballTests {
    @Test func listsFilesWithoutTheTopLevelDirectory() throws {
        let fileManager = FileManager.default
        let scratch = fileManager.temporaryDirectory.appendingPathComponent("tar-test-\(UUID().uuidString)")
        defer { try? fileManager.removeItem(at: scratch) }
        let top = scratch.appendingPathComponent("owner-repo-abc1234/src", isDirectory: true)
        try fileManager.createDirectory(at: top, withIntermediateDirectories: true)
        try "hello\n".write(to: top.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try Data([0x89, 0x50, 0x00, 0x47]).write(to: top.appendingPathComponent("b.png"))

        let archive = scratch.appendingPathComponent("archive.tar.gz")
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-czf", archive.path, "-C", scratch.path, "owner-repo-abc1234"]
        try tar.run()
        tar.waitUntilExit()

        let files = try extractTarball(Data(contentsOf: archive))
        #expect(files.map(\.path) == ["src/a.txt", "src/b.png"])
        #expect(files[0].text == "hello\n")
        #expect(files[1].text == nil)
    }
}
