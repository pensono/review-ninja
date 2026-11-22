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

public struct FeaturedReviewers: Equatable, Sendable {
    public var people: [ReviewerState]
    public var bots: [BotSummary]
    /// Amber while anyone shown is yet to review or has something open, green once all of them approved.
    public var tone: BotStatus?
}

/// Who the Reviews button shows: people who approved or are yet to review, and
/// any reviewer, person or automation, with a finding or comment still open.
public func featuredReviewers(
    _ reviewers: [ReviewerState], threads: [ReviewThread], reviewingBots: [BotSummary]
) -> FeaturedReviewers {
    let open = openThreadStarters(threads)
    let people = reviewers.filter {
        $0.state == .approved || $0.state == nil || open.contains($0.reviewer.login)
    }
    let bots = reviewingBots.filter { $0.status == .warning || $0.status == .failure }
    if people.isEmpty && bots.isEmpty { return FeaturedReviewers(people: people, bots: bots, tone: nil) }
    let waiting = !bots.isEmpty || people.contains { $0.state == nil || open.contains($0.reviewer.login) }
    return FeaturedReviewers(people: people, bots: bots, tone: waiting ? .warning : .success)
}
