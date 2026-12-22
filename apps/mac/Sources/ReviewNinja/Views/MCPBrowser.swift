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

    private static let deploymentProtectionCookieNames: Set<String> = [
        "_vercel_jwt",
        "x-vercel-protection-bypass",
    ]

    /// Loads the preview origin in `webView` (if not already on that origin) and waits for any SSO redirect
    /// (such as Vercel Deployment Protection `sso-api` → `_vercel_jwt`) to settle.
    static func warmUpPreview(
        in webView: WKWebView,
        origin: URL,
        triggerLoad: () -> Void,
        timeoutSeconds: Double = 8.0
    ) async {
        func isOnOrigin(_ url: URL?) -> Bool {
            guard let url else { return false }
            return url.scheme?.lowercased() == origin.scheme?.lowercased()
                && url.host?.lowercased() == origin.host?.lowercased()
                && url.port == origin.port
        }
        if !webView.isLoading && isOnOrigin(webView.url) {
            return
        }
        if webView.url == nil && !webView.isLoading {
            triggerLoad()
        }
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        var idleOffOriginSince: Date?
        while Date() < deadline {
            if Task.isCancelled { return }
            let loading = webView.isLoading
            let current = webView.url
            if !loading && isOnOrigin(current) {
                return
            }
            if !loading, current != nil, !isOnOrigin(current) {
                // Allow a brief grace window for client-side / SSO redirects before concluding an interactive login page is shown.
                let now = Date()
                if let since = idleOffOriginSince {
                    if now.timeIntervalSince(since) >= 0.8 { return }
                } else {
                    idleOffOriginSince = now
                }
            } else {
                idleOffOriginSince = nil
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    /// Reads Vercel Deployment Protection cookies (e.g. `_vercel_jwt`) for `endpoint` from the shared WebKit store
    /// so native OAuth discovery, DCR, and token exchange can authenticate through Deployment Protection.
    static func deploymentProtectionCookies(for endpoint: URL) async -> [HTTPCookie] {
        guard let host = endpoint.host?.lowercased() else { return [] }
        let all = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
        let now = Date()
        return all.filter { cookie in
            guard deploymentProtectionCookieNames.contains(cookie.name) else { return false }
            if let expires = cookie.expiresDate, expires <= now { return false }
            let domain = cookie.domain.lowercased()
            if domain.hasPrefix(".") {
                let suffix = String(domain.dropFirst())
                return host == suffix || host.hasSuffix(domain)
            }
            return host == domain
        }
    }

    /// Formats Deployment Protection cookies as a `Cookie` request header for `fx` (`mcp.json` / ACP).
    static func deploymentProtectionHeaders(for endpoint: URL) async -> [(name: String, value: String)] {
        let cookies = await deploymentProtectionCookies(for: endpoint)
        guard !cookies.isEmpty else { return [] }
        let value = cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
        return [("Cookie", value)]
    }

    /// Runs MCP OAuth discovery (`browserOAuthDiscover`) inside the preview `WKWebView` so same-origin
    /// session/Deployment Protection cookies are included and cross-origin CORS errors are reported directly.
    static func detectOAuthInWebView(
        _ webView: WKWebView,
        currentURL: URL?,
        isLoading: Bool,
        hasFailure: Bool,
        endpoint: URL
    ) async throws -> FXPreview.OAuthDiscoveryReport {
        let loadedURL = webView.url
        let sameOrigin = !isLoading && !hasFailure && loadedURL.map {
            $0.scheme?.lowercased() == endpoint.scheme?.lowercased()
                && $0.host?.lowercased() == endpoint.host?.lowercased()
                && $0.port == endpoint.port
        } == true
        guard sameOrigin else {
            let detail: String
            if isLoading {
                detail = "Preview tab is still loading."
            } else if let loadedURL {
                let host = loadedURL.host ?? loadedURL.absoluteString
                detail = "Preview tab is currently on \(host) — open the preview site and sign in first."
            } else if currentURL != nil {
                detail = "Preview tab hasn't been loaded yet — switch to the preview tab to load and sign in first."
            } else {
                detail = "No preview tab is open for \(endpoint.host ?? endpoint.absoluteString)."
            }
            return FXPreview.OAuthDiscoveryReport(metadata: nil, attempts: [
                FXPreview.OAuthProbeAttempt(
                    step: "probe", method: "GET", url: endpoint.absoluteString, source: "browser",
                    outcome: "error", detail: detail
                )
            ])
        }
        let source = try loadBrowserScript()
        let script = source.replacingOccurrences(of: "export async function", with: "async function") + """

            try {
                const report = await browserOAuthDiscover(endpoint, true);
                return JSON.stringify(report);
            }
            catch (error) {
                return JSON.stringify({
                    metadata: null,
                    attempts: [{
                        step: "probe", method: "GET", url: endpoint, source: "browser",
                        outcome: "error", detail: String(error && error.message ? error.message : error)
                    }]
                });
            }
            """
        let result = try await webView.callAsyncJavaScript(
            script, arguments: ["endpoint": endpoint.absoluteString],
            in: nil, contentWorld: .defaultClient)
        guard let json = result as? String else {
            throw BrowserError("No browser response during OAuth discovery.")
        }
        return try JSONDecoder().decode(FXPreview.OAuthDiscoveryReport.self, from: Data(json.utf8))
    }

    private static func loadBrowserScript() throws -> String {
        var scriptURL = Bundle.main.url(forResource: "browser-mcp", withExtension: "js")
        #if DEBUG
        if scriptURL == nil {
            scriptURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .appendingPathComponent("../../../../web/src/lib/browser-mcp.js").standardizedFileURL
        }
        #endif
        guard let scriptURL else { throw BrowserError("Browser MCP support is missing from this build.") }
        return try String(contentsOf: scriptURL, encoding: .utf8)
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
        let source = try loadBrowserScript()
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
