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

    @Test func offersADeploymentStillBuildingAsAPreviewButDoesNotLinkIt() throws {
        let body = try vercel([["name": "web", "nextCommitStatus": "BUILDING", "previewUrl": "web-git-x.vercel.app"]])
        let result = summarizeBots([post("vercel", body)], openCodexFindings: 0)
        #expect(result.bots.first?.links == [])
        #expect(result.previews == [Preview(name: "web", url: URL(string: "https://web-git-x.vercel.app")!)])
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

    @Test func exposesDeploymentAndLogsForEachActiveProject() throws {
        let row = { (name: String, at: String) in
            "| <a href=\"https://vercel.com/o/\(name)\"><img src=\"x\" /></a> [\(name)](https://vercel.com/o/\(name)) | [Ready](https://vercel.com/o/\(name)/1) | | <relative-time datetime=\"\(at)\">then</relative-time> |"
        }
        let body = try [
            vercel([
                [
                    "name": "web",
                    "nextCommitStatus": "DEPLOYED",
                    "previewUrl": "web-git-x.vercel.app",
                    "inspectorUrl": "https://vercel.com/o/web/1",
                ],
                [
                    "name": "docs",
                    "nextCommitStatus": "BUILDING",
                    "previewUrl": "docs-git-x.vercel.app",
                    "inspectorUrl": "https://vercel.com/o/docs/2",
                ],
                [
                    "name": "api",
                    "nextCommitStatus": "FAILED",
                    "inspectorUrl": "https://vercel.com/o/api/3",
                ],
                ["name": "admin", "nextCommitStatus": "SKIPPED"],
            ]),
            row("web", "2026-11-19T10:00:00.000Z"),
            row("docs", "2026-11-19T10:01:00Z"),
        ].joined(separator: "\n")
        let bot = try one([post("vercel", body)])
        #expect(bot.projects == [
            BotProject(
                name: "web",
                status: .success,
                deploymentURL: URL(string: "https://web-git-x.vercel.app")!,
                logsURL: URL(string: "https://vercel.com/o/web/1/logs")!,
                date: ISO8601DateFormatter().date(from: "2026-11-19T10:00:00Z")
            ),
            BotProject(
                name: "docs",
                status: .pending,
                deploymentURL: URL(string: "https://docs-git-x.vercel.app")!,
                logsURL: URL(string: "https://vercel.com/o/docs/2/logs")!,
                date: ISO8601DateFormatter().date(from: "2026-11-19T10:01:00Z")
            ),
            BotProject(
                name: "api",
                status: .failure,
                deploymentURL: nil,
                logsURL: URL(string: "https://vercel.com/o/api/3/logs")!,
                date: nil
            ),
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
        #expect(ready.links == [BotLink(label: "feature/x", url: URL(string: "https://supabase.com/dashboard/project/xyz")!)])
        let warned = try one([post("supabase", branch("⚠️"))])
        #expect(warned.status == .warning)
        #expect(warned.text == "Preview branch has warnings: Migrations")
        #expect(try one([post("supabase", branch("❌"))]).text == "Preview branch failed: Migrations")
        #expect(try one([post("supabase", branch("⏳"))]).status == .pending)
    }
}

@Suite struct TesterArmyTests {
    private let marker = "<!-- ta:6ab618a3:exploration -->"
    private let dashboard = URL(string: "https://tester.army/dashboard/92f5/projects/6ab6/results?run=0f72")!
    private let recording = URL(string: "https://tester.army/api/shared-runs/74zd/recording")!

    private func run(_ verdict: String, _ rest: String) -> String {
        """
        [TesterArmy](https://tester.army/) is running exploration tests on this Pull Request.

        | Result | Dashboard | Duration | Commit | Updated (UTC) |
        | --- | --- | --- | --- | --- |
        | \(verdict) | [Open](\(dashboard)) | 48s | a839fb8 | Nov 12, 2026 4:41am |

        \(rest)

        <details>
        <summary><strong>Recording (1)</strong></summary>

        [![Test Recording](https://tester.army/recording-poster.png)](\(recording))

        </details>

        \(marker)
        """
    }

    @Test func countsTheStepsOfAPassingRun() throws {
        let bot = try one([
            post("testerarmy", run("✅", "### Summary\nAll 4 steps passed.\n\n### Planned Steps (4/4 completed)"))
        ])
        #expect(bot.status == .success)
        #expect(bot.text == "Passed all 4 steps")
        #expect(bot.links == [BotLink(label: "Results", url: dashboard), BotLink(label: "Recording", url: recording)])
    }

    @Test func namesTheStepAFailingRunStoppedAt() throws {
        let rest = "### Summary\nNavigation failed.\n\n### Planned Steps (2/4 completed)\n\n**Step 2: Navigate to /pipes**"
        let bot = try one([post("testerarmy", run("❌", rest))])
        #expect(bot.status == .failure)
        #expect(bot.text == "Failed at step 2 of 4: Navigate to /pipes")
    }

    @Test func warnsOfBlockedRunsAndAnExhaustedQuota() throws {
        let blocked = try one([post("testerarmy", run("🚧", "### 🚧 Blocked by environment\nNot a product failure."))])
        #expect(blocked.status == .warning)
        #expect(blocked.text == "Blocked by the environment")
        let quota = try one([post("testerarmy", "Your team has run out of test runs for this month.\n\n\(marker)")])
        #expect(quota.status == .warning)
        #expect(quota.text == "Skipped: out of test runs this month")
    }

    @Test func givesTheReasonForSkipping() throws {
        let body = """
            [TesterArmy](https://tester.army/) skipped tests on this Pull Request.

            | Result | Dashboard | Commit | Updated (UTC) |
            | --- | --- | --- | --- |
            | ⏭️ Skipped | [Open](\(dashboard)) | 30ee309 | Nov 11, 2026 5:09pm |

            ### Why tests were skipped
            The change to `validation.yml` does not affect the deployed web app.

            \(marker)
            """
        let bot = try one([post("testerarmy", body)])
        #expect(bot.status == .neutral)
        #expect(bot.text == "Skipped: The change to validation.yml does not affect the deployed web app")
        #expect(bot.links == [BotLink(label: "Results", url: dashboard)])
    }

    @Test func treatsARunWithoutAVerdictAsInProgress() throws {
        #expect(try one([post("testerarmy", run("⏳", ""))]).status == .pending)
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
    private func done(_ any: Bool, _ unresolved: Bool, oid: String = "665d4b0") -> String {
        #"{"commit_sha":"\#(oid)","status":"completed","has_any_findings":\#(any),"has_unresolved_findings":\#(unresolved)}"#
    }
    private let receipt = "<!-- codex-review-receipt:v1 -->\n\nCodex Review: Didn't find any major issues. :rocket:"
    private let suggestions =
        "<!-- codex-review-receipt:v1 -->\n\n### 💡 Codex Review\n\nHere are some automated review suggestions for this pull request."

    @Test func countsOpenFindingsFromTheReviewState() throws {
        let open = try one([post(codexLogin, summary(done(true, true)))], openFindings: 2)
        #expect(open.status == .warning)
        #expect(open.text == "Code review: 2 open findings")
        let resolved = try one([post(codexLogin, summary(done(true, false)))])
        #expect(resolved.text == "Code review: findings resolved")
        #expect(resolved.status == .neutral)
        let clean = try one([post(codexLogin, summary(done(false, false)))])
        #expect(clean.text == "Code review: no major issues")
        #expect(clean.status == .success)
        let unknown = try one([post(codexLogin, summary(#"{"commit_sha":"665d4b0","status":"completed"}"#))])
        #expect(unknown.text == "Code review: completed")
        #expect(unknown.status == .neutral)
        #expect(try one([post(codexLogin, summary(#"{"status":"in_progress"}"#))]).status == .pending)
    }

    @Test func addsTheSecurityReview() throws {
        #expect(
            try one([post(codexLogin, summary(done(false, false), security: done(true, true)))]).text
                == "Code review: no major issues · Security review: open findings")
        let mixedResolved = try one([post(codexLogin, summary(done(false, false), security: done(true, false)))])
        #expect(mixedResolved.text == "Code review: no major issues · Security review: findings resolved")
        #expect(mixedResolved.status == .neutral)
        let bothClean = try one([post(codexLogin, summary(done(false, false), security: done(false, false)))])
        #expect(bothClean.status == .success)
    }

    @Test func prefersTheReviewStateToNewerReceiptsAndKeepsReceiptsInTheTimeline() {
        let statePost = post(codexLogin, summary(done(true, true)), at: 0)
        let receiptPost = post(codexLogin, receipt, at: 10)
        let result = summarizeBots([statePost, receiptPost], openCodexFindings: 1)
        #expect(result.bots.map(\.text) == ["Code review: 1 open finding"])
        #expect(result.handled == [statePost.id])
    }

    private let head = "35552481ce762d3b34231c029e77d1700e50cd6c"
    private let cleanReceipt = post(codexLogin, """
        <!-- codex-review-receipt:v1 -->

        Codex Review: Didn't find any major issues. Nice work!

        **Reviewed commit:** `35552481ce`
        """, at: 32)
    private var resolvedCode: String { done(true, false, oid: head) }

    @Test func recognizesCleanRereviewWhenNewerSummaryRetainsResolvedFindings() throws {
        let state = post(codexLogin, summary(resolvedCode), at: 35)
        let old = post(codexLogin, suggestions, at: 0)
        let result = summarizeBots([state, cleanReceipt, old], openCodexFindings: 0)
        let bot = try #require(result.bots.first)
        #expect(bot.id == state.id)
        #expect(bot.status == .success)
        #expect(bot.text == "Code review: no major issues")
        #expect(bot.reviewedOids == [head])
        #expect(botReviewStatus(bot, headOid: head) == .success)
        #expect(botReviewStatus(bot, headOid: "149c39e8a2") == .neutral)
        #expect(result.handled == [state.id])
        #expect(try botReviewStatus(one([cleanReceipt]), headOid: head) == .success)
    }

    @Test func cleanReceiptOnlyConfirmsMatchingCompletedCodeReviewWithoutOpenFindings() throws {
        func status(_ code: String, security: String = #"{"status":null}"#, open: Int = 0) throws -> BotStatus {
            try one([cleanReceipt, post(codexLogin, summary(code, security: security))], openFindings: open).status
        }
        #expect(try status(done(true, false)) == .neutral)
        #expect(try status(resolvedCode, open: 1) == .neutral)
        #expect(try one([cleanReceipt], openFindings: 1).status == .warning)
        #expect(try one([post(codexLogin, receipt), post(codexLogin, summary(resolvedCode))]).status == .neutral)
        #expect(try status(done(true, true, oid: head)) == .warning)
        #expect(try status(resolvedCode.replacing("completed", with: "in_progress")) == .pending)
        #expect(try status(resolvedCode.replacing("completed", with: "failed")) == .failure)
        #expect(try status(resolvedCode, security: resolvedCode) == .neutral)
        #expect(try status(resolvedCode, security: #"{"status":"in_progress"}"#) == .pending)
        let newer = post(codexLogin, suggestions, at: 60)
        #expect(try one([newer, cleanReceipt, post(codexLogin, summary(resolvedCode))]).status == .neutral)
    }

    @Test func readsReceiptsOnTheirOwnLatestFirstWithoutHidingThem() throws {
        let result = summarizeBots(
            [post(codexLogin, suggestions, at: 0), post(codexLogin, receipt, at: 10)], openCodexFindings: 0)
        #expect(result.bots.map(\.text) == ["Code review: no major issues"])
        #expect(result.bots.map(\.status) == [.success])
        #expect(result.handled.isEmpty)
        #expect(try one([post(codexLogin, suggestions)], openFindings: 3).text == "Code review: 3 open findings")
        let resolvedReceipt = try one([post(codexLogin, suggestions)], openFindings: 0)
        #expect(resolvedReceipt.text == "Code review: findings resolved")
        #expect(resolvedReceipt.status == .neutral)
    }

    @Test func recordsReviewedCommitShasFromStateAndReceipts() throws {
        let fromState = try one([post(codexLogin, summary(done(false, false)))])
        #expect(fromState.reviewedOids == ["665d4b0"])

        let fromBoth = try one([
            post(
                codexLogin,
                summary(
                    done(false, false),
                    security: #"{"commit_sha":"999eeee","status":"completed","has_any_findings":false,"has_unresolved_findings":false}"#
                )
            )
        ])
        #expect(fromBoth.reviewedOids == ["665d4b0", "999eeee"])

        let fromReceipt = try one([
            BotPost(
                id: "r1", login: codexLogin, body: receipt, date: Date(timeIntervalSince1970: 10),
                commitOid: "abcdef1234567890")
        ])
        #expect(fromReceipt.reviewedOids == ["abcdef1234567890"])
    }

    @Test func leavesOtherCodexCommentsInTheActivity() {
        let result = summarizeBots(
            [post(codexLogin, "I've updated the PR to address the feedback.")], openCodexFindings: 0)
        #expect(result.handled.isEmpty)
    }
}

@Test func listsServicesInAFixedOrderAndIgnoresPeople() throws {
    let vercelPost = post("vercel", try vercel([["name": "web", "nextCommitStatus": "DEPLOYED"]]))
    let result = summarizeBots(
        [
            post(codexLogin, "<!-- codex-review-receipt:v1 -->\nCodex Review: Didn't find any major issues."),
            post("someone", "[vc]: #x:e30=\nlooks good"),
            vercelPost,
        ], openCodexFindings: 0)
    #expect(result.bots.map(\.name) == ["Vercel", "Codex"])
    #expect(result.handled == [vercelPost.id])
}

@Test func mapsKnownBotLoginsToFriendlyDisplayNames() {
    #expect(botDisplayName(codexLogin) == "Codex")
    #expect(botDisplayName(greptileLogin) == "Greptile")
    #expect(botDisplayName("vercel") == "Vercel")
    #expect(botDisplayName("someone") == nil)
}

@Suite struct GreptileBotTests {
    private func greptileSummary(score: Int, sha: String = "3ebe815041b2b9b9b4dffed1a590ecd17cecf653") -> String {
        """
        <!-- greptile_summary -->

        <h2>Confidence Score: \(score)/5<a href="https://app.greptile.com/-/switch-tenant?tenant=regbase&amp;next=%2Fregbase%2Fregbase-research%2Fpull%2F1682"><picture><img alt="View in Greptile" src="https://example.com/badge.svg"></picture></a></h2>

        **[Low impact]** This PR appears safe to merge.

        <!-- greptile_confidence_score:\(score) -->

        <sub>Reviews (1) · Last reviewed commit: ["Remove unused dep"](https://github.com/regbase/regbase-research/commit/\(sha)) · [Reviewed by Greptile v5](https://www.greptile.com/)</sub>
        """
    }

    @Test func readsConfidenceScoreThumbsUpCommitAndLink() throws {
        let comment = post(greptileLogin, greptileSummary(score: 5))
        let thumbsOnly = summarizeBots(
            [comment], openCodexFindings: 0, openGreptileFindings: 0, greptileApproved: false, greptileThumbsUp: true)
        let bot = try #require(thumbsOnly.bots.first)
        #expect(bot.name == "Greptile")
        #expect(bot.status == .neutral)
        #expect(bot.text == "👍 5/5 Confidence")
        #expect(bot.reviewedOids == ["3ebe815041b2b9b9b4dffed1a590ecd17cecf653"])
        #expect(bot.links.map(\.label) == ["View in Greptile"])
        #expect(
            bot.links.first?.url.absoluteString
                == "https://app.greptile.com/-/switch-tenant?tenant=regbase&next=%2Fregbase%2Fregbase-research%2Fpull%2F1682"
        )
        #expect(thumbsOnly.handled.isEmpty)

        // When Greptile formally approved, show checkmark (.success) and omit redundant 👍.
        let approved = summarizeBots(
            [comment], openCodexFindings: 0, openGreptileFindings: 0, greptileApproved: true, greptileThumbsUp: true)
        #expect(approved.bots.first?.status == .success)
        #expect(approved.bots.first?.text == "5/5 Confidence")
    }

    @Test func warnsOnOpenFindingsOrLowConfidence() throws {
        let withFinding = summarizeBots(
            [post(greptileLogin, greptileSummary(score: 4))],
            openCodexFindings: 0,
            openGreptileFindings: 1,
            greptileThumbsUp: true
        )
        #expect(withFinding.bots.first?.status == .warning)
        #expect(withFinding.bots.first?.text == "4/5 Confidence · 1 open finding")

        let lowScore = summarizeBots(
            [post(greptileLogin, greptileSummary(score: 3))],
            openCodexFindings: 0,
            openGreptileFindings: 0,
            greptileThumbsUp: false
        )
        #expect(lowScore.bots.first?.status == .warning)
        #expect(lowScore.bots.first?.text == "3/5 Confidence")
    }

    @Test func synthesizesGreptileSummaryWhenOnlyThumbsUpReactionExists() throws {
        let result = summarizeBots([], openCodexFindings: 0, openGreptileFindings: 0, greptileThumbsUp: true)
        let bot = try #require(result.bots.first)
        #expect(bot.name == "Greptile")
        #expect(bot.status == .neutral)
        #expect(bot.text == "👍")
    }
}
