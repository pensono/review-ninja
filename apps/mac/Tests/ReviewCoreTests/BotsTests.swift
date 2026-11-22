import Foundation
import Testing

@testable import ReviewCore

private func post(_ login: String, _ body: String, at seconds: TimeInterval = 0) -> BotPost {
    BotPost(id: "\(login):\(seconds)", login: login, body: body, date: Date(timeIntervalSince1970: seconds))
}

private func vercel(_ projects: [[String: String]]) throws -> String {
    let json = try JSONSerialization.data(withJSONObject: ["isMonorepo": true, "projects": projects])
    return "[vc]: #abc=:\(json.base64EncodedString())\nThe latest updates on your projects.\n\n| Project | Deployment |"
}

private func one(_ posts: [BotPost], openFindings: Int = 0) throws -> BotSummary {
    let bots = summarizeBots(posts, openCodexFindings: openFindings).bots
    try #require(bots.count == 1)
    return bots[0]
}

@Suite struct VercelTests {
    @Test func namesTheReadyDeploymentAndCountsSkipped() throws {
        let body = try vercel([
            ["name": "web", "nextCommitStatus": "DEPLOYED", "previewUrl": "web-git-x.vercel.app"],
            ["name": "admin", "nextCommitStatus": "SKIPPED"],
            ["name": "api", "nextCommitStatus": "SKIPPED"],
        ])
        let bot = try one([post("vercel", body)])
        #expect(bot.status == .success)
        #expect(bot.text == "web ready · 2 skipped")
        #expect(bot.links == [BotLink(label: "Preview", url: URL(string: "https://web-git-x.vercel.app")!)])
    }

    @Test func linksTheLogsOfAFailedDeployment() throws {
        let body = try vercel([
            ["name": "web", "nextCommitStatus": "FAILED", "inspectorUrl": "https://vercel.com/i/2"],
            ["name": "docs", "nextCommitStatus": "DEPLOYED", "previewUrl": "docs.vercel.app"],
        ])
        let bot = try one([post("vercel", body)])
        #expect(bot.status == .failure)
        #expect(bot.text == "web failed · docs ready")
        #expect(bot.links.map(\.label) == ["web logs", "docs"])
        #expect(
            summarizeBots([post("vercel", body)], openCodexFindings: 0).previews == [
                Preview(name: "docs", url: URL(string: "https://docs.vercel.app")!)
            ])
    }

    @Test func countsReadyDeploymentsRatherThanNamingThem() throws {
        let ready = { (name: String) in ["name": name, "nextCommitStatus": "DEPLOYED"] }
        #expect(try one([post("vercel", vercel([ready("a"), ready("b"), ready("c")]))]).text == "3 deployments ready")
        let mixed = try vercel([ready("a"), ready("b"), ["name": "api", "nextCommitStatus": "QUEUED"]])
        let bot = try one([post("vercel", mixed)])
        #expect(bot.text == "api building · 2 ready")
        #expect(bot.status == .pending)
    }

    @Test func datesEachDeploymentFromTheTablesUpdatedColumn() throws {
        let row = { (name: String, at: String) in
            "| <a href=\"https://vercel.com/o/\(name)\"><img src=\"x\" /></a> [\(name)](https://vercel.com/o/\(name)) | [Ready](https://vercel.com/o/\(name)/1) | | <relative-time datetime=\"\(at)\">then</relative-time> |"
        }
        let body = try [
            vercel([
                ["name": "web", "nextCommitStatus": "DEPLOYED", "previewUrl": "web.vercel.app"],
                ["name": "docs", "nextCommitStatus": "DEPLOYED", "previewUrl": "docs.vercel.app"],
            ]),
            row("web", "2026-11-19T10:00:00.000Z"),
            row("docs", "2026-11-18T09:00:00Z"),
        ].joined(separator: "\n")
        let bot = try one([post("vercel", body)])
        #expect(bot.links.map(\.date) == [
            ISO8601DateFormatter().date(from: "2026-11-19T10:00:00Z"),
            ISO8601DateFormatter().date(from: "2026-11-18T09:00:00Z"),
        ])
    }

    @Test func leavesCommentsWithoutTheHiddenDataAlone() {
        #expect(summarizeBots([post("vercel", "Thanks for the PR!")], openCodexFindings: 0).bots.isEmpty)
    }
}

@Suite struct SupabaseTests {
    @Test func readsWhyThePullRequestWasIgnored() throws {
        let noChanges = try one([
            post(
                "supabase",
                "[supa]:abc\nThis pull request has been ignored for the connected project `abc` because there are no changes detected in `supabase` directory."
            )
        ])
        #expect(noChanges.status == .neutral)
        #expect(noChanges.text == "Skipped: no changes to the supabase directory")
        let limit = try one([
            post(
                "supabase",
                "[supa]:abc\nThis pull request has been ignored for the connected project `abc` due to reaching the limit of concurrent preview branches."
            )
        ])
        #expect(limit.status == .warning)
    }

    private func branch(_ migrations: String) -> String {
        """
        [supa]:xyz
        **Updates to [Preview Branch (feature/x) ↗︎](https://supabase.com/dashboard/project/xyz)**

        | Deployments | Status                      | Updated                   |
        | ----------- | --------------------------- | ------------------------- |
        | Database    | ✅ | Sun, 22 Nov 2026 04:00:24 UTC |

        | Tasks          | Status                       | Updated                    |
        | -------------- | ---------------------------- | -------------------------- |
        | Migrations     | \(migrations) | Sun, 22 Nov 2026 04:00:24 UTC |
        | Seeding        | ✅   | Sun, 22 Nov 2026 04:00:25 UTC   |
        """
    }

    @Test func summarizesThePreviewBranchTables() throws {
        let ready = try one([post("supabase", branch("✅"))])
        #expect(ready.text == "Preview branch ready")
        #expect(ready.links == [BotLink(label: "Branch", url: URL(string: "https://supabase.com/dashboard/project/xyz")!)])
        let warned = try one([post("supabase", branch("⚠️"))])
        #expect(warned.status == .warning)
        #expect(warned.text == "Preview branch has warnings: Migrations")
        #expect(try one([post("supabase", branch("❌"))]).text == "Preview branch failed: Migrations")
        #expect(try one([post("supabase", branch("⏳"))]).status == .pending)
    }
}

@Suite struct CodexTests {
    private func summary(_ code: String, security: String = #"{"status":null}"#) -> String {
        """
        <!-- codex-pull-request-review-summary -->
        <!-- codex-review-state:v1 {"code_review":\(code),"security_review":\(security)} -->

        <details>
        """
    }
    private func done(_ any: Bool, _ unresolved: Bool) -> String {
        #"{"commit_sha":"665d4b0","status":"completed","has_any_findings":\#(any),"has_unresolved_findings":\#(unresolved)}"#
    }
    private let receipt = "<!-- codex-review-receipt:v1 -->\n\nCodex Review: Didn't find any major issues. :rocket:"
    private let suggestions =
        "<!-- codex-review-receipt:v1 -->\n\n### 💡 Codex Review\n\nHere are some automated review suggestions for this pull request."

    @Test func countsOpenFindingsFromTheReviewState() throws {
        let open = try one([post(codexLogin, summary(done(true, true)))], openFindings: 2)
        #expect(open.status == .warning)
        #expect(open.text == "Code review: 2 open findings")
        #expect(try one([post(codexLogin, summary(done(true, false)))]).text == "Code review: findings resolved")
        #expect(try one([post(codexLogin, summary(done(false, false)))]).text == "Code review: no major issues")
        #expect(try one([post(codexLogin, summary(#"{"status":"in_progress"}"#))]).status == .pending)
    }

    @Test func addsTheSecurityReview() throws {
        #expect(
            try one([post(codexLogin, summary(done(false, false), security: done(true, true)))]).text
                == "Code review: no major issues · Security review: open findings")
    }

    @Test func prefersTheReviewStateToNewerReceipts() {
        let result = summarizeBots(
            [post(codexLogin, summary(done(true, true)), at: 0), post(codexLogin, receipt, at: 10)],
            openCodexFindings: 1)
        #expect(result.bots.map(\.text) == ["Code review: 1 open finding"])
        #expect(result.automated.count == 2)
    }

    @Test func readsReceiptsOnTheirOwnLatestFirst() throws {
        #expect(
            try one([post(codexLogin, suggestions, at: 0), post(codexLogin, receipt, at: 10)]).text
                == "Code review: no major issues")
        #expect(try one([post(codexLogin, suggestions)], openFindings: 3).text == "Code review: 3 open findings")
    }

    @Test func leavesOtherCodexCommentsInTheActivity() {
        let result = summarizeBots(
            [post(codexLogin, "I've updated the PR to address the feedback.")], openCodexFindings: 0)
        #expect(result.automated.isEmpty)
    }
}

@Test func listsServicesInAFixedOrderAndIgnoresPeople() throws {
    let result = summarizeBots(
        [
            post(codexLogin, "<!-- codex-review-receipt:v1 -->\nCodex Review: Didn't find any major issues."),
            post("someone", "[vc]: #x:e30=\nlooks good"),
            post("vercel", try vercel([["name": "web", "nextCommitStatus": "DEPLOYED"]])),
        ], openCodexFindings: 0)
    #expect(result.bots.map(\.name) == ["Vercel", "Codex"])
    #expect(result.automated.count == 2)
}
