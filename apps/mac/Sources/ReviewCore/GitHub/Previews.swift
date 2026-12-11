import Foundation

/// An http(s) URL with its scheme and host lowercased and an empty path made `/`, so equal pages compare equal.
private func normalized(_ text: String) -> URL? {
    guard var components = URLComponents(string: text), let scheme = components.scheme?.lowercased(),
        scheme == "http" || scheme == "https", let host = components.host, !host.isEmpty
    else { return nil }
    components.scheme = scheme
    components.host = host.lowercased()
    if components.path.isEmpty { components.path = "/" }
    return components.url
}

private let vercelSuffix = ".vercel.app"

/// Whether a URL is on one of the deployment's domains. Besides the branch's
/// own preview domain, Vercel serves each commit at
/// `<project>-<hash>-<team>.vercel.app`, which descriptions often link to.
private func onPreview(_ url: URL, _ preview: Preview) -> Bool {
    guard let host = url.host(), let home = preview.url.host()?.lowercased() else { return false }
    if host == home { return true }
    guard host.hasSuffix(vercelSuffix), home.hasSuffix(vercelSuffix),
        let team = home.dropLast(vercelSuffix.count).split(separator: "-").last
    else { return false }
    let label = host.dropLast(vercelSuffix.count)
    return !label.contains(".") && label.hasPrefix("\(preview.name)-") && label.hasSuffix("-\(team)")
}

/// URLs in Markdown, with the text of the links they were written as.
private func links(in markdown: String) -> [(url: String, text: String?)] {
    func named(_ text: Substring) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }
    var found: [(url: String, text: String?)] = []
    for match in markdown.matches(of: #/\[([^\]]*)\]\((https?://[^)\s]+)\)/#) {
        found.append((String(match.output.2), named(match.output.1)))
    }
    for match in markdown.matches(of: #/<a\s[^>]*href="(https?://[^"]+)"[^>]*>([^<]*)</a>/#) {
        found.append((String(match.output.1), named(match.output.2)))
    }
    for match in markdown.matches(of: #/https?://[^\s<>()"'\[\]`]+/#) {
        found.append((String(match.output).replacing(#/[.,;:!?]+$/#, with: ""), nil))
    }
    return found
}

/// Where a page is, for a label: its path and query, or the deployment's domain at its root.
private func place(_ url: URL) -> String {
    let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
    var place = components?.percentEncodedPath ?? "/"
    if let query = components?.percentEncodedQuery { place += "?\(query)" }
    if let fragment = components?.percentEncodedFragment { place += "#\(fragment)" }
    return place == "/" ? url.host() ?? place : place
}

/// The pages to offer in the Preview tab: each deployment, then the pages of
/// them the description links to, labelled with their link text.
public func previewPages(_ previews: [Preview], description: String) -> [PreviewPage] {
    var pages = previews.map {
        PreviewPage(
            label: $0.name,
            url: $0.url,
            deploymentID: $0.deploymentID,
            deployedAt: $0.deployedAt,
            deploymentReady: $0.deploymentReady,
            inspectorURL: $0.inspectorURL
        )
    }
    var seen = Set(pages.compactMap { normalized($0.url.absoluteString) })
    for (text, label) in links(in: description) {
        guard let url = normalized(text), !seen.contains(url),
              let preview = previews.first(where: { onPreview(url, $0) })
        else { continue }
        seen.insert(url)
        // Link text that is just the URL again says less than the path does.
        let host = url.host() ?? ""
        pages.append(
            PreviewPage(
                label: label.flatMap { $0.contains(host) ? nil : $0 } ?? place(url),
                url: url,
                deploymentID: preview.deploymentID,
                deployedAt: preview.deployedAt,
                deploymentReady: preview.deploymentReady,
                inspectorURL: preview.inspectorURL
            ))
    }
    return pages
}

/// Combines preview pages detected from a pull request with additional live preview pages (such as
/// local `portless` dev servers), deduplicating by normalized URL and also surfacing any links in
/// `description` that point to the additional hosts.
public func combinePreviewPages(
    _ detected: [PreviewPage],
    with additional: [PreviewPage],
    description: String = ""
) -> [PreviewPage] {
    var pages: [PreviewPage] = []
    var seen: Set<URL> = []

    func appendUnique(_ page: PreviewPage) {
        let key = normalized(page.url.absoluteString) ?? page.url
        guard seen.insert(key).inserted else { return }
        pages.append(page)
    }

    for page in detected { appendUnique(page) }
    for page in additional { appendUnique(page) }

    guard !additional.isEmpty, !description.isEmpty else { return pages }
    let additionalHosts = Set(additional.compactMap { $0.url.host()?.lowercased() })
    guard !additionalHosts.isEmpty else { return pages }

    for (text, label) in links(in: description) {
        guard let url = normalized(text), !seen.contains(url),
              let host = url.host()?.lowercased(), additionalHosts.contains(host)
        else { continue }
        seen.insert(url)
        pages.append(
            PreviewPage(
                label: label.flatMap { $0.contains(host) ? nil : $0 } ?? place(url),
                url: url
            ))
    }

    return pages
}
