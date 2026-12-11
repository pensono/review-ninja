import Foundation
import Testing

@testable import ReviewCore

private let web = Preview(name: "web", url: URL(string: "https://web-git-feature-acme.vercel.app")!)
private let docs = Preview(name: "docs", url: URL(string: "https://docs-git-feature-acme.vercel.app")!)

private func page(_ label: String, _ url: String) -> PreviewPage { PreviewPage(label: label, url: URL(string: url)!) }

@Suite struct PreviewPagesTests {
    @Test func offersEachDeploymentThenTheDescriptionsLinksIntoThem() {
        let description = """
            See [the new results page](https://web-git-feature-acme.vercel.app/results?id=4).
            Docs: https://docs-git-feature-acme.vercel.app/guide/start.
            Unrelated: https://example.com/page and https://other-git-feature-acme.vercel.app/x
            """
        #expect(
            previewPages([web, docs], description: description) == [
                page("web", "https://web-git-feature-acme.vercel.app"),
                page("docs", "https://docs-git-feature-acme.vercel.app"),
                page("the new results page", "https://web-git-feature-acme.vercel.app/results?id=4"),
                page("/guide/start", "https://docs-git-feature-acme.vercel.app/guide/start"),
            ])
    }

    @Test func matchesTheDeploymentsOfSingleCommitsOfTheSameProjectAndTeam() {
        let pages = previewPages(
            [web], description: "Before: https://web-k2j3h4-acme.vercel.app/a\nOther team: https://web-k2j3h4-rival.vercel.app/b")
        #expect(pages.map(\.url.absoluteString) == [web.url.absoluteString, "https://web-k2j3h4-acme.vercel.app/a"])
    }

    @Test func listsAPageOnceHoweverOftenItIsLinked() {
        let description =
            #"<a href="https://web-git-feature-acme.vercel.app/">Home</a> and https://web-git-feature-acme.vercel.app/"#
        #expect(previewPages([web], description: description) == [page("web", web.url.absoluteString)])
    }

    @Test func labelsALinkWrittenAsItsOwnURLWithItsPath() {
        let description = "[web-git-feature-acme.vercel.app/a/b](https://web-git-feature-acme.vercel.app/a/b)"
        #expect(previewPages([web], description: description).last?.label == "/a/b")
    }

    @Test func labelsALinkToADeploymentsRootWithItsDomain() {
        #expect(
            previewPages([web], description: "https://web-abc123-acme.vercel.app").last
                == page("web-abc123-acme.vercel.app", "https://web-abc123-acme.vercel.app/"))
    }

    @Test func offersNothingWithoutADeployment() {
        #expect(previewPages([], description: "https://web-git-feature-acme.vercel.app/x").isEmpty)
    }

    @Test func combinesPRPreviewPagesWithPortlessPages() {
        let prPages = previewPages(
            [web],
            description: "See [Results](https://web-git-feature-acme.vercel.app/results) and [Local results](https://6075da.web.localhost/results)."
        )
        let portless = [
            page("Local · web", "https://6075da.web.localhost/"),
            page("Local · admin", "https://6075da.admin.localhost/"),
        ]
        let combined = combinePreviewPages(
            prPages,
            with: portless,
            description: "See [Results](https://web-git-feature-acme.vercel.app/results) and [Local results](https://6075da.web.localhost/results)."
        )
        #expect(combined == [
            page("web", "https://web-git-feature-acme.vercel.app"),
            page("Results", "https://web-git-feature-acme.vercel.app/results"),
            page("Local · web", "https://6075da.web.localhost/"),
            page("Local · admin", "https://6075da.admin.localhost/"),
            page("Local results", "https://6075da.web.localhost/results"),
        ])
    }

    @Test func deduplicatesCombinedPagesAcrossTrailingSlashesAndHostCase() {
        let prPages = [page("Local", "https://6075da.web.localhost")]
        let portless = [page("Local · web", "https://6075DA.WEB.LOCALHOST/")]
        #expect(combinePreviewPages(prPages, with: portless) == prPages)
    }
}
