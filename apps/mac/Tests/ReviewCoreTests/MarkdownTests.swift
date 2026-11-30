import Foundation
import Testing

@testable import ReviewCore

private func text(_ block: MarkdownBlock?) -> String? {
    switch block {
    case .paragraph(let text), .heading(_, let text): String(text.characters)
    default: nil
    }
}

private func fail(_ message: Comment) {
    Issue.record(message)
}

@Suite struct MarkdownTests {
    @Test func keepsHeadingLevels() {
        let blocks = Markdown.blocks("# One\n\n### Three\n\nBody")
        #expect(blocks.count == 3)
        if case .heading(let level, _) = blocks[0] { #expect(level == 1) } else { Issue.record("not a heading") }
        if case .heading(let level, _) = blocks[1] { #expect(level == 3) } else { Issue.record("not a heading") }
        #expect(text(blocks[2]) == "Body")
    }

    @Test func breaksLinesWhereTheSourceDoes() {
        #expect(text(Markdown.blocks("First\nsecond").first) == "First\nsecond")
    }

    @Test func nestsListsInTheirItems() {
        let blocks = Markdown.blocks("3. **Three**:\n   - a\n   - b\n4. Four")
        guard case .list(let list) = blocks.first else { return fail("not a list") }
        #expect(list.ordered)
        #expect(list.items.map(\.number) == [3, 4])
        #expect(text(list.items[0].blocks.first) == "Three:")
        guard case .list(let nested) = list.items[0].blocks.last else { return fail("no nested list") }
        #expect(!nested.ordered)
        #expect(nested.items.map { text($0.blocks.first) } == ["a", "b"])
    }

    @Test func readsTaskListItems() {
        guard case .list(let list) = Markdown.blocks("- [ ] todo\n- [x] done\n- plain").first else {
            return fail("not a list")
        }
        #expect(list.items.map(\.checked) == [false, true, nil])
        #expect(list.items.map { text($0.blocks.first) } == ["todo", "done", "plain"])
    }

    @Test func keepsCodeBlocksWithTheirLanguage() {
        let blocks = Markdown.blocks("```swift\nlet x = \"<title>\"\n```")
        #expect(blocks == [.code("let x = \"<title>\"", language: "swift")])
    }

    @Test func readsTablesWithTheirAlignment() {
        guard case .table(let table) = Markdown.blocks("| A | B |\n|:--|--:|\n| 1 |").first else {
            return fail("not a table")
        }
        #expect(table.alignments == [.leading, .trailing])
        #expect(table.rows.map { $0.map { String($0.characters) } } == [["A", "B"], ["1", ""]])
    }

    @Test func keepsEmptyCellsInTheirColumns() {
        guard case .table(let table) = Markdown.blocks("| | Before | After |\n|--|--|--|\n| Row | | b |").first else {
            return fail("not a table")
        }
        #expect(table.rows.map { $0.map { String($0.characters) } } == [["", "Before", "After"], ["Row", "", "b"]])
    }

    @Test func reducesHTMLToItsText() {
        let source = """
            Badge <img alt="passing" src="x"> and <b>bold</b>

            <!-- hidden -->
            <div><a href="u"><img alt="Open in Web" src="y"></a>&nbsp;</div>
            """
        #expect(Markdown.blocks(source).map(text) == ["Badge passing and bold", "Open in Web"])
    }

    @Test func quotesAndRules() {
        let blocks = Markdown.blocks("> quoted\n\n---")
        guard case .quote(let quoted) = blocks.first else { return fail("not a quote") }
        #expect(quoted.map(text) == ["quoted"])
        #expect(blocks.last == .rule)
    }

    @Test func excerptsTheFirstLineOfText() {
        #expect(Markdown.excerpt("<!-- x -->\n\n## Summary\n\nBody") == "Summary")
        #expect(Markdown.excerpt("- first item\n- second") == "first item")
    }

    @Test func leavesImagesOutOfExcerpts() {
        let codex = "**<sub><sub>![P2 Badge](https://img.shields.io/badge/P2-yellow)</sub></sub>  Pass the URL**"
        #expect(Markdown.excerpt(codex) == "Pass the URL")
        #expect(Markdown.excerpt("<img alt=\"logo\" src=\"x.png\"> Hello") == "Hello")
    }

    @Test func splitsMermaidBlocksIntoSegments() {
        let source = """
            Before

            ```mermaid
            graph TD
              A --> B
            ```

            Middle

            ```MERMAID title="second"
            sequenceDiagram
              A->>B: Hi
            ```

            After
            """
        #expect(Markdown.hasMermaid(source))
        let segments = Markdown.segments(source)
        #expect(segments.count == 5)
        if case .blocks(let first) = segments[0] {
            #expect(first.map(text) == ["Before"])
        } else {
            fail("expected leading prose blocks")
        }
        #expect(segments[1] == .mermaid("graph TD\n  A --> B"))
        if case .blocks(let mid) = segments[2] {
            #expect(mid.map(text) == ["Middle"])
        } else {
            fail("expected middle prose blocks")
        }
        #expect(segments[3] == .mermaid("sequenceDiagram\n  A->>B: Hi"))
        if case .blocks(let last) = segments[4] {
            #expect(last.map(text) == ["After"])
        } else {
            fail("expected trailing prose blocks")
        }
    }

    @Test func ignoresEmptyAndNonMermaidCodeBlocks() {
        #expect(!Markdown.hasMermaid("```swift\nlet mermaid = true\n```"))
        #expect(!Markdown.hasMermaid("```mermaid\n   \n```"))
        let segments = Markdown.segments("```mermaid\n   \n```")
        #expect(segments.count == 1)
        if case .blocks(let blocks) = segments[0] {
            #expect(blocks.count == 1)
        } else {
            fail("empty mermaid block should remain a normal code block")
        }
    }
}
