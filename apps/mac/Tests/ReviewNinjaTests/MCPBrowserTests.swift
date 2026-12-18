import AppKit
import Testing
import WebKit

@testable import ReviewNinja

@MainActor
@Suite(.serialized)
struct MCPBrowserTests {
    private func waitUntil(
        timeout: Duration = .seconds(25),
        condition: () async -> Bool
    ) async throws -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if await condition() { return true }
            try await Task.sleep(for: .milliseconds(25))
        }
        return await condition()
    }

    @Test("WebKit can reconnect after a 401 and return a tool result in the isolated client world")
    func reconnect() async throws {
        _ = NSApplication.shared
        let root = URL(string: "https://fixture.invalid/")!
        let endpoint = root.appendingPathComponent("mcp")
        let site = MCPBrowser(endpoint: endpoint, discover: false, downloads: PreviewDownloads())
        defer { site.browser.tearDown() }
        let webView = site.browser.webView
        webView.loadHTMLString("<title>MCP fixture</title>", baseURL: root)
        let ready = try await waitUntil {
            guard site.canReconnect else { return false }
            let href = try? await webView.evaluateJavaScript("location.href") as? String
            return href == root.absoluteString
        }
        try #require(ready && site.canReconnect)
        _ = try await webView.callAsyncJavaScript("""
            window.fetch = async (url, options) => {
                if (options.credentials !== "same-origin") throw new Error("Expected first-party request");
                if (!window.signedIn) return new Response(null, { status: 401 });
                const {id, method, params} = JSON.parse(options.body);
                if (!id) return new Response(null, { status: 202 });
                const result = method === "initialize" ? {protocolVersion: "2025-06-18", capabilities: {tools: {}}}
                    : method === "tools/list" ? {tools: [{name: "echo"}]} : {content: [params.arguments]};
                return Response.json({jsonrpc: "2.0", id, result});
            };
            """, in: nil, contentWorld: .defaultClient)
        do {
            _ = try await site.inspect()
            Issue.record("Expected a sign-in challenge")
        } catch let error as MCPBrowser.BrowserError {
            try #require(error.needsLogin, "\(error.message)")
        }
        _ = try await webView.callAsyncJavaScript("window.signedIn = true;", in: nil, contentWorld: .defaultClient)
        let inspection = try await site.inspect()
        #expect(inspection.usesBrowser && inspection.tools.first?.name == "echo")
        let answer = try await site.call(endpoint: endpoint, tool: "echo", arguments: #"{"text":"hello"}"#)
        #expect(answer.calls.first?.name == "echo")
        #expect(answer.text.contains("hello"))
    }

    @Test("mcp:// scheme loads the embedded MCP page and rejects external origins from calling the bridge")
    func mcpSchemeAndBridgeOriginGuard() async throws {
        _ = NSApplication.shared
        let mcpURL = URL(string: "mcp://4cae4d.research.localhost/api/mcp")!
        let browser = PreviewBrowser(url: mcpURL, downloads: PreviewDownloads())
        defer { browser.tearDown() }
        browser.start()
        let mcpReady = try await waitUntil {
            guard !browser.isLoading, browser.webView.url?.absoluteString == mcpURL.absoluteString else { return false }
            let proto = try? await browser.webView.evaluateJavaScript("location.protocol") as? String
            return proto == "mcp:"
        }
        try #require(mcpReady)
        #expect(browser.webView.url?.absoluteString == mcpURL.absoluteString)
        let initReply = try await browser.webView.callAsyncJavaScript(
            "return await window.webkit.messageHandlers.reviewNinjaMcp.postMessage({ action: 'init' });",
            arguments: [:],
            in: nil,
            contentWorld: .page
        ) as? [String: Any]
        #expect((initReply?["url"] as? String) == mcpURL.absoluteString)

        // An https:// page must never be allowed to call the native fx bridge.
        let external = PreviewBrowser(url: URL(string: "https://untrusted.invalid/")!, downloads: PreviewDownloads())
        defer { external.tearDown() }
        external.webView.loadHTMLString("<title>External</title>", baseURL: URL(string: "https://untrusted.invalid/")!)
        let externalReady = try await waitUntil {
            guard !external.isLoading else { return false }
            let proto = try? await external.webView.evaluateJavaScript("location.protocol") as? String
            return proto == "https:"
        }
        try #require(externalReady)
        let rejected = try await external.webView.callAsyncJavaScript(
            """
            try {
              await window.webkit.messageHandlers.reviewNinjaMcp.postMessage({ action: 'list' });
              return 'allowed';
            } catch (err) {
              return String(err);
            }
            """,
            arguments: [:],
            in: nil,
            contentWorld: .page
        ) as? String
        #expect(rejected?.contains("Forbidden") == true)
    }

    @Test("PreviewBrowser implements WKUIDelegate file open panel and configures NSOpenPanel")
    func fileOpenPanelSupport() {
        _ = NSApplication.shared
        let browser = PreviewBrowser(url: URL(string: "https://example.invalid/")!, downloads: PreviewDownloads())
        defer { browser.tearDown() }
        let openPanelSelector = #selector(
            WKUIDelegate.webView(_:runOpenPanelWith:initiatedByFrame:completionHandler:)
        )
        #expect(browser.responds(to: openPanelSelector))

        let singleFile = PreviewBrowser.makeOpenPanel(allowsMultipleSelection: false, allowsDirectories: false)
        #expect(!singleFile.allowsMultipleSelection)
        #expect(singleFile.canChooseFiles)
        #expect(!singleFile.canChooseDirectories)

        let multiFile = PreviewBrowser.makeOpenPanel(allowsMultipleSelection: true, allowsDirectories: false)
        #expect(multiFile.allowsMultipleSelection)
        #expect(multiFile.canChooseFiles)
        #expect(!multiFile.canChooseDirectories)

        let directory = PreviewBrowser.makeOpenPanel(allowsMultipleSelection: false, allowsDirectories: true)
        #expect(!directory.allowsMultipleSelection)
        #expect(!directory.canChooseFiles)
        #expect(directory.canChooseDirectories)
    }

    @Test("PreviewTabs closes others, tabs to the left, and tabs to the right while preserving active tab")
    func closeTabRanges() {
        _ = NSApplication.shared
        let urls = (0..<5).map { URL(string: "https://example.invalid/\($0)")! }
        let makeTabs = { (active: Int) in
            PreviewTabs(urls: urls, active: active, home: urls[0], downloads: PreviewDownloads())
        }

        // Close tabs to the left when active tab survives
        let leftSurviving = makeTabs(3)
        defer { leftSurviving.tearDown() }
        leftSurviving.closeToLeft(2)
        #expect(leftSurviving.browsers.compactMap(\.url) == Array(urls[2...]))
        #expect(leftSurviving.active == 1)
        #expect(leftSurviving.current.url == urls[3])

        // Close tabs to the left when active tab was closed
        let leftClosedActive = makeTabs(0)
        defer { leftClosedActive.tearDown() }
        leftClosedActive.closeToLeft(2)
        #expect(leftClosedActive.browsers.compactMap(\.url) == Array(urls[2...]))
        #expect(leftClosedActive.active == 0)
        #expect(leftClosedActive.current.url == urls[2])

        // Boundary no-op: closeToLeft(0)
        leftClosedActive.closeToLeft(0)
        #expect(leftClosedActive.browsers.count == 3)

        // Close tabs to the right when active tab survives
        let rightSurviving = makeTabs(1)
        defer { rightSurviving.tearDown() }
        rightSurviving.closeToRight(2)
        #expect(rightSurviving.browsers.compactMap(\.url) == Array(urls[...2]))
        #expect(rightSurviving.active == 1)
        #expect(rightSurviving.current.url == urls[1])

        // Close tabs to the right when active tab was closed
        let rightClosedActive = makeTabs(4)
        defer { rightClosedActive.tearDown() }
        rightClosedActive.closeToRight(2)
        #expect(rightClosedActive.browsers.compactMap(\.url) == Array(urls[...2]))
        #expect(rightClosedActive.active == 2)
        #expect(rightClosedActive.current.url == urls[2])

        // Boundary no-op: closeToRight(last)
        rightClosedActive.closeToRight(2)
        #expect(rightClosedActive.browsers.count == 3)

        // Close other tabs
        let others = makeTabs(0)
        defer { others.tearDown() }
        others.closeOthers(3)
        #expect(others.browsers.compactMap(\.url) == [urls[3]])
        #expect(others.active == 0)
        #expect(others.current.url == urls[3])

        // Boundary no-op when only 1 tab remains
        others.closeOthers(0)
        #expect(others.browsers.count == 1)
    }

    @Test("Popup windows open as split sub-tabs, swap with main tab, and close cleanly")
    func popupSubTabs() {
        _ = NSApplication.shared
        let mainURL = URL(string: "https://example.invalid/app")!
        let popupURL1 = URL(string: "https://auth.example.invalid/login")!
        let popupURL2 = URL(string: "https://auth.example.invalid/mfa")!
        let tabs = PreviewTabs(urls: [mainURL], active: 0, home: mainURL, downloads: PreviewDownloads())
        defer { tabs.tearDown() }

        let root = tabs.activeRoot
        #expect(root.popups.isEmpty)
        #expect(tabs.current === root)

        // Opening a popup splits the tab and displays the popup full-screen
        let config1 = WKWebViewConfiguration()
        config1.userContentController = root.webView.configuration.userContentController
        let popup1 = root.openPopup(configuration: config1, initialURL: popupURL1)
        #expect(popup1.isPopup)
        #expect(root.popups.count == 1)
        #expect(root.activePopupIndex == 0)
        #expect(tabs.current === popup1)
        #expect(tabs.current.url == popupURL1)

        // Swapping back to main keeps the popup alive in memory
        tabs.selectMain(at: 0)
        #expect(root.activePopupIndex == nil)
        #expect(tabs.current === root)
        #expect(root.popups.count == 1)

        // Swapping back to the popup displays it again
        tabs.selectPopup(0, in: 0)
        #expect(tabs.current === popup1)

        // Nested popup opened from a popup attaches to the same root tab
        let config2 = WKWebViewConfiguration()
        config2.userContentController = root.webView.configuration.userContentController
        let popup2 = popup1.onOpenPopup?(config2, popupURL2)
        #expect(popup2 != nil)
        #expect(root.popups.count == 2)
        #expect(root.activePopupIndex == 1)
        #expect(tabs.current === popup2)

        // window.close() via webViewDidClose closes just that popup and falls back cleanly
        popup2?.webViewDidClose(popup2!.webView)
        #expect(root.popups.count == 1)
        #expect(root.activePopupIndex == 0)
        #expect(tabs.current === popup1)

        // Closing the active popup (⌘W) returns to the main tab and removes the split
        #expect(root.closeActivePopup())
        #expect(root.popups.isEmpty)
        #expect(root.activePopupIndex == nil)
        #expect(tabs.current === root)
        #expect(!root.closeActivePopup())
    }
}
