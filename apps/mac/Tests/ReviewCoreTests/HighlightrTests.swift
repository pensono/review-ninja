import Foundation
import Highlightr
import ReviewCore
import Testing

@Suite
struct HighlightrTests {
    @Test func highlightsCommentsWithApostrophesInsideTypeScriptObjectParamsAndTemplateSubstitutions() throws {
        let engine = try #require(Highlightr())
        engine.ignoreIllegals = true

        let code = """
            export function demo({
              /** @deprecated Prefer `customColumns`. */
              oldKey = [],
            }: {
              /**
               * Built-in columns the project hasn't replaced yet.
               */
              oldKey?: string[];
            }): string {
              const msg = `hello ${/* don't break */ oldKey.length}`;
              return msg;
            }
            """

        let html = try #require(engine.html(code, as: "typescript"))
        let ns = code as NSString
        let runs = try #require(HighlightHTML.runs(in: html, length: ns.length))

        func kind(of snippet: String) -> TokenKind? {
            let range = ns.range(of: snippet)
            guard range.location != NSNotFound else { return nil }
            return runs.first { NSLocationInRange(range.location, $0.range) }?.kind
        }

        // Comments inside destructured params, inline parameter types, and template substitutions are comments, not strings.
        #expect(kind(of: "hasn't replaced yet") == .syntax(.comment))
        #expect(kind(of: "don't break") == .syntax(.comment))
        // Code after the parameter list is still tokenized normally rather than swallowed by an unclosed string.
        #expect(kind(of: "return msg;") == .syntax(.keyword))
        #expect(kind(of: "const msg") == .syntax(.keyword))
    }
}
