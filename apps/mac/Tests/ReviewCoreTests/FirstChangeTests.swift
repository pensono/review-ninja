import Testing

@testable import ReviewCore

private func diff(_ base: [String], _ head: [String]) -> FileDiff {
    buildFileDiff(
        status: "modified", patch: nil, headText: head.joined(separator: "\n"),
        baseText: base.joined(separator: "\n"))!
}

/// The first line of the block a file opens at, skipping imports.
private func opensAt(_ base: [String], _ head: [String]) -> String? {
    let diff = diff(base, head)
    return firstChangeToShow(diff, skippingImports: true).map { diff.rows[diff.changes[$0]].text }
}

@Suite struct FirstChangeTests {
    @Test func passesOverChangesToImportsWhenAsked() {
        let base = ["import a from \"a\";", "", "run();", "", "function f() {", "  return 1;", "}"]
        let head = [
            "import a from \"a\";", "import b from \"b\";", "", "run();", "", "function f() {", "  return 2;", "}",
        ]
        let diff = diff(base, head)
        #expect(diff.changes.count == 2)
        #expect(firstChangeToShow(diff, skippingImports: false) == 0)
        #expect(firstChangeToShow(diff, skippingImports: true) == 1)
        #expect(diff.rows(ofChange: 1).map { diff.rows[$0].text } == ["  return 1;", "  return 2;"])
    }

    @Test func countsEveryLineOfAnImportSpanningSeveralAsPartOfIt() {
        let base = ["import {", "  a,", "} from \"x\";", "", "go();", "", "stop();"]
        let head = ["import {", "  a,", "  b,", "} from \"x\";", "", "go();", "", "halt();"]
        #expect(opensAt(base, head) == "stop();")
    }

    @Test func showsABlockMixingImportsWithOtherCode() {
        #expect(opensAt(["x = 1"], ["import os", "x = 2"]) == "x = 1")
    }

    @Test func fallsBackToTheFirstChangeWhenOnlyImportsChanged() {
        let diff = diff(["import Foundation", "", "let x = 1"], ["import AppKit", "", "let x = 1"])
        #expect(firstChangeToShow(diff, skippingImports: true) == 0)
        #expect(firstChangeToShow(FileDiff.empty, skippingImports: true) == nil)
    }

    @Test func doesNotTakeBlankLinesAloneForImports() {
        #expect(opensAt(["a", "b", "c", "d", "e", "f"], ["a", "", "b", "c", "d", "e", "g"]) == "")
    }

    @Test func recognizesImportsAcrossLanguages() {
        let imports = [
            "from os import path",
            "@testable import ReviewCore",
            "#include <stdio.h>",
            "use std::collections::HashMap;",
            "using System.Linq;",
            "const fs = require(\"fs\");",
            "require_relative \"helper\"",
            "@use \"theme\";",
            "export * from \"./model\";",
            "export { a } from \"./a\";",
        ]
        for line in imports { #expect(scan([line]) == [true], "\(line)") }
        for line in ["important()", "import.meta.env", "export { a };", "using (var s = open())", "useEffect(f)"] {
            #expect(scan([line]) == [false], "\(line)")
        }
    }

    @Test func followsGoImportBlocksToTheirEnd() {
        let lines = ["import (", "\t\"fmt\"", "", "\t\"os\"", ")", "func main() {"]
        #expect(scan(lines) == [true, true, true, true, true, false])
    }
}

/// Which of a file's lines are part of imports.
private func scan(_ lines: [String]) -> [Bool] {
    var scanner = ImportScanner()
    return lines.map { scanner.scan($0) }
}
