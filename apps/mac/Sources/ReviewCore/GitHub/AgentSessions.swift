import Foundation

/// A web UI link for an AI coding agent session that created or worked on a pull request
/// (such as Cursor's "Open in Web" link, Claude Code on the web, Codex, Devin, etc.).
public struct AgentSessionLink: Equatable, Hashable, Sendable {
    public var provider: String
    public var label: String
    public var url: URL

    public init(provider: String, label: String, url: URL) {
        self.provider = provider
        self.label = label
        self.url = url
    }
}

/// Extracts web agent session links from a pull request description and its comments,
/// preserving priority (description first, then comments) and deduplicating by URL.
public func agentSessionLinks(description: String, comments: [String] = []) -> [AgentSessionLink] {
    var result: [AgentSessionLink] = []
    var seen = Set<String>()

    for source in [description] + comments {
        guard !source.isEmpty else { continue }
        for candidate in extractCandidateLinks(in: source) {
            guard let url = normalizedAgentURL(candidate.url) else { continue }
            guard let match = matchAgentSession(url: url, label: candidate.label) else { continue }
            let key = dedupeKey(for: url)
            guard seen.insert(key).inserted else { continue }
            result.append(match)
        }
    }

    return result
}

private struct CandidateLink {
    let url: String
    let label: String?
}

private func extractCandidateLinks(in markdown: String) -> [CandidateLink] {
    var found: [CandidateLink] = []

    func cleanedLabel(_ raw: Substring?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw
            .replacing(#/<[^>]+>/#, with: " ")
            .replacing(#/\s+/#, with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    // 1. Markdown image links: [![Open in Web](https://.../badge.svg)](https://cursor.com/agents?id=...)
    for match in markdown.matches(of: #/\[!\[([^\]]*)\]\([^)]+\)\]\((https?://[^)\s]+)\)/#) {
        found.append(CandidateLink(url: decodeHTMLEntities(String(match.output.2)), label: cleanedLabel(match.output.1)))
    }

    // 2. Standard Markdown links: [Open in Web](https://cursor.com/agents?id=...)
    for match in markdown.matches(of: #/\[([^\[\]]*)\]\((https?://[^)\s]+)\)/#) {
        if match.range.lowerBound > markdown.startIndex,
            markdown[markdown.index(before: match.range.lowerBound)] == "!"
        {
            continue
        }
        found.append(CandidateLink(url: decodeHTMLEntities(String(match.output.2)), label: cleanedLabel(match.output.1)))
    }

    // 3. HTML anchor tags (including nested <picture>/<img alt="Open in Web"> inside <a>...</a>).
    for match in markdown.matches(of: #/(?is)<a\b[^>]*\bhref\s*=\s*(?:"(https?://[^"]+)"|'(https?://[^']+)')[^>]*>(.*?)</a>/#) {
        let rawURL = String(match.output.1 ?? match.output.2 ?? "")
        let inner = match.output.3
        let visible = cleanedLabel(inner)
        let alt = inner.firstMatch(of: #/(?i)\balt\s*=\s*(?:"([^"]+)"|'([^']+)')/#).flatMap {
            cleanedLabel($0.output.1 ?? $0.output.2)
        }
        let title = inner.firstMatch(of: #/(?i)\btitle\s*=\s*(?:"([^"]+)"|'([^']+)')/#).flatMap {
            cleanedLabel($0.output.1 ?? $0.output.2)
        }
        found.append(CandidateLink(url: decodeHTMLEntities(rawURL), label: visible ?? alt ?? title))
    }

    // 4. Bare URLs as a fallback (in case someone pasted a raw agent session URL).
    for match in markdown.matches(of: #/https?://[^\s<>()"'\[\]`]+/#) {
        let trimmed = decodeHTMLEntities(String(match.output).replacing(#/[.,;:!?]+$/#, with: ""))
        found.append(CandidateLink(url: trimmed, label: nil))
    }

    return found
}

private func decodeHTMLEntities(_ text: String) -> String {
    text.replacingOccurrences(of: "&amp;", with: "&")
}

private func normalizedAgentURL(_ raw: String) -> URL? {
    guard var components = URLComponents(string: raw),
        let scheme = components.scheme?.lowercased(),
        scheme == "http" || scheme == "https",
        let host = components.host, !host.isEmpty
    else { return nil }
    components.scheme = scheme
    components.host = host.lowercased()
    return components.url
}

private func dedupeKey(for url: URL) -> String {
    guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
        return url.absoluteString.lowercased()
    }
    components.scheme = components.scheme?.lowercased()
    components.host = components.host?.lowercased()
    if components.path.hasSuffix("/"), components.path.count > 1 {
        components.path.removeLast()
    }
    return components.url?.absoluteString ?? url.absoluteString
}

private let imageExtensions: Set<String> = ["svg", "png", "jpg", "jpeg", "gif", "webp", "ico"]

private let nonSessionSegments: Set<String> = [
    "settings", "docs", "pricing", "new", "help", "about", "login", "signup", "cloud",
]

private func isSessionIdentifier(_ segment: String) -> Bool {
    let lower = segment.lowercased()
    return !lower.isEmpty && !nonSessionSegments.contains(lower)
}
private let explicitAgentLabels: Set<String> = [
    "open in web",
    "open in cursor web",
    "open agent",
    "open agent session",
    "view agent",
    "view agent session",
]

private func matchAgentSession(url: URL, label: String?) -> AgentSessionLink? {
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
        let host = components.host?.lowercased()
    else { return nil }

    let path = components.path
    let lowerPath = path.lowercased()
    let ext = url.pathExtension.lowercased()
    if imageExtensions.contains(ext) { return nil }

    let segments = path.split(separator: "/").map(String.init)
    let lowerSegments = segments.map { $0.lowercased() }
    let queryNames = Set((components.queryItems ?? []).map { $0.name.lowercased() })
    let normalizedLabel = label?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let hasExplicitLabel = normalizedLabel.map { explicitAgentLabels.contains($0) } ?? false

    func make(_ provider: String) -> AgentSessionLink {
        let displayLabel: String
        if let label, !label.isEmpty,
            !label.localizedCaseInsensitiveContains(host),
            label.lowercased() != "open in web",
            label.lowercased() != "open in cursor web"
        {
            displayLabel = label
        } else {
            displayLabel = provider
        }
        return AgentSessionLink(provider: provider, label: displayLabel, url: url)
    }

    // Cursor Cloud / Background Agents:
    //   https://cursor.com/agents?id=bc-...
    //   https://cursor.com/agents?selectedBcId=bc-...
    //   https://cursor.com/agents/bc-...
    //   https://cursor.com/background-agent?bcId=...
    //   https://agents.cursor.com/...
    if host == "agents.cursor.com" || host == "agents.cursor.sh" {
        if segments.first.map(isSessionIdentifier) == true || !queryNames.isEmpty {
            return make("Cursor")
        }
        return nil
    }
    if host == "cursor.com" || host == "www.cursor.com" || host == "cursor.sh" || host == "www.cursor.sh" {
        if lowerSegments.first == "agents" || lowerSegments.first == "background-agent"
            || lowerSegments.first == "background-agents"
        {
            let hasSessionPath = segments.count >= 2 && isSessionIdentifier(segments[1])
            let hasSessionQuery = !queryNames.intersection(["id", "selectedbcid", "bcid", "agentid", "session", "sessionid"]).isEmpty
            if hasSessionPath || hasSessionQuery {
                return make("Cursor")
            }
        }
        return nil
    }

    // Claude Code on the web: https://claude.ai/code/session_...
    if host == "claude.ai" || host == "www.claude.ai" {
        if lowerSegments.first == "code", segments.count >= 2, isSessionIdentifier(segments[1]) {
            return make("Claude")
        }
        return nil
    }

    // OpenAI Codex: https://chatgpt.com/codex/tasks/<task-id>
    // (Explicitly excludes non-session pages like /codex/cloud/settings/general.)
    if host == "chatgpt.com" || host == "www.chatgpt.com" {
        if segments.count >= 3, lowerSegments[0] == "codex", lowerSegments[1] == "tasks",
            isSessionIdentifier(segments[2])
        {
            return make("Codex")
        }
        return nil
    }

    // Devin: https://app.devin.ai/sessions/<id>
    if host == "app.devin.ai" || host == "preview.devin.ai" {
        if lowerSegments.first == "sessions", segments.count >= 2, isSessionIdentifier(segments[1]) {
            return make("Devin")
        }
        return nil
    }

    // Factory: https://app.factory.ai/sessions/<id>
    if host == "app.factory.ai" {
        if lowerSegments.first == "sessions", segments.count >= 2, isSessionIdentifier(segments[1]) {
            return make("Factory")
        }
        return nil
    }

    // Amp: https://ampcode.com/threads/<id>
    if host == "ampcode.com" || host == "www.ampcode.com" {
        if lowerSegments.first == "threads", segments.count >= 2, isSessionIdentifier(segments[1]) {
            return make("Amp")
        }
        return nil
    }

    // Google Jules: https://jules.google.com/task/<id> or /session/<id>
    if host == "jules.google.com" {
        if (lowerSegments.first == "task" || lowerSegments.first == "session"),
            segments.count >= 2, isSessionIdentifier(segments[1])
        {
            return make("Jules")
        }
        return nil
    }

    // v0: https://v0.dev/chat/<id> or https://v0.app/chat/<id>
    if host == "v0.dev" || host == "v0.app" {
        if lowerSegments.first == "chat", segments.count >= 2, isSessionIdentifier(segments[1]) {
            return make("v0")
        }
        return nil
    }

    // GitHub Copilot Coding Agent: https://github.com/copilot/tasks/<id> or /<owner>/<repo>/agent-sessions/<id>
    if host == "github.com" || host == "www.github.com" {
        if lowerPath.hasPrefix("/copilot/tasks/"), segments.count >= 3, isSessionIdentifier(segments[2]) {
            return make("Copilot")
        }
        if segments.count >= 4, lowerSegments[2] == "agent-sessions", isSessionIdentifier(segments[3]) {
            return make("Copilot")
        }
        return nil
    }

    // Generic fallback for custom/enterprise agent hosts explicitly labeled "Open in Web" / "Open Agent".
    if hasExplicitLabel,
        host != "github.com", !host.hasSuffix(".github.com"),
        !BrowserSignInClassifier.isPreviewDomain(host)
    {
        return make("Agent")
    }

    return nil
}
