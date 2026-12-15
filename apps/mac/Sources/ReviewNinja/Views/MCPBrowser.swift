import Foundation
import ReviewCore
import WebKit

/// A first-party page for site sign-in. It uses the same WebKit store as the preview
/// tabs but is never included in their saved URLs (which could include redirects).
@MainActor
final class MCPBrowser {
    let browser: PreviewBrowser
    let endpoint: URL
    private let discover: Bool

    init(endpoint: URL, initialURL: URL? = nil, discover: Bool, downloads: PreviewDownloads) {
        self.endpoint = endpoint
        self.discover = discover
        let startURL = initialURL ?? URL(string: "/", relativeTo: endpoint)!.absoluteURL
        browser = PreviewBrowser(url: startURL, downloads: downloads)
    }

    var canReconnect: Bool {
        guard !browser.isLoading, browser.failure == nil, let url = browser.url else { return false }
        return url.scheme == endpoint.scheme && url.host == endpoint.host && url.port == endpoint.port
    }

    func inspect() async throws -> FXPreview.Inspection {
        try await Self.runInWebView(
            browser.webView,
            currentURL: browser.url,
            isLoading: browser.isLoading,
            hasFailure: browser.failure != nil,
            endpoint: endpoint,
            discover: discover
        )
    }

    func call(endpoint: URL, tool: String, arguments: String) async throws -> FXPreview.Answer {
        try await Self.callInWebView(
            browser.webView,
            currentURL: browser.url,
            isLoading: browser.isLoading,
            hasFailure: browser.failure != nil,
            endpoint: endpoint,
            tool: tool,
            arguments: arguments
        )
    }

    static func runInWebView(
        _ webView: WKWebView,
        currentURL: URL?,
        isLoading: Bool,
        hasFailure: Bool,
        endpoint: URL,
        discover: Bool
    ) async throws -> FXPreview.Inspection {
        try await request(
            in: webView,
            currentURL: currentURL,
            isLoading: isLoading,
            hasFailure: hasFailure,
            endpoint: endpoint,
            discover: discover,
            call: nil
        )
    }

    static func callInWebView(
        _ webView: WKWebView,
        currentURL: URL?,
        isLoading: Bool,
        hasFailure: Bool,
        endpoint: URL,
        tool: String,
        arguments: String
    ) async throws -> FXPreview.Answer {
        guard let params = try JSONSerialization.jsonObject(with: Data(arguments.utf8)) as? [String: Any] else {
            throw BrowserError("Tool arguments must be a JSON object.")
        }
        return try await request(
            in: webView,
            currentURL: currentURL,
            isLoading: isLoading,
            hasFailure: hasFailure,
            endpoint: endpoint,
            discover: false,
            call: ["name": tool, "arguments": params]
        )
    }

    struct BrowserError: LocalizedError {
        let message: String
        let needsLogin: Bool
        init(_ message: String, needsLogin: Bool = false) {
            self.message = message
            self.needsLogin = needsLogin
        }
        var errorDescription: String? { message }
    }

    private static func request<T: Decodable>(
        in webView: WKWebView,
        currentURL: URL?,
        isLoading: Bool,
        hasFailure: Bool,
        endpoint: URL,
        discover: Bool,
        call: [String: Any]?
    ) async throws -> T {
        let sameOrigin = !isLoading && !hasFailure && currentURL.map {
            $0.scheme == endpoint.scheme && $0.host == endpoint.host && $0.port == endpoint.port
        } == true
        guard sameOrigin else { throw BrowserError("Finish signing in and return to the preview site.") }
        var scriptURL = Bundle.main.url(forResource: "browser-mcp", withExtension: "js")
        #if DEBUG
        if scriptURL == nil {
            scriptURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .appendingPathComponent("../../../../web/src/lib/browser-mcp.js").standardizedFileURL
        }
        #endif
        guard let scriptURL else { throw BrowserError("Browser MCP support is missing from this build.") }
        let source = try String(contentsOf: scriptURL, encoding: .utf8)
        let script = source.replacingOccurrences(of: "export async function", with: "async function") + """

            try {
                const result = await browserMcp(endpoint, call, true, discover);
                return JSON.stringify(call ? { final_output: result.text, tool_calls: result.calls } : result);
            }
            catch (error) { return { failure: String(error.message), needsLogin: error.status === 401 }; }
            """
        let result = try await webView.callAsyncJavaScript(
            script, arguments: ["endpoint": endpoint.absoluteString, "call": (call as Any?) ?? NSNull(), "discover": discover],
            in: nil, contentWorld: .defaultClient)
        if let failure = result as? [String: Any], let message = failure["failure"] as? String {
            throw BrowserError(message, needsLogin: failure["needsLogin"] as? Bool == true)
        }
        guard let json = result as? String else { throw BrowserError("No browser response.") }
        return try JSONDecoder().decode(T.self, from: Data(json.utf8))
    }
}
