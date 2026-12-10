import Foundation
import Testing

@testable import ReviewCore

@Suite("AgentSessions")
struct AgentSessionsTests {
    @Test("extracts Cursor Open in Web HTML picture badge and ignores cursor:// deeplink and badge SVG")
    func extractsCursorHTMLBadge() {
        let body = """
            Implemented the new dark mode toggle.

            ---
            <a href="https://cursor.com/background-agent?bcId=bc-abc123&amp;source=pr"><picture><source media="(prefers-color-scheme: dark)" srcset="https://cursor.com/open-in-web-dark.svg"><img alt="Open in Web" src="https://cursor.com/open-in-web.svg"></picture></a>
            <a href="cursor://anysphere.cursor-deeplink/background-agent?bcId=bc-abc123"><img alt="Open in Cursor" src="https://cursor.com/open-in-cursor.svg"></a>
            """

        let links = agentSessionLinks(description: body)
        #expect(links.count == 1)
        #expect(links[0].provider == "Cursor")
        #expect(links[0].label == "Cursor")
        #expect(links[0].url.absoluteString == "https://cursor.com/background-agent?bcId=bc-abc123&source=pr")
    }

    @Test("extracts Cursor Markdown image and text links across /agents URL shapes")
    func extractsCursorMarkdownLinks() {
        let body = """
            [![Open in Web](https://cursor.com/open-in-web.svg)](https://cursor.com/agents?id=bc-111)
            Also see [Follow-up run](https://cursor.com/agents/bc-222) and https://cursor.com/agents?selectedBcId=bc-333.
            """

        let links = agentSessionLinks(description: body)
        #expect(links.map(\.provider) == ["Cursor", "Cursor", "Cursor"])
        #expect(links.map(\.label) == ["Cursor", "Follow-up run", "Cursor"])
        #expect(
            links.map(\.url.absoluteString) == [
                "https://cursor.com/agents?id=bc-111",
                "https://cursor.com/agents/bc-222",
                "https://cursor.com/agents?selectedBcId=bc-333",
            ]
        )
    }

    @Test("recognizes Claude, Codex, Devin, Factory, Amp, Jules, v0, and Copilot web sessions")
    func recognizesMultipleProviders() {
        let body = """
            - https://claude.ai/code/session_01ABC
            - https://chatgpt.com/codex/tasks/task_123
            - https://app.devin.ai/sessions/abc123
            - https://app.factory.ai/sessions/fac_99
            - https://ampcode.com/threads/T-123
            - https://jules.google.com/task/42
            - https://v0.app/chat/chat_77
            - https://github.com/copilot/tasks/task_88
            """

        let links = agentSessionLinks(description: body)
        #expect(links.map(\.provider) == ["Claude", "Codex", "Devin", "Factory", "Amp", "Jules", "v0", "Copilot"])
    }

    @Test("prioritizes description over comments, deduplicates, and ignores non-session or preview links")
    func prioritizesAndFiltersNoise() {
        let body = """
            Check out https://cursor.com/agents for docs.
            [Open in Web](https://my-pr-123.vercel.app)
            [Open in Web](https://cursor.com/agents?id=bc-primary)
            """
        let comments = [
            "[Open in Web](https://cursor.com/agents?id=bc-primary)",
            "[Open in Web](https://agents.internal.acme.dev/runs/42)",
        ]

        let links = agentSessionLinks(description: body, comments: comments)
        #expect(links.count == 2)
        #expect(links[0].provider == "Cursor")
        #expect(links[0].url.absoluteString == "https://cursor.com/agents?id=bc-primary")
        #expect(links[1].provider == "Agent")
        #expect(links[1].url.absoluteString == "https://agents.internal.acme.dev/runs/42")
    }

    @Test("ignores Codex review bot settings links and Made with Cursor footers")
    func ignoresCodexSettingsAndCursorMarketingLinks() {
        let body = """
            ## Summary
            Fix snapshot streaming.

            Made with [Cursor](https://cursor.com)
            """
        let codexBotComment = """
            [Your team has set up Codex to review pull requests in this repo](https://chatgpt.com/codex/cloud/settings/general).
            """

        let links = agentSessionLinks(description: body, comments: [codexBotComment])
        #expect(links.isEmpty)
    }

    @Test("matches real Cursor PR footer with /agents/<bc-id> and ignores View Automation link")
    func matchesRealCursorPRFooter() {
        let body = """
            <a href="https://cursor.com/agents/bc-2f69704f-abd6-44fc-aa5f-4aa965ab2cef?cursor_ref=pr_footer&cursor_cta=open_in_web"><picture><source media="(prefers-color-scheme: dark)" srcset="https://cursor.com/assets/images/open-in-web-dark.png"><img alt="Open in Web" src="https://cursor.com/assets/images/open-in-web-dark.png"></picture></a>&nbsp;<a href="https://cursor.com/automations/7c12a7af-86d1-11f1-a7d1-d6b4613131ce"><picture><img alt="View Automation" src="https://cursor.com/assets/images/view-automation-dark.png"></picture></a>
            """

        let links = agentSessionLinks(description: body)
        #expect(links.count == 1)
        #expect(links[0].provider == "Cursor")
        #expect(links[0].label == "Cursor")
        #expect(
            links[0].url.absoluteString
                == "https://cursor.com/agents/bc-2f69704f-abd6-44fc-aa5f-4aa965ab2cef?cursor_ref=pr_footer&cursor_cta=open_in_web"
        )
    }
}
