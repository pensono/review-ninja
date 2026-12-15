import Foundation

/// Parses and formats `mcp://` preview browser URLs.
///
/// Supported forms:
/// - `mcp://4cae4d.research.localhost/` or `mcp://4cae4d.research.localhost/api/mcp` -> preview HTTP(S) target
/// - `mcp://https://4cae4d.research.localhost/api/mcp` -> explicit HTTP(S) scheme target
/// - `mcp://fx/<name>` -> configured `fx` server
/// - `mcp://servers` (or `mcp://`) -> auto-discover branch previews and configured `fx` servers
public enum MCPURL: Equatable, Sendable {
    case servers
    case configured(String)
    case preview(URL)

    public static let serversURL = URL(string: "mcp://servers")!

    public static func isMCP(_ url: URL?) -> Bool {
        url?.scheme?.lowercased() == "mcp"
    }

    /// Normalizes text entered in the browser address bar when it uses the `mcp://` scheme.
    public static func normalizeAddress(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("mcp://") else { return nil }
        let rest = String(trimmed.dropFirst(6)).trimmingCharacters(in: .whitespacesAndNewlines)
        if rest.isEmpty || rest == "/" || rest.lowercased() == "servers" || rest.lowercased() == "servers/" {
            return serversURL
        }
        if rest.lowercased().hasPrefix("fx/") {
            let name = String(rest.dropFirst(3)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard name.wholeMatch(of: /[a-zA-Z0-9_][a-zA-Z0-9_.-]*/) != nil else { return nil }
            return URL(string: "mcp://fx/\(name)")
        }
        // Accept both `mcp://https://host/path` and `mcp://host/path`.
        if rest.lowercased().hasPrefix("https://") || rest.lowercased().hasPrefix("http://") {
            guard let inner = URL(string: rest), let host = inner.host(), !host.isEmpty else { return nil }
            return from(inner)
        }
        guard let url = URL(string: "mcp://\(rest)"), let host = url.host(), !host.isEmpty else { return nil }
        return url
    }

    /// Parses an `mcp://` URL into its target (preview endpoint, configured `fx` server, or server picker).
    public static func parse(_ url: URL) -> MCPURL? {
        guard isMCP(url) else { return nil }
        let raw = url.absoluteString
        let rest = String(raw.dropFirst(6))
        if rest.isEmpty || rest == "/" || rest.lowercased() == "servers" || rest.lowercased() == "servers/" {
            return .servers
        }
        if rest.lowercased().hasPrefix("https://") || rest.lowercased().hasPrefix("http://") {
            guard let inner = URL(string: rest), let server = FXPreview.Server.preview(inner),
                  let resolved = URL(string: server.name)
            else { return nil }
            return .preview(resolved)
        }
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = parts.host?.lowercased(), !host.isEmpty
        else { return .servers }
        if host == "servers" { return .servers }
        if host == "fx" {
            let name = parts.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard name.wholeMatch(of: /[a-zA-Z0-9_][a-zA-Z0-9_.-]*/) != nil else { return .servers }
            return .configured(name)
        }
        let defaultScheme = (host == "localhost" || host == "127.0.0.1" || host == "::1") ? "http" : "https"
        parts.scheme = defaultScheme
        if parts.path.isEmpty { parts.path = "/" }
        parts.query = nil
        parts.fragment = nil
        guard let candidate = parts.url else { return nil }
        if let server = FXPreview.Server.preview(candidate), let resolved = URL(string: server.name) {
            return .preview(resolved)
        }
        return .preview(candidate)
    }

    /// Builds an `mcp://` URL for an existing preview browser URL, or `mcp://servers` when none matches.
    public static func from(_ url: URL?, pages: [PreviewPage] = []) -> URL {
        if let url, isMCP(url) { return url }
        if let target = FXPreview.Server.browserTarget(url, pages: pages),
           let targetURL = URL(string: target.name) {
            return previewURL(for: targetURL)
        }
        if let url, let target = FXPreview.Server.preview(url),
           let targetURL = URL(string: target.name) {
            return previewURL(for: targetURL)
        }
        if let first = FXPreview.Server.previews(pages).first,
           let targetURL = URL(string: first.name) {
            return previewURL(for: targetURL)
        }
        return serversURL
    }

    public static func configuredURL(name: String) -> URL {
        URL(string: "mcp://fx/\(name)") ?? serversURL
    }

    public static func previewURL(for httpURL: URL) -> URL {
        guard var parts = URLComponents(url: httpURL, resolvingAgainstBaseURL: false) else {
            return serversURL
        }
        parts.scheme = "mcp"
        parts.query = nil
        parts.fragment = nil
        if parts.path.isEmpty { parts.path = "/" }
        return parts.url ?? serversURL
    }

    /// Human-readable tab title for an `mcp://` URL.
    public static func title(for url: URL) -> String {
        switch parse(url) {
        case .servers, .none:
            return "MCP"
        case .configured(let name):
            return "MCP · \(name)"
        case .preview(let target):
            let host = target.host() ?? target.absoluteString
            let path = target.path(percentEncoded: false)
            if !path.isEmpty, path != "/" {
                return "MCP · \(host)\(path)"
            }
            return "MCP · \(host)"
        }
    }
}
