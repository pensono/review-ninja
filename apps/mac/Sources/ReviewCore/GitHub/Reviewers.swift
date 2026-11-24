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
    /// Red with changes requested, amber with anything else shown or anyone yet to review, and green once someone
    /// approved and no one is left.
    public var tone: BotStatus?
}

/// Who the Reviews button shows: only reviewers with a problem, a change request or a finding or comment still
/// open, so a pull request in good standing shows just its dot.
public func featuredReviewers(
    _ reviewers: [ReviewerState], threads: [ReviewThread], reviewingBots: [BotSummary]
) -> FeaturedReviewers {
    let open = openThreadStarters(threads)
    let people = reviewers.filter { $0.state == .changesRequested || open.contains($0.reviewer.login) }
    let bots = reviewingBots.filter { $0.status == .warning || $0.status == .failure }
    if people.contains(where: { $0.state == .changesRequested }) {
        return FeaturedReviewers(people: people, bots: bots, tone: .failure)
    }
    if !people.isEmpty || !bots.isEmpty { return FeaturedReviewers(people: people, bots: bots, tone: .warning) }
    let waiting = reviewers.contains { $0.state == nil } || reviewingBots.contains { $0.status == .pending }
    let approved = reviewers.contains { $0.state == .approved } || reviewingBots.contains { $0.status == .success }
    return FeaturedReviewers(people: people, bots: bots, tone: waiting ? .warning : approved ? .success : nil)
}
