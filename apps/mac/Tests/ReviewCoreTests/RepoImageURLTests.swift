import Foundation
import Testing

@testable import ReviewCore

@Suite("GitHubRepoImageURL")
struct RepoImageURLTests {
    @Test("parses github.com blob URL with raw=true")
    func blobWithRawQuery() {
        let url = URL(
            string:
                "https://github.com/regbase/regbase-research/blob/7401a96c50f279431b76e4f665360f270bab570d/agent-chat-resize-before.png?raw=true"
        )!
        let parsed = GitHubRepoImageURL.parse(url)
        #expect(
            parsed
                == GitHubRepoImageURL(
                    owner: "regbase",
                    repo: "regbase-research",
                    ref: "7401a96c50f279431b76e4f665360f270bab570d",
                    path: "agent-chat-resize-before.png",
                    isRawHost: false
                ))
        #expect(parsed?.isCommitSHA == true)
        #expect(parsed?.candidateSplits().count == 1)
    }

    @Test("parses github.com raw URL with nested path and spaces")
    func githubRawNestedPath() {
        let url = URL(
            string: "https://github.com/acme/my.repo/raw/main/docs/screen%20shots/demo.png"
        )!
        let parsed = GitHubRepoImageURL.parse(url)
        #expect(
            parsed
                == GitHubRepoImageURL(
                    owner: "acme",
                    repo: "my.repo",
                    ref: "main",
                    path: "docs/screen shots/demo.png",
                    isRawHost: false
                ))
        #expect(parsed?.isCommitSHA == false)
    }

    @Test("parses raw.githubusercontent.com URL with refs/heads")
    func rawHostWithRefsHeads() {
        let url = URL(
            string: "https://raw.githubusercontent.com/acme/repo/refs/heads/main/assets/logo.svg"
        )!
        let parsed = GitHubRepoImageURL.parse(url)
        #expect(
            parsed
                == GitHubRepoImageURL(
                    owner: "acme",
                    repo: "repo",
                    ref: "refs/heads/main",
                    path: "assets/logo.svg",
                    isRawHost: true
                ))
    }

    @Test("skips raw.githubusercontent.com URL with existing token query param")
    func rawHostWithTokenSkipped() {
        let url = URL(
            string: "https://raw.githubusercontent.com/acme/repo/main/img.png?token=GHSAT0AAA"
        )!
        #expect(GitHubRepoImageURL.parse(url) == nil)
    }

    @Test("generates candidate splits for slashed branch names")
    func candidateSplitsForSlashedBranch() {
        let url = URL(
            string: "https://github.com/acme/repo/blob/feat/chat-resize/docs/before.png?raw=true"
        )!
        let parsed = GitHubRepoImageURL.parse(url)!
        let splits = parsed.candidateSplits()
        #expect(splits.count == 3)
        #expect(splits[0].ref == "feat" && splits[0].path == "chat-resize/docs/before.png")
        #expect(splits[1].ref == "feat/chat-resize" && splits[1].path == "docs/before.png")
        #expect(splits[2].ref == "feat/chat-resize/docs" && splits[2].path == "before.png")
    }

    @Test("rejects non-repo URLs and traversal paths")
    func rejectsInvalid() {
        #expect(GitHubRepoImageURL.parse(URL(string: "https://github.com/user-attachments/assets/123")!) == nil)
        #expect(GitHubRepoImageURL.parse(URL(string: "https://github.com/acme/repo/issues/42")!) == nil)
        #expect(GitHubRepoImageURL.parse(URL(string: "https://example.com/acme/repo/blob/main/a.png")!) == nil)
        #expect(GitHubRepoImageURL.parse(URL(string: "https://github.com/acme/repo/blob/main/../secret.png")!) == nil)
        #expect(GitHubRepoImageURL.parse(URL(string: "https://github.com/acme/repo/blob/main/")!) == nil)
    }
}
