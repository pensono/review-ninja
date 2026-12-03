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
