import Foundation

/// A comment or review, with the Markdown source the services hide their data in.
public struct BotPost: Sendable {
    public var id: String
    public var login: String
    public var avatarURL: URL?
    public var body: String
    public var url: URL?
    public var date: Date
    /// Commit SHA the post reviewed, when it came from a pull request review.
    public var commitOid: String?

    public init(
        id: String,
        login: String,
        avatarURL: URL? = nil,
        body: String,
        url: URL? = nil,
        date: Date,
        commitOid: String? = nil
    ) {
        self.id = id
        self.login = login
        self.avatarURL = avatarURL
        self.body = body
        self.url = url
        self.date = date
        self.commitOid = commitOid
    }
}

public let codexLogin = "chatgpt-codex-connector"
public let greptileLogin = "greptile-apps"

private struct Reading {
    var status: BotStatus
    var text: String
    var links: [BotLink] = []
    var projects: [BotProject] = []
    /// Outranks the same service's other posts, however recent they are.
    var authoritative = false
    /// True only when dedicated UI replaces this specific comment in the timeline.
    var handled = true
    var previews: [Preview] = []
    /// Explicit commit SHAs parsed from the post body; nil falls back to `BotPost.commitOid`.
    var reviewedOids: [String]? = nil
}

private struct BotContext: Sendable {
    let openCodexFindings: Int
    let openGreptileFindings: Int
    let greptileApproved: Bool
    let greptileThumbsUp: Bool
    let cleanCodeOid: String?
}

private struct Bot: Sendable {
    let login: String
    let name: String
    /// Nil for posts that aren't status reports, which are shown as written.
    let read: @Sendable (_ body: String, _ context: BotContext) -> Reading?
}

private func plural(_ count: Int, _ word: String) -> String { "\(count) \(word)\(count == 1 ? "" : "s")" }

/// The first line of prose, without Markdown decoration.
private func firstLine(_ markdown: String) -> String {
    let line =
        markdown.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        .first { !$0.isEmpty && !$0.hasPrefix("[") && !$0.hasPrefix("<") && !$0.hasPrefix("|") } ?? ""
    return line.replacing(#/\[([^\]]*)\]\([^)]*\)/#) { String($0.output.1) }
        .replacing(#/[*_`]/#, with: "")
        .trimmingCharacters(in: .whitespaces)
}

// MARK: Vercel

private struct VercelProject: Decodable {
    var name: String
    var nextCommitStatus: String?
    var previewUrl: String?
    var inspectorUrl: String?
}

private func decodeBase64(_ text: Substring) -> Data? {
    let padded = text + String(repeating: "=", count: (4 - text.count % 4) % 4)
    return Data(base64Encoded: String(padded))
}

private func parseVercelDate(_ text: String) -> Date? {
    let fractional = ISO8601DateFormatter()
    fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return fractional.date(from: text) ?? ISO8601DateFormatter().date(from: text)
}

/// Maps a Vercel deployment inspector URL (`https://vercel.com/<team>/<project>/<id>`) to its logs page (`.../logs`).
private func vercelDeploymentLogsURL(from raw: String) -> URL? {
    guard !raw.isEmpty, var components = URLComponents(string: raw),
        let host = components.host?.lowercased()
    else { return nil }
    if host == "vercel.com" || host == "www.vercel.com" {
        let segments = components.path.split(separator: "/", omittingEmptySubsequences: true)
        if segments.count == 3 {
            components.path = "/" + segments.joined(separator: "/") + "/logs"
        }
    }
    return components.url
}

/// Vercel keeps one comment up to date, with its deployments as base64 JSON in a hidden link definition.
private func readVercel(_ body: String, _: BotContext) -> Reading? {
    struct Payload: Decodable { var projects: [VercelProject]? }
    guard let encoded = body.firstMatch(of: #/^\[vc\]: #[^:\s]*:(\S+)/#.anchorsMatchLineEndings())?.output.1,
        let data = decodeBase64(encoded),
        let payload = try? JSONDecoder().decode(Payload.self, from: data)
    else { return nil }
    let projects = payload.projects ?? []
    let active = projects.filter { $0.nextCommitStatus != "SKIPPED" }
    let skipped = projects.count - active.count
    if active.isEmpty {
        return Reading(status: .neutral, text: skipped > 0 ? "All deployments skipped" : "No deployments")
    }
    // The visible table has each project's last update; the hidden data has none.
    var updated: [String: Date] = [:]
    let row = #/^\|.*?\[([^\]]+)\]\(https://vercel\.com/[^)]*\).*?<relative-time datetime="([^"]+)"/#
    for match in body.matches(of: row.anchorsMatchLineEndings()) {
        if let date = parseVercelDate(String(match.output.2)) { updated[String(match.output.1)] = date }
    }
    let named = active.count > 1
    var statuses: [BotStatus] = []
    var parts: [String] = []
    var ready: [String] = []
    var links: [BotLink] = []
    var botProjects: [BotProject] = []
    var previews: [Preview] = []
    for project in active {
        let date = updated[project.name]
        let (word, status): (String, BotStatus) =
            switch project.nextCommitStatus {
            case "DEPLOYED": ("ready", .success)
            case "FAILED": ("failed", .failure)
            case "CANCELED": ("canceled", .neutral)
            default: ("building", .pending)
            }
        statuses.append(status)
        if status == .success { ready.append(project.name) } else { parts.append("\(project.name) \(word)") }
        let previewURL = project.previewUrl.flatMap { preview in
            preview.isEmpty ? nil : URL(string: preview.hasPrefix("http") ? preview : "https://\(preview)")
        }
        let rawInspectorURL = project.inspectorUrl.flatMap { inspector in
            inspector.isEmpty ? nil : URL(string: inspector)
        }
        let logsURL = project.inspectorUrl.flatMap(vercelDeploymentLogsURL(from:))
        let deploymentID = project.inspectorUrl.flatMap(VercelResponseInfo.deploymentID(fromInspectorURL:))
        let inspectorURL = deploymentID != nil ? rawInspectorURL : nil
        // A deployment still building shows Vercel's progress page, and then the deployment, in the Preview tab.
        if let previewURL {
            previews.append(
                Preview(
                    name: project.name,
                    url: previewURL,
                    deploymentID: deploymentID,
                    deployedAt: date,
                    deploymentReady: deploymentID != nil || date != nil ? status == .success : nil,
                    inspectorURL: inspectorURL
                ))
        }
        botProjects.append(
            BotProject(
                name: project.name,
                status: status,
                deploymentURL: previewURL,
                logsURL: logsURL,
                date: date
            ))
        if status == .success, let previewURL {
            links.append(BotLink(label: named ? project.name : "Preview", url: previewURL, date: date))
        } else if status == .failure, let rawInspectorURL {
            links.append(BotLink(label: named ? "\(project.name) logs" : "Build logs", url: rawInspectorURL, date: date))
        }
    }
    if ready.count == 1 {
        parts.append("\(ready[0]) ready")
    } else if ready.count == active.count {
        parts.append("\(ready.count) deployments ready")
    } else if ready.count > 1 {
        parts.append("\(ready.count) ready")
    }
    if skipped > 0 { parts.append("\(skipped) skipped") }
    return Reading(
        status: statuses.max() ?? .neutral,
        text: parts.joined(separator: " · "),
        links: links,
        projects: botProjects,
        previews: previews
    )
}

// MARK: Supabase

/// Supabase reports on the preview database it makes for the branch, in status tables of emoji.
private func readSupabase(_ body: String, _: BotContext) -> Reading? {
    guard body.contains(#/^\[supa\]:/#.anchorsMatchLineEndings()) else { return nil }
    if body.contains("has been ignored") {
        if body.contains("no changes detected") {
            return Reading(status: .neutral, text: "Skipped: no changes to the supabase directory")
        }
        if body.contains("limit of concurrent preview branches") {
            return Reading(status: .warning, text: "Skipped: preview branch limit reached")
        }
        return Reading(status: .neutral, text: "Skipped")
    }
    guard let branch = body.firstMatch(of: #/\[Preview Branch \(([^)]+)\)[^\]]*\]\((https?://[^)\s]+)\)/#),
        let branchURL = URL(string: String(branch.output.2))
    else {
        return Reading(status: .neutral, text: firstLine(body.replacing(#/^\[supa\]:.*$/#.anchorsMatchLineEndings(), with: "")))
    }

    var failed: [String] = []
    var warned: [String] = []
    var pending = false
    for row in body.matches(of: #/^\|\s*([^|]+?)\s*\|\s*([^|]*?)\s*\|/#.anchorsMatchLineEndings()) {
        let name = String(row.output.1)
        let cell = String(row.output.2)
        if cell.isEmpty || cell.allSatisfy({ $0 == "-" }) || cell == "Status" { continue }
        if cell.contains("❌") {
            failed.append(name)
        } else if cell.unicodeScalars.contains("\u{26A0}") {
            warned.append(name)
        } else if !cell.contains("✅") {
            pending = true
        }
    }
    let branchName = String(branch.output.1).trimmingCharacters(in: .whitespaces)
    let links = [BotLink(label: branchName.isEmpty ? "Branch" : branchName, url: branchURL)]
    if !failed.isEmpty {
        return Reading(status: .failure, text: "Preview branch failed: \(failed.joined(separator: ", "))", links: links)
    }
    if pending { return Reading(status: .pending, text: "Preview branch updating", links: links) }
    if !warned.isEmpty {
        return Reading(
            status: .warning, text: "Preview branch has warnings: \(warned.joined(separator: ", "))", links: links)
    }
    return Reading(status: .success, text: "Preview branch ready", links: links)
}

// MARK: TesterArmy

/// TesterArmy keeps one comment up to date, with the run's verdict leading its results table.
private func readTesterArmy(_ body: String, _: BotContext) -> Reading? {
    guard body.contains(#/<!-- ta:\S+ -->/#) else { return nil }
    if body.contains("run out of test runs") {
        return Reading(status: .warning, text: "Skipped: out of test runs this month")
    }
    let row = body.firstMatch(
        of: #/^\|\s*([^|]*?)\s*\|\s*\[Open\]\((https://tester\.army/[^)\s]+)\)/#.anchorsMatchLineEndings())
    var links: [BotLink] = []
    if let row, let url = URL(string: String(row.output.2)) { links.append(BotLink(label: "Results", url: url)) }
    if let recording = body.firstMatch(of: #/\]\((https://tester\.army/api/shared-runs/[^)\s]+)\)/#),
        let url = URL(string: String(recording.output.1))
    {
        links.append(BotLink(label: "Recording", url: url))
    }
    let verdict = row.map { String($0.output.1) } ?? ""
    if verdict.contains("⏭") || body.contains("skipped tests") {
        let why = body.firstMatch(of: #/^### Why tests were skipped\n+([^\n]+)/#.anchorsMatchLineEndings())
        var reason = firstLine(why.map { String($0.output.1) } ?? "")
        if reason.hasSuffix(".") { reason.removeLast() }
        return Reading(status: .neutral, text: reason.isEmpty ? "Tests skipped" : "Skipped: \(reason)", links: links)
    }
    if verdict.contains("🚧") { return Reading(status: .warning, text: "Blocked by the environment", links: links) }
    let total = body.firstMatch(of: #/^### Planned Steps \(\d+/(\d+) completed\)/#.anchorsMatchLineEndings())?.output.1
    if verdict.contains("❌") {
        let step = body.firstMatch(of: #/^\*\*Step (\d+): (.+?)\*\*$/#.anchorsMatchLineEndings())
        let text = step.flatMap { step in total.map { "Failed at step \(step.output.1) of \($0): \(step.output.2)" } }
        return Reading(status: .failure, text: text ?? "Tests failed", links: links)
    }
    if verdict.contains("✅") {
        return Reading(status: .success, text: total.map { "Passed all \($0) steps" } ?? "Tests passed", links: links)
    }
    return Reading(status: .pending, text: "Tests running", links: links)
}

// MARK: Codex

private struct CodexReview: Decodable {
    var commit_sha: String?
    var status: String?
    var has_any_findings: Bool?
    var has_unresolved_findings: Bool?
}

/// Clean reviews often arrive as issue comments, without GitHub's review commit field.
private func reviewedOid(_ post: BotPost) -> String? {
    if let oid = post.commitOid { return oid }
    guard post.login == codexLogin, post.body.contains("codex-review-receipt") else { return nil }
    let pattern = #/^\*\*Reviewed commit:\*\*[ \t]*`([a-f0-9]{7,40})`/#.anchorsMatchLineEndings().ignoresCase()
    return post.body.firstMatch(of: pattern).map { String($0.output.1) }
}

private func latestCleanCodeOid(_ posts: [BotPost]) -> String? {
    let latest = posts.lazy
        .filter { $0.login == codexLogin && $0.body.contains("codex-review-receipt") }
        .max { $0.date < $1.date }
    guard let latest, latest.body.contains("Codex Review: Didn't find any major issues") else { return nil }
    return reviewedOid(latest)
}

private func codexReview(_ label: String, _ review: CodexReview?, open: Int?, cleanCodeOid: String? = nil) -> Reading? {
    guard let review, let status = review.status else { return nil }
    if status == "completed" {
        if review.has_unresolved_findings == true {
            let count = open.flatMap { $0 > 0 ? plural($0, "open finding") : nil } ?? "open findings"
            return Reading(status: .warning, text: "\(label): \(count)")
        }
        // The summary can retain earlier findings even after a clean re-review of this commit.
        let cleanRereview = open == 0 && review.has_any_findings == true && review.has_unresolved_findings == false
            && commitOidMatches(review.commit_sha, cleanCodeOid)
        if review.has_any_findings == false || cleanRereview {
            return Reading(status: .success, text: "\(label): no major issues")
        }
        if review.has_any_findings == true { return Reading(status: .neutral, text: "\(label): findings resolved") }
        return Reading(status: .neutral, text: "\(label): completed")
    }
    if status.contains("fail") || status.contains("error") { return Reading(status: .failure, text: "\(label) failed") }
    return Reading(status: .pending, text: "\(label) running")
}

/// Codex only counts as green when every active review (code and security) responded affirmatively.
private func codexStatus(_ statuses: [BotStatus]) -> BotStatus {
    if statuses.contains(.failure) { return .failure }
    if statuses.contains(.pending) { return .pending }
    if statuses.contains(.warning) { return .warning }
    return !statuses.isEmpty && statuses.allSatisfy { $0 == .success } ? .success : .neutral
}

/// Codex keeps a summary comment with its state as hidden JSON, and posts a
/// receipt for each review. Its findings are review threads, listed with the
/// other conversations.
private func readCodex(_ body: String, _ context: BotContext) -> Reading? {
    let openFindings = context.openCodexFindings
    struct State: Decodable {
        var code_review: CodexReview?
        var security_review: CodexReview?
    }
    if let json = body.firstMatch(of: #/<!-- codex-review-state:v1 (\{.*?\}) -->/#)?.output.1 {
        guard let state = try? JSONDecoder().decode(State.self, from: Data(json.utf8)) else { return nil }
        let active = [state.code_review, state.security_review].compactMap { review -> CodexReview? in
            guard let review, review.status != nil else { return nil }
            return review
        }
        let readings = [
            codexReview("Code review", state.code_review, open: openFindings, cleanCodeOid: context.cleanCodeOid),
            codexReview("Security review", state.security_review, open: nil),
        ].compactMap { $0 }
        if readings.isEmpty {
            return Reading(status: .neutral, text: "No reviews yet", authoritative: true, reviewedOids: [])
        }
        let shas = active.compactMap { sha -> String? in
            guard let sha = sha.commit_sha, !sha.isEmpty else { return nil }
            return sha
        }
        return Reading(
            status: codexStatus(readings.map(\.status)),
            text: readings.map(\.text).joined(separator: " · "),
            authoritative: true,
            reviewedOids: shas.count == active.count ? shas : []
        )
    }
    guard body.contains("codex-review-receipt") else { return nil }
    // Individual review receipts stay in the timeline; only the live summary comment above is replaced by UI.
    if openFindings > 0 {
        return Reading(status: .warning, text: "Code review: \(plural(openFindings, "open finding"))", handled: false)
    }
    if body.contains("Didn't find any major issues") {
        return Reading(status: .success, text: "Code review: no major issues", handled: false)
    }
    return Reading(status: .neutral, text: "Code review: findings resolved", handled: false)
}

// MARK: Greptile

/// Greptile keeps one summary comment up to date with a confidence score, last reviewed commit,
/// and optionally reacts with 👍 on the pull request.
private func readGreptile(_ body: String, _ context: BotContext) -> Reading? {
    let scorePair: (score: Int, outOf: Int)? = {
        if let match = body.firstMatch(of: #/Confidence Score:\s*(\d+)\s*/\s*(\d+)/#.ignoresCase()),
            let score = Int(match.output.1),
            let outOf = Int(match.output.2),
            outOf > 0
        {
            return (score, outOf)
        }
        if let match = body.firstMatch(of: #/<!--\s*greptile_confidence_score:(\d+)\s*-->/#.ignoresCase()),
            let score = Int(match.output.1)
        {
            return (score, 5)
        }
        return nil
    }()
    let isSummary = body.contains("<!-- greptile_summary -->") || scorePair != nil
    guard isSummary else { return nil }

    let reviewedOid = body.firstMatch(
        of: #/Last reviewed commit:.*?/commit/([a-f0-9]{7,40})/#.ignoresCase()
    ).map { String($0.output.1) }

    var links: [BotLink] = []
    if let match = body.firstMatch(
        of: #/<a\s+href="(https://app\.greptile\.com/[^"]+)"[^>]*>[\s\S]*?View in Greptile/#.ignoresCase()
    ) {
        let rawURL = String(match.output.1).replacingOccurrences(of: "&amp;", with: "&")
        if let url = URL(string: rawURL) {
            links.append(BotLink(label: "View in Greptile", url: url))
        }
    }

    let status: BotStatus
    if context.openGreptileFindings > 0 {
        status = .warning
    } else if context.greptileApproved {
        status = .success
    } else if let (score, _) = scorePair {
        if score <= 1 {
            status = .failure
        } else if score <= 3 {
            status = .warning
        } else {
            status = .neutral
        }
    } else {
        status = .neutral
    }

    var parts: [String] = []
    let thumbsPrefix = status == .neutral && context.greptileThumbsUp ? "👍 " : ""
    if let (score, outOf) = scorePair {
        parts.append("\(thumbsPrefix)\(score)/\(outOf) Confidence")
    } else if !thumbsPrefix.isEmpty {
        parts.append("👍 Reviewed")
    } else {
        parts.append("Reviewed")
    }
    if context.openGreptileFindings > 0 {
        parts.append(plural(context.openGreptileFindings, "open finding"))
    }

    return Reading(
        status: status,
        text: parts.joined(separator: " · "),
        links: links,
        authoritative: true,
        handled: false,
        reviewedOids: reviewedOid.map { [$0] }
    )
}

private let bots: [Bot] = [
    Bot(login: "vercel", name: "Vercel", read: readVercel),
    Bot(login: "supabase", name: "Supabase", read: readSupabase),
    Bot(login: "testerarmy", name: "TesterArmy", read: readTesterArmy),
    Bot(login: codexLogin, name: "Codex", read: readCodex),
    Bot(login: greptileLogin, name: "Greptile", read: readGreptile),
]

/// True for the services whose activity is summarized rather than listed.
public func isSummarizedBot(_ login: String) -> Bool {
    bots.contains { $0.login == login }
}

/// Friendly name for a known service login (for example, `Codex` for `chatgpt-codex-connector`).
public func botDisplayName(_ login: String) -> String? {
    bots.first { $0.login == login }?.name
}

/// Sorts out the status reports of known services from the people's comments
/// and reviews, keeping one summary per service: its most telling post.
/// `handled` contains only IDs of special status comments replaced by dedicated UI.
public func summarizeBots(
    _ posts: [BotPost],
    openCodexFindings: Int,
    openGreptileFindings: Int = 0,
    greptileApproved: Bool = false,
    greptileThumbsUp: Bool = false
) -> (
    bots: [BotSummary], handled: Set<String>, previews: [Preview]
) {
    var handled: Set<String> = []
    var best: [String: (reading: Reading, post: BotPost)] = [:]
    let context = BotContext(
        openCodexFindings: openCodexFindings,
        openGreptileFindings: openGreptileFindings,
        greptileApproved: greptileApproved,
        greptileThumbsUp: greptileThumbsUp,
        cleanCodeOid: latestCleanCodeOid(posts)
    )
    for post in posts {
        guard let bot = bots.first(where: { $0.login == post.login }),
            let reading = bot.read(post.body, context)
        else { continue }
        if reading.handled { handled.insert(post.id) }
        let rank = { (r: Reading) in r.authoritative ? 1 : 0 }
        if let current = best[bot.login] {
            let outranks =
                rank(reading) > rank(current.reading)
                || (rank(reading) == rank(current.reading) && post.date > current.post.date)
            if !outranks { continue }
        }
        best[bot.login] = (reading, post)
    }
    let summaries = bots.compactMap { bot -> BotSummary? in
        if let (reading, post) = best[bot.login] {
            let reviewedOids = reading.reviewedOids ?? (reviewedOid(post).map { [$0] } ?? [])
            return BotSummary(
                id: post.id, name: bot.name, avatarURL: post.avatarURL, status: reading.status, text: reading.text,
                links: reading.links, projects: reading.projects, url: post.url, date: post.date,
                reviewedOids: reviewedOids)
        }
        if bot.login == greptileLogin && (greptileApproved || greptileThumbsUp) {
            let status: BotStatus =
                openGreptileFindings > 0 ? .warning : (greptileApproved ? .success : .neutral)
            let base = greptileApproved ? "Approved" : "👍"
            let text =
                openGreptileFindings > 0
                ? "\(base) · \(plural(openGreptileFindings, "open finding"))"
                : base
            return BotSummary(
                id: "greptile-thumbs-up",
                name: bot.name,
                avatarURL: URL(string: "https://github.com/apps/\(greptileLogin).png?size=64"),
                status: status,
                text: text,
                links: [],
                url: nil,
                date: .distantPast,
                reviewedOids: []
            )
        }
        return nil
    }
    return (summaries, handled, bots.flatMap { best[$0.login]?.reading.previews ?? [] })
}
