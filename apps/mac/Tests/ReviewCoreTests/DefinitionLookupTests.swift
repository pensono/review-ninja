import Testing
@testable import ReviewCore

@Suite
struct DefinitionLookupTests {
    @Test func extractsIdentifierAndMemberQualifier() {
        let line = "    let results = try Checkout.search(in: folder)"
        let sym = symbolAt(line: line, offset: 33) // inside "search"
        #expect(sym?.name == "search")
        #expect(sym?.isMemberAccess == true)
        #expect(sym?.qualifier == "Checkout")
        #expect(sym?.isImportPath == false)

        let cls = symbolAt(line: line, offset: 24) // inside "Checkout"
        #expect(cls?.name == "Checkout")
        #expect(cls?.isMemberAccess == false)
        #expect(cls?.qualifier == nil)
    }

    @Test func ignoresKeywordsAndNumbers() {
        let line = "    guard let count = 42 else { return true }"
        #expect(symbolAt(line: line, offset: 5) == nil) // guard
        #expect(symbolAt(line: line, offset: 11) == nil) // let
        #expect(symbolAt(line: line, offset: 23) == nil) // 42
        #expect(symbolAt(line: line, offset: 34) == nil) // return
        #expect(symbolAt(line: line, offset: 40) == nil) // true
        #expect(symbolAt(line: line, offset: 15)?.name == "count")
    }

    @Test func extractsQuotedImportPath() {
        let line = #"import { formatDate } from "@/lib/util";"#
        let pathToken = symbolAt(line: line, offset: 32)
        #expect(pathToken?.name == "@/lib/util")
        #expect(pathToken?.isImportPath == true)

        let symToken = symbolAt(line: line, offset: 12)
        #expect(symToken?.name == "formatDate")
        #expect(symToken?.isImportPath == false)
    }

    @Test func resolvesSwiftTypesMethodsAndExtensions() {
        let files = [
            SearchableFile(
                path: "Sources/App/Caller.swift",
                text: """
                func run() {
                    let h = NavigationHistory<Int>()
                    h.visit(1)
                }
                """),
            SearchableFile(
                path: "Sources/Core/NavigationHistory.swift",
                text: """
                public struct NavigationHistory<Item> {
                    public mutating func visit(_ item: Item) {}
                }
                """),
            SearchableFile(
                path: "Tests/NavigationHistoryTests.swift",
                text: """
                func visit(_ x: Int) {}
                """),
        ]

        let typeToken = SymbolToken(name: "NavigationHistory", range: 12..<29)
        let typeRes = findDefinitions(
            in: files, token: typeToken, currentPath: "Sources/App/Caller.swift", currentLine: 2)
        #expect(typeRes.immediateTarget?.path == "Sources/Core/NavigationHistory.swift")
        #expect(typeRes.immediateTarget?.line == 1)
        #expect(typeRes.immediateTarget?.kind == .type)

        let methodToken = SymbolToken(name: "visit", range: 6..<11, qualifier: "h", isMemberAccess: true)
        let methodRes = findDefinitions(
            in: files, token: methodToken, currentPath: "Sources/App/Caller.swift", currentLine: 3)
        #expect(methodRes.targets.first?.path == "Sources/Core/NavigationHistory.swift")
        #expect(methodRes.targets.first?.line == 2)
        #expect(methodRes.targets.first?.kind == .method)
    }

    @Test func prioritizesTypeScriptImportsAndAliases() {
        let files = [
            SearchableFile(
                path: "apps/web/src/components/View.tsx",
                text: """
                import { formatBytes as fmt } from "@/lib/util";
                import Helper from "./helper";

                export function View() {
                  return fmt(10) + Helper();
                }
                """),
            SearchableFile(
                path: "apps/web/src/lib/util.ts",
                text: """
                export function formatBytes(n: number): string {
                  return String(n);
                }
                """),
            SearchableFile(
                path: "apps/web/src/components/helper.ts",
                text: """
                export default function Helper() {
                  return "ok";
                }
                """),
            SearchableFile(
                path: "apps/web/src/other/util.ts",
                text: """
                export function formatBytes(n: number) { return ""; }
                """),
        ]

        // Aliased import `fmt` -> `formatBytes` in `apps/web/src/lib/util.ts`
        let aliasToken = SymbolToken(name: "fmt", range: 9..<12)
        let aliasRes = findDefinitions(
            in: files, token: aliasToken, currentPath: "apps/web/src/components/View.tsx", currentLine: 5)
        #expect(aliasRes.immediateTarget?.path == "apps/web/src/lib/util.ts")
        #expect(aliasRes.immediateTarget?.line == 1)

        // Default import `Helper` -> `./helper.ts`
        let defaultToken = SymbolToken(name: "Helper", range: 19..<25)
        let defaultRes = findDefinitions(
            in: files, token: defaultToken, currentPath: "apps/web/src/components/View.tsx", currentLine: 5)
        #expect(defaultRes.immediateTarget?.path == "apps/web/src/components/helper.ts")
        #expect(defaultRes.immediateTarget?.line == 1)

        // Clicking the import path itself jumps to line 1 of the file
        let importPathToken = SymbolToken(name: "@/lib/util", range: 36..<46, isImportPath: true)
        let importRes = findDefinitions(
            in: files, token: importPathToken, currentPath: "apps/web/src/components/View.tsx", currentLine: 1)
        #expect(importRes.immediateTarget?.path == "apps/web/src/lib/util.ts")
        #expect(importRes.immediateTarget?.line == 1)
    }

    @Test func reportsAlreadyAtDefinitionWhenClickingDeclaration() {
        let files = [
            SearchableFile(
                path: "Sources/Foo.swift",
                text: """
                func uniqueHelper() {}
                """)
        ]
        let token = SymbolToken(name: "uniqueHelper", range: 5..<17)
        let res = findDefinitions(in: files, token: token, currentPath: "Sources/Foo.swift", currentLine: 1)
        #expect(res.targets.isEmpty)
        #expect(res.alreadyAtDefinition == true)
    }

    @Test func resolvesPythonGoAndRustDefinitions() {
        let files = [
            SearchableFile(
                path: "pkg/main.py",
                text: """
                from .helpers import compute_score

                x = compute_score(1)
                """),
            SearchableFile(
                path: "pkg/helpers.py",
                text: """
                def compute_score(n):
                    return n * 2
                """),
            SearchableFile(
                path: "cmd/main.go",
                text: """
                package main
                func run() { BuildPlan() }
                """),
            SearchableFile(
                path: "cmd/plan.go",
                text: """
                package main
                func BuildPlan() {}
                """),
            SearchableFile(
                path: "src/lib.rs",
                text: """
                use crate::engine::Engine;
                fn start(e: Engine) {}
                """),
            SearchableFile(
                path: "src/engine.rs",
                text: """
                pub struct Engine {}
                """),
        ]

        let pyRes = findDefinitions(
            in: files, token: SymbolToken(name: "compute_score", range: 4..<17),
            currentPath: "pkg/main.py", currentLine: 3)
        #expect(pyRes.immediateTarget?.path == "pkg/helpers.py")
        #expect(pyRes.immediateTarget?.line == 1)

        let goRes = findDefinitions(
            in: files, token: SymbolToken(name: "BuildPlan", range: 13..<22),
            currentPath: "cmd/main.go", currentLine: 2)
        #expect(goRes.immediateTarget?.path == "cmd/plan.go")
        #expect(goRes.immediateTarget?.line == 2)

        let rsRes = findDefinitions(
            in: files, token: SymbolToken(name: "Engine", range: 12..<18),
            currentPath: "src/lib.rs", currentLine: 2)
        #expect(rsRes.immediateTarget?.path == "src/engine.rs")
        #expect(rsRes.immediateTarget?.line == 1)
    }
}
