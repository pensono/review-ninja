import Foundation

/// Who started each unresolved conversation. A pending comment is not open to anyone yet.
public func openThreadStarters(_ threads: [ReviewThread]) -> Set<String> {
    var starters: Set<String> = []
    for thread in threads where !thread.isResolved {
        if let first = thread.comments.first, !first.isPending, let login = first.author?.login {
            starters.insert(login)
        }
    }
    return starters
}

/// What makes a group of reviewers (humans or bots) count as ready (green) on the Reviews status dot.
public enum ReviewReadyRule: String, CaseIterable, Codable, Sendable {
    /// Any approved review on the pull request counts, even if newer commits were pushed since.
    case anyCommit = "any-commit"
    /// An approval must cover the pull request's latest commit (`headOid`).
    case lastCommit = "last-commit"
    /// Follow GitHub's repository review requirements (`reviewDecision`).
    case repository = "repository"

    public var label: String {
        switch self {
        case .anyCommit: "Any commit approves"
        case .lastCommit: "Last commit approves"
        case .repository: "Follow repository requirements"
        }
    }
}

/// Separate readiness rules for human reviewers and bot reviewers.
public struct ReviewReadyRules: Equatable, Sendable {
    public var humans: ReviewReadyRule
    public var bots: ReviewReadyRule

    public static let `default` = ReviewReadyRules(humans: .anyCommit, bots: .lastCommit)

    public init(humans: ReviewReadyRule = .anyCommit, bots: ReviewReadyRule = .lastCommit) {
        self.humans = humans
        self.bots = bots
    }
}

public struct FeaturedReviewers: Equatable, Sendable {
    public var people: [ReviewerState]
    public var bots: [BotSummary]
    /// Red with changes requested, amber with anything else shown or anyone yet to review, and green once someone
    /// approved under the active readiness rules and no one is left.
    public var tone: BotStatus?
}

/// Matches two commit SHAs when either is an abbreviated prefix (at least 7 chars) of the other.
func commitOidMatches(_ a: String?, _ b: String?) -> Bool {
    guard let a = a?.lowercased(), let b = b?.lowercased(), a.count >= 7, b.count >= 7 else { return false }
    return a == b || a.hasPrefix(b) || b.hasPrefix(a)
}

/// Whether a reviewing bot's reviewed commit SHAs all match the pull request's latest commit.
public func botCoversHead(_ bot: BotSummary, headOid: String?) -> Bool {
    !bot.reviewedOids.isEmpty && bot.reviewedOids.allSatisfy { commitOidMatches($0, headOid) }
}

/// Effective status of a reviewing bot against `headOid` and the active bot readiness rule.
/// An affirmative (`.success`) bot review only counts as green when it satisfies `rule` (by default, covering `headOid`).
public func botReviewStatus(
    _ bot: BotSummary,
    headOid: String?,
    reviewDecision: ReviewDecision? = nil,
    rule: ReviewReadyRule = ReviewReadyRules.default.bots
) -> BotStatus {
    guard bot.status == .success else { return bot.status }
    let green: Bool =
        switch rule {
        case .anyCommit: true
        case .lastCommit: botCoversHead(bot, headOid: headOid)
        case .repository:
            switch reviewDecision {
            case .approved: true
            case .reviewRequired, .changesRequested: false
            case nil: true
            }
        }
    return green ? .success : .neutral
}

/// Whether a reviewer's `APPROVED` state counts as green under the active readiness rules.
public func reviewerApprovalIsGreen(
    _ entry: ReviewerState,
    headOid: String?,
    reviewDecision: ReviewDecision? = nil,
    rules: ReviewReadyRules = .default
) -> Bool {
    guard entry.state == .approved else { return false }
    let rule = entry.isBot ? rules.bots : rules.humans
    switch rule {
    case .anyCommit:
        return true
    case .lastCommit:
        return commitOidMatches(entry.reviewedOid, headOid)
    case .repository:
        switch reviewDecision {
        case .approved: return true
        case .reviewRequired, .changesRequested: return false
        case nil: return true
        }
    }
}

/// Who the Reviews button shows: only reviewers with a problem, a change request or a finding or comment still
/// open, so a pull request in good standing shows just its dot.
public func featuredReviewers(
    _ reviewers: [ReviewerState],
    threads: [ReviewThread],
    reviewingBots: [BotSummary],
    headOid: String? = nil,
    reviewDecision: ReviewDecision? = nil,
    rules: ReviewReadyRules = .default
) -> FeaturedReviewers {
    let open = openThreadStarters(threads)
    let people = reviewers.filter { $0.state == .changesRequested || open.contains($0.reviewer.login) }
    let bots = reviewingBots.filter { $0.status == .warning || $0.status == .failure }
    if people.contains(where: { $0.state == .changesRequested }) {
        return FeaturedReviewers(people: people, bots: bots, tone: .failure)
    }
    if !people.isEmpty || !bots.isEmpty { return FeaturedReviewers(people: people, bots: bots, tone: .warning) }
    let waiting = reviewers.contains { $0.state == nil } || reviewingBots.contains { $0.status == .pending }
    if waiting { return FeaturedReviewers(people: people, bots: bots, tone: .warning) }

    let ready =
        reviewingBots.contains {
            botReviewStatus($0, headOid: headOid, reviewDecision: reviewDecision, rule: rules.bots) == .success
        }
        || reviewers.contains {
            reviewerApprovalIsGreen($0, headOid: headOid, reviewDecision: reviewDecision, rules: rules)
        }

    return FeaturedReviewers(people: people, bots: bots, tone: ready ? .success : nil)
}

/// A non-empty top-level comment body submitted with an `APPROVED` review.
public struct ApprovalNote: Identifiable, Equatable, Sendable {
    public var id: String
    public var reviewer: Actor
    public var text: String
    public var date: Date

    public init(id: String, reviewer: Actor, text: String, date: Date) {
        self.id = id
        self.reviewer = reviewer
        self.text = text
        self.date = date
    }
}

/// Open inline threads and any approval body note left by a reviewer.
public struct ReviewerCommentSummary: Equatable, Sendable {
    public var openThreads: [ReviewThread]
    public var approvalNote: ApprovalNote?

    public init(openThreads: [ReviewThread] = [], approvalNote: ApprovalNote? = nil) {
        self.openThreads = openThreads
        self.approvalNote = approvalNote
    }

    public var hasComments: Bool { !openThreads.isEmpty || approvalNote != nil }
}

/// Approval notes and unresolved inline threads to surface right before merging.
public struct MergeCommentsSummary: Equatable, Sendable {
    public var approvalNotes: [ApprovalNote]
    public var openThreads: [ReviewThread]

    public init(approvalNotes: [ApprovalNote] = [], openThreads: [ReviewThread] = []) {
        self.approvalNotes = approvalNotes
        self.openThreads = openThreads
    }

    public var isEmpty: Bool { approvalNotes.isEmpty && openThreads.isEmpty }
}

/// Collapses a Markdown comment body into a compact plain-text excerpt for popovers and tooltips.
public func plainCommentExcerpt(_ body: String) -> String {
    var text = body
    // Drop HTML comments (often injected by bots/templates) and simple inline tags.
    text = text.replacingOccurrences(of: #"<!--[\s\S]*?-->"#, with: " ", options: .regularExpression)
    text = text.replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
    // Turn Markdown links `[label](url)` and images `![alt](url)` into plain text.
    text = text.replacingOccurrences(of: #"!?\[([^\]]+)\]\([^)]+\)"#, with: "$1", options: .regularExpression)
    // Strip heading, quote, and list prefixes at line starts.
    text = text.replacingOccurrences(of: #"(?m)^\s*(?:#{1,6}\s+|>\s+)"#, with: "", options: .regularExpression)
    // Strip inline emphasis, strikethrough, and code backtick markers.
    text = text.replacingOccurrences(of: #"(\*\*|__|~~|`)"#, with: "", options: .regularExpression)
    text = text.replacingOccurrences(of: #"(?<!\w)\*([^*\n]+)\*(?!\w)"#, with: "$1", options: .regularExpression)
    // Collapse whitespace.
    text = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
    return text.trimmingCharacters(in: .whitespacesAndNewlines)
}

/// Indexes open inline threads and latest approval body notes by lowercased reviewer login.
public func reviewerComments(
    reviewers: [ReviewerState],
    activity: [ActivityEntry],
    threads: [ReviewThread]
) -> [String: ReviewerCommentSummary] {
    let approvedLogins = Set(
        reviewers.filter { $0.state == .approved }.map { $0.reviewer.login.lowercased() }
    )

    var byLogin: [String: ReviewerCommentSummary] = [:]

    for entry in activity {
        guard case .review(.approved, _, _) = entry.kind,
            entry.hiddenReason == nil,
            let author = entry.author
        else { continue }
        let key = author.login.lowercased()
        guard approvedLogins.contains(key) else { continue }
        let excerpt = plainCommentExcerpt(entry.body)
        if excerpt.isEmpty {
            // A newer approval without a body supersedes an earlier approval note.
            if let existing = byLogin[key]?.approvalNote, entry.date >= existing.date {
                byLogin[key]?.approvalNote = nil
            }
        } else {
            var summary = byLogin[key] ?? ReviewerCommentSummary()
            if summary.approvalNote == nil || entry.date >= summary.approvalNote!.date {
                summary.approvalNote = ApprovalNote(id: entry.id, reviewer: author, text: excerpt, date: entry.date)
                byLogin[key] = summary
            }
        }
    }

    for thread in threads where !thread.isResolved {
        guard let first = thread.comments.first, !first.isPending, let author = first.author else { continue }
        let key = author.login.lowercased()
        var summary = byLogin[key] ?? ReviewerCommentSummary()
        summary.openThreads.append(thread)
        byLogin[key] = summary
    }

    return byLogin
}

/// Collects approval notes and unresolved inline threads to surface in the Merge popover.
/// Threads started by currently-approved reviewers appear first.
public func mergeComments(
    reviewers: [ReviewerState],
    activity: [ActivityEntry],
    threads: [ReviewThread]
) -> MergeCommentsSummary {
    let byReviewer = reviewerComments(reviewers: reviewers, activity: activity, threads: threads)
    let approvedLogins = Set(
        reviewers.filter { $0.state == .approved }.map { $0.reviewer.login.lowercased() }
    )

    var notes: [ApprovalNote] = []
    var seenLogins: Set<String> = []
    for entry in reviewers where entry.state == .approved {
        let key = entry.reviewer.login.lowercased()
        guard seenLogins.insert(key).inserted, let note = byReviewer[key]?.approvalNote else { continue }
        notes.append(note)
    }

    let open = threads.filter { thread in
        guard !thread.isResolved, let first = thread.comments.first, !first.isPending else { return false }
        return true
    }
    let fromApproved = open.filter {
        guard let login = $0.comments.first?.author?.login.lowercased() else { return false }
        return approvedLogins.contains(login)
    }
    let fromOthers = open.filter {
        guard let login = $0.comments.first?.author?.login.lowercased() else { return true }
        return !approvedLogins.contains(login)
    }

    return MergeCommentsSummary(approvalNotes: notes, openThreads: fromApproved + fromOthers)
}

/// Scores how well `query` matches a reviewer candidate's login or display name (substring and fuzzy).
/// Higher is better; nil when neither matches.
public func reviewerMatchScore(_ query: String, _ candidate: ReviewerCandidate) -> Int? {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    let needle = (trimmed.hasPrefix("@") ? String(trimmed.dropFirst()) : trimmed).lowercased()
    guard !needle.isEmpty else { return 0 }

    func scoreField(_ text: String, bonus: Int) -> Int? {
        guard let base = fuzzyScore(needle, text) else { return nil }
        let lowered = text.lowercased()
        let exactBonus = lowered == needle ? 40 : lowered.hasPrefix(needle) ? 24 : lowered.contains(needle) ? 12 : 0
        return base + exactBonus + bonus
    }

    let loginScore = scoreField(candidate.login, bonus: 4)
    let nameScore = candidate.name.flatMap { scoreField($0, bonus: 0) }
    switch (loginScore, nameScore) {
    case (let a?, let b?): return max(a, b)
    case (let a?, nil): return a
    case (nil, let b?): return b
    case (nil, nil): return nil
    }
}

/// Filters and ranks `candidates` against `query` using substring and fuzzy matching, keeping org members
/// and teams ahead of repository participants.
public func filterReviewerCandidates(
    _ candidates: [ReviewerCandidate],
    query: String,
    authorLogin: String?,
    pendingKeys: Set<String>
) -> (org: [ReviewerCandidate], participants: [ReviewerCandidate]) {
    let author = authorLogin?.lowercased()
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    let hasQuery = !(trimmed.hasPrefix("@") ? String(trimmed.dropFirst()) : trimmed).isEmpty

    func rank(_ group: ReviewerCandidate.Group) -> [ReviewerCandidate] {
        let scored: [(index: Int, score: Int, candidate: ReviewerCandidate)] = candidates.enumerated().compactMap {
            index, candidate in
            guard candidate.group == group else { return nil }
            let key = candidate.isTeam ? "team:\(candidate.login.lowercased())" : candidate.login.lowercased()
            if !candidate.isTeam && key == author { return nil }
            if pendingKeys.contains(key) { return nil }
            guard let score = reviewerMatchScore(query, candidate) else { return nil }
            return (index, score, candidate)
        }
        guard hasQuery else { return scored.map(\.candidate) }
        return scored.sorted { a, b in
            if a.score != b.score { return a.score > b.score }
            return a.index < b.index
        }.map(\.candidate)
    }

    return (org: rank(.org), participants: rank(.participant))
}
