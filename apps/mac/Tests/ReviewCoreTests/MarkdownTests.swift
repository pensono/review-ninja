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

    @Test func preservesMarkdownAndHTMLImageAttributes() {
        let source = """
            Inline ![badge](https://example.com/badge.svg) and ![](https://example.com/empty.png)

            [![Open in Web](https://example.com/button.svg)](https://example.com/app)

            <img width="640" alt="Screenshot" src="https://example.com/shot.png" />

            <a href="https://example.com/target"><img src="https://example.com/card.png" alt="Card"></a>
            """
        let blocks = Markdown.blocks(source)
        #expect(blocks.count == 4)

        // Paragraph 1: inline image with alt and empty-alt image
        if case .paragraph(let p1) = blocks[0] {
            let images = p1.runs.compactMap { run -> (URL, String)? in
                guard let url = run.imageURL else { return nil }
                return (url, String(p1[run.range].characters))
            }
            #expect(images.count == 2)
            #expect(images[0].0.absoluteString == "https://example.com/badge.svg")
            #expect(images[0].1 == "badge")
            #expect(images[1].0.absoluteString == "https://example.com/empty.png")
            #expect(images[1].1 == "\u{FFFC}")
        } else {
            fail("expected paragraph 1")
        }

        // Paragraph 2: linked Markdown image preserves both imageURL and link
        if case .paragraph(let p2) = blocks[1] {
            let run = p2.runs.first { $0.imageURL != nil }
            #expect(run?.imageURL?.absoluteString == "https://example.com/button.svg")
            #expect(run?.link?.absoluteString == "https://example.com/app")
        } else {
            fail("expected paragraph 2")
        }

        // Paragraph 3: HTML <img> preserves imageURL, alt, and width hint
        if case .paragraph(let p3) = blocks[2] {
            let run = p3.runs.first { $0.imageURL != nil }
            #expect(run?.imageURL?.absoluteString == "https://example.com/shot.png")
            #expect(run?[MarkdownImageWidthKey.self] == 640)
            #expect(text(blocks[2]) == "Screenshot")
        } else {
            fail("expected paragraph 3")
        }

        // Paragraph 4: HTML <a><img></a> preserves both imageURL and link
        if case .paragraph(let p4) = blocks[3] {
            let run = p4.runs.first { $0.imageURL != nil }
            #expect(run?.imageURL?.absoluteString == "https://example.com/card.png")
            #expect(run?.link?.absoluteString == "https://example.com/target")
            #expect(text(blocks[3]) == "Card")
        } else {
            fail("expected paragraph 4")
        }
    }

    @Test func leavesImagesInsideCodeUntouched() {
        let source = """
            Use `![alt](https://example.com/inline.png)` or `<img src="https://example.com/tag.png">`.

            ```markdown
            ![fenced](https://example.com/fenced.png)
            ```
            """
        let blocks = Markdown.blocks(source)
        #expect(blocks.count == 2)
        if case .paragraph(let p) = blocks[0] {
            #expect(p.runs.allSatisfy { $0.imageURL == nil })
        } else {
            fail("expected paragraph")
        }
        #expect(blocks[1] == .code("![fenced](https://example.com/fenced.png)", language: "markdown"))
    }

    @Test func matchesGitHubSignedImageURLsFromBodyHTML() {
        let body = """
            ![shot](https://github.com/user-attachments/assets/11111111-2222-3333-4444-555555555555)
            <img src="https://github.com/org/repo/assets/123/aaaa-bbbb" />
            """
        let html = """
            <p><img class="emoji" src="https://github.githubassets.com/images/icons/emoji/unicode/1f44d.png"></p>
            <p><img src="https://private-user-images.githubusercontent.com/99/11111111-2222-3333-4444-555555555555.png?jwt=abc" alt="shot"></p>
            <p><img src="https://camo.githubusercontent.com/hash123" data-canonical-src="https://github.com/org/repo/assets/123/aaaa-bbbb"></p>
            """
        let pairs = Dictionary(
            MarkdownImageMap.match(body: body, bodyHTML: html).map { ($0.raw, $0.resolved.absoluteString) },
            uniquingKeysWith: { _, latest in latest }
        )
        #expect(
            pairs["https://github.com/user-attachments/assets/11111111-2222-3333-4444-555555555555"]
                == "https://private-user-images.githubusercontent.com/99/11111111-2222-3333-4444-555555555555.png?jwt=abc"
        )
        #expect(
            pairs["https://github.com/org/repo/assets/123/aaaa-bbbb"]
                == "https://camo.githubusercontent.com/hash123"
        )
    }

    @Test func parsesDirectGitHubPullURLsOnly() {
        #expect(
            PullRef(pullURL: URL(string: "https://github.com/regbase/regbase-research/pull/1429")!)
                == PullRef(owner: "regbase", repo: "regbase-research", number: 1429)
        )
        #expect(
            PullRef(pullURL: URL(string: "https://www.github.com/org/repo/pull/42/")!)
                == PullRef(owner: "org", repo: "repo", number: 42)
        )
        #expect(PullRef(pullURL: URL(string: "https://github.com/regbase/regbase-research/issues/1429")!) == nil)
        #expect(
            PullRef(pullURL: URL(string: "https://github.com/regbase/regbase-research/pull/1429/commits/abc123")!)
                == nil
        )
        #expect(
            PullRef(pullURL: URL(string: "https://github.com/regbase/regbase-research/pull/1429#discussion_r1")!) == nil
        )
    }

    @Test func linksPRReferencesAndHonorsBodyHTMLIssueResolution() {
        let map = MarkdownReferenceMap()
        map.register(
            bodyHTML: """
                <p>See <a href="https://github.com/regbase/regbase-research/pull/1429">#1429</a> and
                <a href="https://github.com/regbase/regbase-research/issues/99">#99</a></p>
                """
        )
        let repo = RepoRef(owner: "regbase", repo: "regbase-research")
        let segments = MarkdownReferenceMap.linkSegments(
            in: "I think #1429 fixes #99 (also other/repo#7 and https://github.com/a/b/pull/3)",
            defaultRepo: repo
        ) { owner, repo, number in
            map.url(owner: owner, repo: repo, number: number)
        }
        let linked = segments.compactMap { seg -> (String, String)? in
            guard let url = seg.url else { return nil }
            return (seg.text, url.absoluteString)
        }
        #expect(linked.count == 4)
        #expect(linked[0].0 == "#1429")
        #expect(linked[0].1 == "https://github.com/regbase/regbase-research/pull/1429")
        #expect(linked[1].0 == "#99")
        #expect(linked[1].1 == "https://github.com/regbase/regbase-research/issues/99")
        #expect(linked[2].0 == "other/repo#7")
        #expect(linked[2].1 == "https://github.com/other/repo/pull/7")
        #expect(linked[3].0 == "https://github.com/a/b/pull/3")
        #expect(linked[3].1 == "https://github.com/a/b/pull/3")
    }

    @Test func parsesGreptileStyleHTMLHeadingsPictureSourcesDetailsAndSubscript() {
        let source = """
            <!-- greptile_summary -->

            <h2>Confidence Score: 5/5<a href="https://app.greptile.com/retrigger"><picture><source media="(prefers-color-scheme: dark)" srcset="https://example.com/RetriggerDark.svg?v=2"><source media="(prefers-color-scheme: light)" srcset="https://example.com/Retrigger.svg?v=2"><img alt="Retrigger" src="https://example.com/Retrigger.svg?v=2" align="right"></picture></a></h2>

            <h3>Summary</h3>

            Body text.

            <details><summary><h3>Diagram</h3></summary>

            ```mermaid
            flowchart TD
              A --> B
            ```
            </details>

            <sub>Reviews (1) · [Reviewed by Greptile](https://www.greptile.com/)</sub>
            """
        let blocks = Markdown.blocks(source)
        #expect(blocks.count == 5)

        // 1. <h2> becomes heading level 2 with dark/light picture URLs, link, and align="right"
        if case .heading(let level, let h2) = blocks[0] {
            #expect(level == 2)
            #expect(String(h2.characters).contains("Confidence Score: 5/5"))
            let imgRun = h2.runs.first { $0.imageURL != nil }
            #expect(imgRun?.imageURL?.absoluteString == "https://example.com/Retrigger.svg?v=2")
            #expect(imgRun?[MarkdownImageDarkURLKey.self]?.absoluteString == "https://example.com/RetriggerDark.svg?v=2")
            #expect(imgRun?[MarkdownImageLightURLKey.self]?.absoluteString == "https://example.com/Retrigger.svg?v=2")
            #expect(imgRun?[MarkdownImageAlignKey.self] == "right")
            #expect(imgRun?.link?.absoluteString == "https://app.greptile.com/retrigger")
        } else {
            fail("expected h2 heading")
        }

        // 2. <h3>Summary</h3> becomes heading level 3
        if case .heading(let level, let h3) = blocks[1] {
            #expect(level == 3)
            #expect(String(h3.characters) == "Summary")
        } else {
            fail("expected h3 heading")
        }

        // 3. Body paragraph
        #expect(text(blocks[2]) == "Body text.")

        // 4. <details><summary><h3>Diagram</h3></summary>...mermaid...</details>
        if case .details(let summary, let open, let nested) = blocks[3] {
            #expect(!open)
            if case .heading(let level, let s) = summary.first {
                #expect(level == 3)
                #expect(String(s.characters) == "Diagram")
            } else {
                fail("expected h3 summary")
            }
            #expect(nested == [.code("flowchart TD\n  A --> B", language: "mermaid")])
        } else {
            fail("expected details block")
        }
        #expect(Markdown.hasMermaid(source))

        // 5. <sub> footer preserves subscript styling and Markdown links
        if case .paragraph(let footer) = blocks[4] {
            #expect(String(footer.characters) == "Reviews (1) · Reviewed by Greptile")
            #expect(footer.runs.allSatisfy { $0[MarkdownSubscriptKey.self] == true })
            let linkRun = footer.runs.first { $0.link != nil }
            #expect(linkRun?.link?.absoluteString == "https://www.greptile.com/")
        } else {
            fail("expected subscript footer paragraph")
        }
    }

    @Test func parsesNestedDetailsHTMLRulesAndSupWrappedLinkedImages() {
        let source = """
            <details open>
            <summary><strong>Codex Review Summary</strong>: Completed</summary>

            First line.

            <hr/>

            <details><summary>About</summary>
            Nested body.
            </details>
            </details>

            | Project |
            | --- |
            | <a href="https://vercel.com/proj"><sup><img src="https://vercel.com/avatar.png" width="16" height="16" alt="" /></sup></a> [proj](https://vercel.com/proj) |
            """
        let blocks = Markdown.blocks(source)
        #expect(blocks.count == 2)

        if case .details(let summary, let open, let nested) = blocks[0] {
            #expect(open)
            if case .paragraph(let s) = summary.first {
                #expect(String(s.characters) == "Codex Review Summary: Completed")
                let boldRun = s.runs.first { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true }
                #expect(boldRun != nil)
            } else {
                fail("expected summary paragraph")
            }
            #expect(nested.count == 3)
            #expect(text(nested[0]) == "First line.")
            #expect(nested[1] == .rule)
            if case .details(let innerSummary, let innerOpen, let innerBlocks) = nested[2] {
                #expect(!innerOpen)
                #expect(text(innerSummary.first) == "About")
                #expect(text(innerBlocks.first) == "Nested body.")
            } else {
                fail("expected nested details")
            }
        } else {
            fail("expected outer details")
        }

        if case .table(let table) = blocks[1] {
            let cell = table.rows[1][0]
            let imgRun = cell.runs.first { $0.imageURL != nil }
            #expect(imgRun?.imageURL?.absoluteString == "https://vercel.com/avatar.png")
            #expect(imgRun?.link?.absoluteString == "https://vercel.com/proj")
            #expect(imgRun?[MarkdownImageWidthKey.self] == 16)
            #expect(imgRun?[MarkdownImageHeightKey.self] == 16)
        } else {
            fail("expected table block")
        }
    }
}
