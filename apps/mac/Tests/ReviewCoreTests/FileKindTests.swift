import Testing

@testable import ReviewCore

@Suite struct FileKindTests {
    @Test func knowsTestsByNameAndByFolder() {
        #expect(fileKind("app/use-source-translation.test.tsx") == .test)
        #expect(fileKind("tests/web/search.e2e.ts") == .test)
        #expect(fileKind("lib/__tests__/parse.ts") == .test)
        #expect(fileKind("pkg/server_test.go") == .test)
        #expect(fileKind("Tests/ReviewCoreTests/CommitsTests.swift") == .test)
        #expect(fileKind("src/fixtures/pull.json") == .test)
    }

    @Test func tellsSourceStyleDocsAndAssetsApartByExtension() {
        #expect(fileKind("app/api/source-translation/route.ts") == .source)
        #expect(fileKind("scripts/source-translation-preview.mts") == .source)
        #expect(fileKind("Sources/ReviewNinja/PullModel.swift") == .source)
        #expect(fileKind("src/app/globals.css") == .style)
        #expect(fileKind("docs/source-translation-sample.md") == .docs)
        #expect(fileKind("public/logo.SVG") == .asset)
    }

    @Test func treatsManifestsDotfilesAndToolConfigsAsConfig() {
        #expect(fileKind("apps/regbase-research/package.json") == .config)
        #expect(fileKind(".github/workflows/ci.yml") == .config)
        #expect(fileKind(".gitignore") == .config)
        #expect(fileKind("vitest.config.ts") == .config)
        #expect(fileKind("Dockerfile") == .config)
    }

    @Test func knowsDocsWithoutAnExtension() {
        #expect(fileKind("LICENSE") == .docs)
        #expect(fileKind("README.md") == .docs)
    }

    @Test func givesUpOnWhatItDoesNotKnow() {
        #expect(fileKind("bin/run") == .other)
        #expect(fileKind("data.bin") == .other)
        #expect(fileKind("Sources/latest.swift") == .source)
    }
}
