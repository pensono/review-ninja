import Foundation

/// GitHub's REST file listing stops at 3000 files.
private let maxFiles = 3000
private let pageSize = 100
/// Files larger than this are not loaded into the diff view.
private let maxTextBytes = 2 * 1024 * 1024

// MARK: - Wire types

private struct WireActor: Decodable, Sendable {
    var __typename: String?
    var login: String
    var avatarUrl: URL?

    var actor: Actor { Actor(login: login, avatarURL: avatarUrl, isBot: __typename == "Bot") }
}

private struct WireReactionGroup: Decodable, Sendable {
    struct Reactor: Decodable, Sendable { var login: String? }
    struct Reactors: Decodable, Sendable {
        var totalCount: Int
        var nodes: [Reactor?]?
    }
    var content: String
    var viewerHasReacted: Bool
    var reactors: Reactors

    var group: ReactionGroup? {
        guard reactors.totalCount > 0, let kind = ReactionContent(rawValue: content) else { return nil }
        let users = (reactors.nodes ?? []).compactMap { $0?.login }.filter { !$0.isEmpty }
        return ReactionGroup(
            content: kind, count: reactors.totalCount, viewerHasReacted: viewerHasReacted, users: users)
    }
}

private struct Nodes<T: Decodable & Sendable>: Decodable, Sendable {
    var nodes: [T]
}

private struct PageInfo: Decodable, Sendable {
    var hasNextPage: Bool
    var endCursor: String?
}

private struct Page<T: Decodable & Sendable>: Decodable, Sendable {
    var pageInfo: PageInfo
    var nodes: [T]
}

private struct WireRollupState: Decodable, Sendable {
    struct Commit: Decodable, Sendable {
        struct Rollup: Decodable, Sendable { var state: String }
        var statusCheckRollup: Rollup?
    }
    var commit: Commit
}

private struct WireSummary: Decodable, Sendable {
    struct Repository: Decodable, Sendable {
        struct Owner: Decodable, Sendable { var login: String }
        var name: String
        var owner: Owner
    }
    struct Commits: Decodable, Sendable {
        var totalCount: Int
        var nodes: [WireRollupState]
    }
    struct SummaryThreads: Decodable, Sendable {
        struct Thread: Decodable, Sendable { var isResolved: Bool }
        var nodes: [Thread]
    }
    struct Labels: Decodable, Sendable {
        struct LabelNode: Decodable, Sendable {
            var name: String
            var color: String?
        }
        var nodes: [LabelNode]
    }

    var id: String
    var number: Int
    var title: String
    var url: URL?
    var state: String
    var isDraft: Bool
    var viewerCanUpdate: Bool
    var createdAt: Date
    var updatedAt: Date
    var headRefName: String?
    var reviewDecision: String?
    var author: WireActor?
    var repository: Repository
    var commits: Commits
    var summaryThreads: SummaryThreads?
    var labels: Labels?

    var summary: PullSummary {
        PullSummary(
            id: id,
            ref: PullRef(owner: repository.owner.login, repo: repository.name, number: number),
            title: title,
            url: url,
            state: PullState(rawValue: state) ?? .open,
            isDraft: isDraft,
            author: author?.actor,
            createdAt: createdAt,
            updatedAt: updatedAt,
            reviewDecision: reviewDecision.flatMap(ReviewDecision.init),
            checkState: commits.nodes.first?.commit.statusCheckRollup.flatMap { CheckState(rawValue: $0.state) },
            viewerCanUpdate: viewerCanUpdate,
            headRefName: headRefName,
            openThreadCount: summaryThreads.map { $0.nodes.filter { !$0.isResolved }.count },
            labels: labels?.nodes.map { PullLabel(name: $0.name, color: $0.color) }
        )
    }
}

/// Search can return nodes that are not pull requests, as empty objects.
private struct MaybeSummary: Decodable, Sendable {
    var value: WireSummary?

    init(from decoder: Decoder) throws {
        value = try? WireSummary(from: decoder)
    }
}

private struct WireThread: Decodable, Sendable {
    struct Comment: Decodable, Sendable {
        var id: String
        var body: String
        var bodyHTML: String?
        var createdAt: Date
        var state: String
        var url: URL?
        var viewerCanDelete: Bool
        var viewerCanUpdate: Bool?
        var viewerDidAuthor: Bool?
        var viewerCanReact: Bool?
        var reactionGroups: [WireReactionGroup]?
        var author: WireActor?
    }

    struct Hunk: Decodable, Sendable {
        struct Commit: Decodable, Sendable { var oid: String }
        struct Review: Decodable, Sendable {
            var submittedAt: Date?
            var commit: Commit?
        }

        var diffHunk: String
        var originalCommit: Commit?
        var pullRequestReview: Review?
    }

    var id: String
    var path: String
    var line: Int?
    var startLine: Int?
    var originalLine: Int?
    var originalStartLine: Int?
    var diffSide: String
    var startDiffSide: String?
    var subjectType: String
    var isResolved: Bool
    var isOutdated: Bool
    var viewerCanReply: Bool
    var viewerCanResolve: Bool
    var viewerCanUnresolve: Bool
    var first: Nodes<Hunk>
    var comments: Nodes<Comment>

    var thread: ReviewThread {
        let side = DiffSide(rawValue: diffSide) ?? .right
        let startSide = startDiffSide.flatMap(DiffSide.init)
        let firstComment = first.nodes.first
        let hunk = subjectType == "FILE" ? nil : firstComment?.diffHunk
        return ReviewThread(
            id: id,
            path: path,
            line: line,
            startLine: startLine,
            side: side,
            startSide: startSide,
            isFileLevel: subjectType == "FILE",
            isResolved: isResolved,
            isOutdated: isOutdated,
            viewerCanReply: viewerCanReply,
            viewerCanResolve: viewerCanResolve,
            viewerCanUnresolve: viewerCanUnresolve,
            comments: comments.nodes.map {
                MarkdownImageMap.shared.register(body: $0.body, bodyHTML: $0.bodyHTML)
                MarkdownReferenceMap.shared.register(bodyHTML: $0.bodyHTML)
                return ReviewComment(
                    id: $0.id, author: $0.author?.actor, body: $0.body, createdAt: $0.createdAt,
                    isPending: $0.state == "PENDING", viewerCanDelete: $0.viewerCanDelete,
                    viewerCanUpdate: ($0.viewerCanUpdate ?? false) && ($0.viewerDidAuthor ?? false), url: $0.url,
                    reactions: ($0.reactionGroups ?? []).compactMap(\.group),
                    viewerCanReact: $0.viewerCanReact ?? false)
            },
            excerpt: hunk.map {
                threadExcerpt(
                    hunk: $0, side: side, startSide: startSide, line: originalLine, startLine: originalStartLine)
            } ?? [],
            reviewedOid: firstComment?.pullRequestReview?.commit?.oid ?? firstComment?.originalCommit?.oid,
            reviewedAt: firstComment?.pullRequestReview?.submittedAt
        )
    }
}

private struct WireViewedFile: Decodable, Sendable {
    var path: String
    var viewerViewedState: String
}

private struct WirePendingReview: Decodable, Sendable {
    var id: String
    var viewerDidAuthor: Bool
}

private struct WireViewerReview: Decodable, Sendable {
    var state: String
}

struct WireCheckContext: Decodable, Sendable {
    var __typename: String
    var name: String?
    var status: String?
    var conclusion: String?
    var detailsUrl: String?
    var context: String?
    var state: String?
    var targetUrl: String?

    var item: CheckItem {
        if __typename == "StatusContext" {
            return CheckItem(
                name: context ?? "status", state: state.flatMap(CheckState.init),
                url: targetUrl.flatMap(URL.init))
        }
        let checkState: CheckState?
        if status != "COMPLETED" || conclusion == nil {
            checkState = .pending
        } else if ["SUCCESS", "NEUTRAL", "SKIPPED"].contains(conclusion) {
            checkState = .success
        } else if conclusion == "STALE" {
            checkState = nil
        } else {
            checkState = .failure
        }
        return CheckItem(name: name ?? "check", state: checkState, url: detailsUrl.flatMap(URL.init))
    }
}

private struct WirePull: Decodable, Sendable {
    struct Owner: Decodable, Sendable { var login: String }
    struct Author: Decodable, Sendable {
        var __typename: String
        var login: String
        var avatarUrl: URL?

        var actor: Actor { Actor(login: login, avatarURL: avatarUrl, isBot: __typename == "Bot") }
    }
    struct Review: Decodable, Sendable {
        struct Comments: Decodable, Sendable {
            struct ID: Decodable, Sendable { var id: String }
            var totalCount: Int
            var nodes: [ID]
        }
        struct Commit: Decodable, Sendable { var oid: String }
        var id: String
        var state: String
        /// Absent from responses kept by older versions.
        var viewerDidAuthor: Bool?
        var commit: Commit?
        var body: String
        var bodyHTML: String?
        var submittedAt: Date?
        var url: URL?
        var isMinimized: Bool
        var minimizedReason: String?
        var viewerCanUpdate: Bool?
        var viewerCanReact: Bool?
        var reactionGroups: [WireReactionGroup]?
        var comments: Comments
        var author: Author?
    }
    struct LatestReview: Decodable, Sendable {
        struct Reviewer: Decodable, Sendable {
            /// Optional so cached responses written before `__typename` was requested still decode.
            var __typename: String?
            var login: String
            var avatarUrl: URL?

            var actor: Actor { Actor(login: login, avatarURL: avatarUrl, isBot: __typename == "Bot") }
        }
        var state: String
        var commit: Review.Commit?
        var author: Reviewer?
    }
    struct ReviewRequest: Decodable, Sendable {
        struct Reviewer: Decodable, Sendable {
            var __typename: String
            var login: String?
            var avatarUrl: URL?
            var name: String?
            var slug: String?
        }
        var requestedReviewer: Reviewer?
    }
    struct Comment: Decodable, Sendable {
        var id: String
        var body: String
        var bodyHTML: String?
        var createdAt: Date
        var updatedAt: Date
        var url: URL?
        var isMinimized: Bool
        var minimizedReason: String?
        var viewerCanDelete: Bool?
        var viewerCanUpdate: Bool?
        var viewerDidAuthor: Bool?
        var viewerCanReact: Bool?
        var reactionGroups: [WireReactionGroup]?
        var author: Author?
    }
    /// One item from `timelineItems`; fields not belonging to its `__typename` are nil.
    struct TimelineItem: Decodable, Sendable {
        struct Commit: Decodable, Sendable {
            struct GitAuthor: Decodable, Sendable {
                var name: String?
                var user: WireActor?
            }
            struct Parent: Decodable, Sendable { var oid: String }
            var oid: String
            var abbreviatedOid: String
            var messageHeadline: String
            var committedDate: Date
            var parents: Nodes<Parent>
            var author: GitAuthor?
        }
        struct ShortCommit: Decodable, Sendable { var abbreviatedOid: String }
        struct RequestedReviewer: Decodable, Sendable {
            var __typename: String
            var login: String?
            var name: String?
            var slug: String?
            var displayName: String? {
                if __typename == "Team" { return name ?? slug }
                return login
            }
        }
        struct DismissedReview: Decodable, Sendable {
            var author: WireActor?
        }
        struct ReferenceSource: Decodable, Sendable {
            struct Repository: Decodable, Sendable { var nameWithOwner: String }
            var __typename: String
            var number: Int?
            var title: String?
            var url: URL?
            var repository: Repository?
        }
        struct Label: Decodable, Sendable {
            var name: String
            var color: String?
        }
        struct Assignee: Decodable, Sendable {
            var __typename: String
            var login: String?
        }
        var __typename: String
        var id: String
        var url: URL?
        var commit: Commit?
        var createdAt: Date?
        var actor: WireActor?
        var beforeCommit: ShortCommit?
        var afterCommit: ShortCommit?
        var requestedReviewer: RequestedReviewer?
        var dismissalMessage: String?
        var review: DismissedReview?
        var mergeRefName: String?
        var mergeCommit: ShortCommit?
        var previousTitle: String?
        var currentTitle: String?
        var previousRefName: String?
        var currentRefName: String?
        var headRefName: String?
        var isCrossRepository: Bool?
        var source: ReferenceSource?
        var label: Label?
        var assignee: Assignee?
    }
    struct TimelinePage: Decodable, Sendable {
        var pageInfo: PageInfo?
        var nodes: [TimelineItem]
    }
    struct CheckCommit: Decodable, Sendable {
        struct Commit: Decodable, Sendable {
            struct Rollup: Decodable, Sendable { var contexts: Nodes<WireCheckContext> }
            var statusCheckRollup: Rollup?
        }
        var commit: Commit
    }
    struct WireStackEntryRef: Decodable, Sendable {
        var position: Int
    }
    struct WireStack: Decodable, Sendable {
        struct Entry: Decodable, Sendable {
            struct Pull: Decodable, Sendable {
                struct RollupCommit: Decodable, Sendable {
                    struct Commit: Decodable, Sendable {
                        struct Rollup: Decodable, Sendable { var state: String? }
                        var statusCheckRollup: Rollup?
                    }
                    var commit: Commit
                }
                var number: Int
                var title: String
                var state: String
                var isDraft: Bool
                var reviewDecision: String?
                var headRefName: String?
                var url: URL?
                var commits: Nodes<RollupCommit>?
            }
            var position: Int
            var pullRequest: Pull?
        }
        var number: Int
        var size: Int
        var baseRefName: String
        var entries: Nodes<Entry>
    }

    var additions: Int
    var deletions: Int
    var changedFiles: Int
    var body: String
    var bodyHTML: String?
    var viewerCanReact: Bool?
    var reactionGroups: [WireReactionGroup]?
    var baseRefName: String
    var baseRefOid: String
    var headRefName: String
    var headRefOid: String
    var isCrossRepository: Bool
    var headRepositoryOwner: Owner?
    var viewerDidAuthor: Bool
    var pendingReviews: Nodes<WirePendingReview>
    var viewerLatestReview: WireViewerReview?
    var files: Page<WireViewedFile>?
    var reviewThreads: Page<WireThread>
    var reviews: Nodes<Review>
    var latestReviews: Nodes<LatestReview>?
    var reviewRequests: Nodes<ReviewRequest>?
    var comments: Nodes<Comment>
    var timelineItems: TimelinePage
    var checkCommit: Nodes<CheckCommit>
    var stackEntry: WireStackEntryRef?
    var stack: WireStack?

    func activity(
        summary: PullSummary,
        timeline: [TimelineItem],
        handled: Set<String>,
        threads: [ReviewThread]
    ) -> [ActivityEntry] {
        func isAutomated(_ id: String, _ author: Author?) -> Bool {
            handled.contains(id) || author?.__typename == "Bot"
        }
        var inlineByID: [String: InlineComment] = [:]
        for thread in threads {
            let starter = thread.comments.first?.author?.login ?? "ghost"
            for (index, comment) in thread.comments.enumerated() {
                let replyTo = index > 0 && starter != comment.author?.login ? starter : nil
                inlineByID[comment.id] = InlineComment(
                    threadID: thread.id, path: thread.path, line: thread.line, replyTo: replyTo, comment: comment,
                    isResolved: thread.isResolved, isOutdated: thread.isOutdated)
            }
        }
        let firstDraftEvent = timeline.first {
            $0.__typename == "ReadyForReviewEvent" || $0.__typename == "ConvertToDraftEvent"
        }
        let openedAsDraft: Bool =
            switch firstDraftEvent?.__typename {
            case "ReadyForReviewEvent": true
            case "ConvertToDraftEvent": false
            default: summary.isDraft
            }
        var entries: [ActivityEntry] = [
            ActivityEntry(
                id: "opened:\(summary.id)",
                author: summary.author,
                date: summary.createdAt,
                kind: .opened(draft: openedAsDraft))
        ]
        entries += comments.nodes.map {
            MarkdownImageMap.shared.register(body: $0.body, bodyHTML: $0.bodyHTML)
            MarkdownReferenceMap.shared.register(bodyHTML: $0.bodyHTML)
            return ActivityEntry(
                id: $0.id, author: $0.author?.actor, date: $0.createdAt, kind: .comment, body: $0.body,
                isAutomated: isAutomated($0.id, $0.author),
                hiddenReason: hiddenReason(isMinimized: $0.isMinimized, reason: $0.minimizedReason),
                reactions: ($0.reactionGroups ?? []).compactMap(\.group),
                viewerCanReact: $0.viewerCanReact ?? false,
                viewerCanUpdate: ($0.viewerCanUpdate ?? false) && ($0.viewerDidAuthor ?? false),
                viewerCanDelete: $0.viewerCanDelete ?? false)
        }
        for review in reviews.nodes {
            MarkdownImageMap.shared.register(body: review.body, bodyHTML: review.bodyHTML)
            MarkdownReferenceMap.shared.register(bodyHTML: review.bodyHTML)
            guard let date = review.submittedAt, let state = ReviewState(rawValue: review.state) else { continue }
            let count = review.comments.totalCount
            if state == .commented && review.body.isEmpty && count == 0 { continue }
            let inline = review.comments.nodes.compactMap { inlineByID[$0.id] }
            entries.append(
                ActivityEntry(
                    id: review.id, author: review.author?.actor, date: date,
                    kind: .review(state, inlineComments: count, inline: inline),
                    body: review.body, isAutomated: isAutomated(review.id, review.author),
                    hiddenReason: hiddenReason(isMinimized: review.isMinimized, reason: review.minimizedReason),
                    reactions: (review.reactionGroups ?? []).compactMap(\.group),
                    viewerCanReact: review.viewerCanReact ?? false,
                    viewerCanUpdate: (review.viewerCanUpdate ?? false) && (review.viewerDidAuthor ?? false)))
        }
        let mergedDates = timeline.compactMap { $0.__typename == "MergedEvent" ? $0.createdAt : nil }
        var commits: [TimelineCommit] = []
        for item in timeline {
            if let commit = item.commit {
                let author = commit.author?.user?.actor ?? commit.author?.name.map { Actor(login: $0) }
                commits.append(
                    TimelineCommit(
                        id: item.id, author: author,
                        commit: PushedCommit(
                            oid: commit.oid, shortOid: commit.abbreviatedOid, headline: commit.messageHeadline, url: item.url,
                            date: commit.committedDate)))
                continue
            }
            guard let date = item.createdAt else { continue }
            let actor = item.actor?.actor
            switch item.__typename {
            case "HeadRefForcePushedEvent":
                entries.append(
                    ActivityEntry(
                        id: item.id, author: actor, date: date,
                        kind: .forcePush(before: item.beforeCommit?.abbreviatedOid, after: item.afterCommit?.abbreviatedOid)))
            case "ReadyForReviewEvent":
                entries.append(ActivityEntry(id: item.id, author: actor, date: date, kind: .readyForReview))
            case "ConvertToDraftEvent":
                entries.append(ActivityEntry(id: item.id, author: actor, date: date, kind: .convertedToDraft))
            case "ReviewRequestedEvent":
                if let reviewer = item.requestedReviewer?.displayName {
                    entries.append(
                        ActivityEntry(id: item.id, author: actor, date: date, kind: .reviewRequested(reviewer: reviewer)))
                }
            case "ReviewRequestRemovedEvent":
                if let reviewer = item.requestedReviewer?.displayName {
                    entries.append(
                        ActivityEntry(
                            id: item.id, author: actor, date: date, kind: .reviewRequestRemoved(reviewer: reviewer)))
                }
            case "ReviewDismissedEvent":
                entries.append(
                    ActivityEntry(
                        id: item.id, author: actor, date: date,
                        kind: .reviewDismissed(reviewAuthor: item.review?.author?.login),
                        body: item.dismissalMessage ?? ""))
            case "MergedEvent":
                entries.append(
                    ActivityEntry(
                        id: item.id, author: actor, date: date,
                        kind: .merged(commit: item.mergeCommit?.abbreviatedOid, target: item.mergeRefName)))
            case "ClosedEvent":
                // GitHub emits ClosedEvent alongside MergedEvent when merging; skip the duplicate.
                if mergedDates.contains(where: { abs($0.timeIntervalSince(date)) <= 2 }) { continue }
                entries.append(ActivityEntry(id: item.id, author: actor, date: date, kind: .closed))
            case "ReopenedEvent":
                entries.append(ActivityEntry(id: item.id, author: actor, date: date, kind: .reopened))
            case "RenamedTitleEvent":
                if let from = item.previousTitle, let to = item.currentTitle {
                    entries.append(
                        ActivityEntry(id: item.id, author: actor, date: date, kind: .renamed(from: from, to: to)))
                }
            case "BaseRefChangedEvent":
                if let from = item.previousRefName, let to = item.currentRefName {
                    entries.append(
                        ActivityEntry(id: item.id, author: actor, date: date, kind: .baseRefChanged(from: from, to: to)))
                }
            case "HeadRefDeletedEvent":
                if let branch = item.headRefName {
                    entries.append(
                        ActivityEntry(id: item.id, author: actor, date: date, kind: .headRefDeleted(branch: branch)))
                }
            case "HeadRefRestoredEvent":
                entries.append(ActivityEntry(id: item.id, author: actor, date: date, kind: .headRefRestored))
            case "AutoMergeEnabledEvent":
                entries.append(ActivityEntry(id: item.id, author: actor, date: date, kind: .autoMerge(enabled: true)))
            case "AutoMergeDisabledEvent":
                entries.append(ActivityEntry(id: item.id, author: actor, date: date, kind: .autoMerge(enabled: false)))
            case "AddedToMergeQueueEvent":
                entries.append(ActivityEntry(id: item.id, author: actor, date: date, kind: .mergeQueue(added: true)))
            case "RemovedFromMergeQueueEvent":
                entries.append(ActivityEntry(id: item.id, author: actor, date: date, kind: .mergeQueue(added: false)))
            case "CrossReferencedEvent":
                if let source = item.source, let number = source.number, let title = source.title {
                    MarkdownReferenceMap.shared.register(url: source.url)
                    let repo = item.isCrossRepository == true ? source.repository?.nameWithOwner : nil
                    entries.append(
                        ActivityEntry(
                            id: item.id, author: actor, date: date,
                            kind: .crossReferenced(number: number, title: title, repo: repo, url: source.url)))
                }
            case "LabeledEvent":
                if let label = item.label {
                    entries.append(
                        ActivityEntry(
                            id: item.id, author: actor, date: date,
                            kind: .labeled(name: label.name, color: label.color, added: true)))
                }
            case "UnlabeledEvent":
                if let label = item.label {
                    entries.append(
                        ActivityEntry(
                            id: item.id, author: actor, date: date,
                            kind: .labeled(name: label.name, color: label.color, added: false)))
                }
            case "AssignedEvent":
                if let assignee = item.assignee?.login {
                    entries.append(
                        ActivityEntry(
                            id: item.id, author: actor, date: date, kind: .assigned(assignee: assignee, added: true)))
                }
            case "UnassignedEvent":
                if let assignee = item.assignee?.login {
                    entries.append(
                        ActivityEntry(
                            id: item.id, author: actor, date: date, kind: .assigned(assignee: assignee, added: false)))
                }
            default:
                break
            }
        }
        return buildActivity(withoutStatusReports(entries, handled: handled), commits: commits)
    }

    func pullCommits(from timeline: [TimelineItem]) -> [PullCommit] {
        timeline.compactMap { item in
            guard let commit = item.commit else { return nil }
            return PullCommit(
                oid: commit.oid, shortOid: commit.abbreviatedOid, headline: commit.messageHeadline, url: item.url,
                date: commit.committedDate,
                author: commit.author?.user?.actor ?? commit.author?.name.map { Actor(login: $0) },
                parentOid: commit.parents.nodes.first?.oid)
        }
    }
}

private struct RestFile: Decodable, Sendable {
    var filename: String
    var previous_filename: String?
    var status: String
    var additions: Int
    var deletions: Int
    var patch: String?
}

private struct RepositoryEnvelope<T: Decodable & Sendable>: Decodable, Sendable {
    struct Repository: Decodable, Sendable { var pullRequest: T? }
    var repository: Repository?
}

/// Remembers merge bases: the answer for a pair of commits never changes.
private actor MergeBaseCache {
    static let shared = MergeBaseCache()
    private var known: [String: String] = [:]

    func get(_ key: String) -> String? { known[key] }
    func set(_ key: String, _ value: String) { known[key] = value }
}

// MARK: - Requests

extension GitHubClient {
    private func variables(_ ref: PullRef, cursor: String? = nil) -> [String: JSON] {
        var out: [String: JSON] = ["owner": .string(ref.owner), "repo": .string(ref.repo), "number": .int(ref.number)]
        if let cursor { out["cursor"] = .string(cursor) }
        return out
    }

    public func viewer() async throws -> Viewer {
        struct Response: Decodable, Sendable {
            struct Wire: Decodable, Sendable {
                var login: String
                var name: String?
                var avatarUrl: URL?
            }
            var viewer: Wire
        }
        let wire = try await graphql(Queries.viewer, as: Response.self).viewer
        return Viewer(login: wire.login, name: wire.name, avatarURL: wire.avatarUrl)
    }

    public func inboxSection(_ id: InboxSectionID) async throws -> InboxSection {
        let result = try await searchPulls(id.search)
        return InboxSection(id: id.rawValue, total: result.total, pulls: result.pulls)
    }

    public func inboxSection(_ section: CustomSection) async throws -> InboxSection {
        let results = try await withThrowingTaskGroup(of: (total: Int, pulls: [PullSummary]).self) { group in
            for query in section.rules.queries { group.addTask { try await self.searchPulls(query) } }
            return try await group.reduce(into: []) { $0.append($1) }
        }
        let merged = mergeSearches(results, limit: 50)
        return InboxSection(id: section.id, total: merged.total, pulls: merged.pulls)
    }

    public func triageList(_ list: TriageList) async throws -> InboxSection {
        let queries = list.queries
        guard !queries.isEmpty else { return InboxSection(id: list.id, total: 0, pulls: []) }
        let results = try await withThrowingTaskGroup(of: (total: Int, pulls: [PullSummary]).self) { group in
            for query in queries { group.addTask { try await self.searchPulls(query) } }
            return try await group.reduce(into: []) { $0.append($1) }
        }
        let merged = mergeTriageSearches(results, sort: list.sort, limit: 50)
        return InboxSection(id: list.id, total: merged.total, pulls: merged.pulls)
    }

    /// Up to 100 pull requests by node id, leaving out any GitHub cannot find.
    public func summaries(_ ids: [String]) async throws -> [PullSummary] {
        guard !ids.isEmpty else { return [] }
        struct Response: Decodable, Sendable {
            var nodes: [MaybeSummary]
        }
        let response = try await graphql(
            Queries.pullSummaries, variables: ["ids": .array(ids.prefix(100).map { .string($0) })],
            as: Response.self, allowMissing: true)
        let list = response.nodes.compactMap { $0.value?.summary }
        cache?.recordSummaries(list)
        return list
    }

    func searchPulls(_ query: String) async throws -> (total: Int, pulls: [PullSummary]) {
        struct Response: Decodable, Sendable {
            struct Search: Decodable, Sendable {
                var issueCount: Int
                var nodes: [MaybeSummary]
            }
            var search: Search
        }
        let search = try await graphql(Queries.inboxSection, variables: ["query": .string(query)], as: Response.self)
            .search
        let pulls = search.nodes.compactMap { $0.value?.summary }
        cache?.recordSummaries(pulls)
        return (search.issueCount, pulls)
    }

    private func filePage(_ ref: PullRef, _ page: Int) async throws -> [RestFile] {
        try await rest("/repos/\(ref.owner)/\(ref.repo)/pulls/\(ref.number)/files?per_page=\(pageSize)&page=\(page)")
    }

    private func fetchCommentReactors(ids: [String]) async -> [String: [ReactionGroup]] {
        struct Node: Decodable, Sendable {
            var id: String?
            var reactionGroups: [WireReactionGroup]?
        }
        struct Response: Decodable, Sendable { var nodes: [Node?] }

        var byID: [String: [ReactionGroup]] = [:]
        var offset = 0
        while offset < ids.count {
            let batch = Array(ids[offset..<min(offset + 100, ids.count)])
            offset += 100
            guard
                let data: Response = try? await graphql(
                    Queries.commentReactors,
                    variables: ["ids": .array(batch.map { .string($0) })],
                    allowMissing: true
                )
            else { continue }
            for node in data.nodes {
                guard let id = node?.id, let groups = node?.reactionGroups else { continue }
                byID[id] = groups.compactMap(\.group)
            }
        }
        return byID
    }

    private func remainingViewedStates(_ ref: PullRef, after first: PageInfo?) async throws -> [WireViewedFile] {
        struct Files: Decodable, Sendable { var files: Page<WireViewedFile> }
        var out: [WireViewedFile] = []
        var page = first
        while let current = page, current.hasNextPage, let cursor = current.endCursor {
            let data = try await graphql(
                Queries.pullFilesPage, variables: variables(ref, cursor: cursor),
                as: RepositoryEnvelope<Files>.self)
            guard let files = data.repository?.pullRequest?.files else { break }
            out += files.nodes
            page = files.pageInfo
        }
        return out
    }

    private func remainingThreads(_ ref: PullRef, after first: PageInfo) async throws -> [WireThread] {
        struct Threads: Decodable, Sendable { var reviewThreads: Page<WireThread> }
        var out: [WireThread] = []
        var page = first
        while page.hasNextPage, let cursor = page.endCursor {
            let data = try await graphql(
                Queries.pullThreadsPage, variables: variables(ref, cursor: cursor),
                as: RepositoryEnvelope<Threads>.self)
            guard let threads = data.repository?.pullRequest?.reviewThreads else { break }
            out += threads.nodes
            page = threads.pageInfo
        }
        return out
    }

    private func remainingTimelineItems(
        _ ref: PullRef, after first: PageInfo?
    ) async throws -> [WirePull.TimelineItem] {
        struct Timeline: Decodable, Sendable { var timelineItems: WirePull.TimelinePage }
        var out: [WirePull.TimelineItem] = []
        var page = first
        var pages = 0
        while let current = page, current.hasNextPage, let cursor = current.endCursor, pages < 5 {
            pages += 1
            let data = try await graphql(
                Queries.pullTimelinePage, variables: variables(ref, cursor: cursor),
                as: RepositoryEnvelope<Timeline>.self)
            guard let items = data.repository?.pullRequest?.timelineItems else { break }
            out += items.nodes
            page = items.pageInfo
        }
        return out
    }

    public func pull(_ ref: PullRef) async throws -> PullDetail {
        struct Combined: Decodable, Sendable {
            var summary: WireSummary
            var detail: WirePull

            init(from decoder: Decoder) throws {
                summary = try WireSummary(from: decoder)
                detail = try WirePull(from: decoder)
            }
        }

        // The first page of files does not depend on the GraphQL result, so start both together.
        async let firstFiles = filePage(ref, 1)
        let data: RepositoryEnvelope<Combined>
        do {
            data = try await graphql(Queries.pull, variables: variables(ref))
        } catch {
            _ = try? await firstFiles
            throw error
        }
        guard let combined = data.repository?.pullRequest else {
            _ = try? await firstFiles
            throw GitHubError("Pull request not found", status: 404)
        }
        let pull = combined.detail

        let listed = min(pull.changedFiles, maxFiles)
        let pageCount = (listed + pageSize - 1) / pageSize
        async let moreViewed = remainingViewedStates(ref, after: pull.files?.pageInfo)
        async let moreThreads = remainingThreads(ref, after: pull.reviewThreads.pageInfo)
        async let moreTimeline = remainingTimelineItems(ref, after: pull.timelineItems.pageInfo)
        let laterFiles = try await withThrowingTaskGroup(of: (Int, [RestFile]).self) { group in
            for page in stride(from: 2, through: pageCount, by: 1) {
                group.addTask { (page, try await filePage(ref, page)) }
            }
            var pages: [(Int, [RestFile])] = []
            for try await page in group { pages.append(page) }
            return pages.sorted { $0.0 < $1.0 }.flatMap(\.1)
        }

        var viewed: [String: Bool] = [:]
        for file in (pull.files?.nodes ?? []) + (try await moreViewed) {
            viewed[file.path] = file.viewerViewedState == "VIEWED"
        }

        let files = (try await firstFiles + laterFiles).map { file in
            ChangedFile(
                path: file.filename, previousPath: file.previous_filename, status: file.status,
                additions: file.additions, deletions: file.deletions, patch: file.patch,
                viewed: viewed[file.filename] ?? false)
        }

        var threads = (pull.reviewThreads.nodes + (try await moreThreads)).map(\.thread)
        let reactedCommentIDs = threads.flatMap { $0.comments }.compactMap { $0.reactions.isEmpty ? nil : $0.id }
        if !reactedCommentIDs.isEmpty {
            let reactorsByComment = await fetchCommentReactors(ids: reactedCommentIDs)
            if !reactorsByComment.isEmpty {
                for t in threads.indices {
                    for c in threads[t].comments.indices {
                        if let hydrated = reactorsByComment[threads[t].comments[c].id] {
                            threads[t].comments[c].reactions = hydrated
                        }
                    }
                }
            }
        }
        let timeline = pull.timelineItems.nodes + (try await moreTimeline)
        let openCodexFindings = threads.filter { !$0.isResolved && $0.comments.first?.author?.login == codexLogin }.count
        let openGreptileFindings = threads.filter { !$0.isResolved && $0.comments.first?.author?.login == greptileLogin }.count
        let greptileApproved = (pull.latestReviews?.nodes ?? []).contains {
            $0.author?.login == greptileLogin && $0.state == "APPROVED"
        }
        let pullReactions = (pull.reactionGroups ?? []).compactMap(\.group)
        let greptileThumbsUp = pullReactions.contains {
            $0.content == .thumbsUp
                && $0.users.contains { $0.caseInsensitiveCompare(greptileLogin) == .orderedSame }
        }
        let posts =
            pull.comments.nodes.map {
                // Services edit one comment as they go, so its last edit is the news.
                BotPost(
                    id: $0.id, login: $0.author?.login ?? "", avatarURL: $0.author?.avatarUrl, body: $0.body,
                    url: $0.url, date: $0.updatedAt)
            }
            + pull.reviews.nodes.map {
                BotPost(
                    id: $0.id, login: $0.author?.login ?? "", avatarURL: $0.author?.avatarUrl, body: $0.body,
                    url: $0.url, date: $0.submittedAt ?? .distantPast, commitOid: $0.commit?.oid)
            }
        let (bots, handled, previews) = summarizeBots(
            posts,
            openCodexFindings: openCodexFindings,
            openGreptileFindings: openGreptileFindings,
            greptileApproved: greptileApproved,
            greptileThumbsUp: greptileThumbsUp
        )

        var summary = combined.summary.summary
        summary.openThreadCount = threads.filter { !$0.isResolved }.count
        let activity = pull.activity(summary: summary, timeline: timeline, handled: handled, threads: threads)

        // A pending request wins over an earlier review: the author is waiting on a re-review.
        var reviewers: [String: ReviewerState] = [:]
        var reviewerOrder: [String] = []
        func setReviewer(_ key: String, _ state: ReviewerState) {
            if reviewers[key] == nil { reviewerOrder.append(key) }
            reviewers[key] = state
        }
        for review in pull.latestReviews?.nodes ?? [] {
            guard let author = review.author, !isSummarizedBot(author.login) else { continue }
            setReviewer(
                author.login,
                ReviewerState(
                    reviewer: author.actor,
                    state: ReviewState(rawValue: review.state),
                    reviewedOid: review.commit?.oid,
                    isBot: author.__typename == "Bot"
                )
            )
        }
        for request in pull.reviewRequests?.nodes ?? [] {
            guard let who = request.requestedReviewer else { continue }
            if who.__typename == "Team", let name = who.name {
                setReviewer(
                    "team:\(who.slug ?? name)",
                    ReviewerState(reviewer: Actor(login: name, avatarURL: who.avatarUrl), state: nil, teamSlug: who.slug)
                )
            } else if let login = who.login {
                setReviewer(
                    login,
                    ReviewerState(
                        reviewer: Actor(login: login, avatarURL: who.avatarUrl),
                        state: nil,
                        isBot: who.__typename == "Bot"
                    )
                )
            }
        }

        let headLabel =
            if pull.isCrossRepository, let owner = pull.headRepositoryOwner {
                "\(owner.login):\(pull.headRefName)"
            } else {
                pull.headRefName
            }

        let lastViewerReview = pull.reviews.nodes.last { $0.viewerDidAuthor == true && $0.commit != nil }
        MarkdownImageMap.shared.register(body: pull.body, bodyHTML: pull.bodyHTML)
        MarkdownReferenceMap.shared.register(bodyHTML: pull.bodyHTML)

        let stack: PullStack? = pull.stack.map { wire in
            let entries: [PullStackEntry] = wire.entries.nodes
                .compactMap { node -> PullStackEntry? in
                    guard let pr = node.pullRequest, let state = PullState(rawValue: pr.state) else { return nil }
                    let checkState = pr.commits?.nodes.first?.commit.statusCheckRollup?.state.flatMap(CheckState.init)
                    return PullStackEntry(
                        position: node.position,
                        number: pr.number,
                        title: pr.title,
                        state: state,
                        isDraft: pr.isDraft,
                        reviewDecision: pr.reviewDecision.flatMap(ReviewDecision.init),
                        checkState: checkState,
                        headRefName: pr.headRefName,
                        url: pr.url
                    )
                }
                .sorted { $0.position < $1.position }
            let position =
                pull.stackEntry?.position
                ?? entries.first(where: { $0.number == summary.ref.number })?.position
                ?? 1
            return PullStack(
                number: wire.number,
                size: max(wire.size, entries.count),
                position: position,
                baseRefName: wire.baseRefName,
                entries: entries
            )
        }

        let detail = PullDetail(
            summary: summary,
            additions: pull.additions,
            deletions: pull.deletions,
            changedFiles: pull.changedFiles,
            body: pull.body,
            reactions: (pull.reactionGroups ?? []).compactMap(\.group),
            viewerCanReact: pull.viewerCanReact ?? false,
            baseRefName: pull.baseRefName,
            baseOid: pull.baseRefOid,
            headLabel: headLabel,
            headOid: pull.headRefOid,
            commitCount: combined.summary.commits.totalCount,
            commits: pull.pullCommits(from: timeline),
            viewerDidAuthor: pull.viewerDidAuthor,
            pendingReviewID: pull.pendingReviews.nodes.first(where: \.viewerDidAuthor)?.id,
            viewerHasReviewed: pull.viewerLatestReview.map { $0.state != "PENDING" } ?? false,
            viewerLatestReview: pull.viewerLatestReview.flatMap { ReviewState(rawValue: $0.state) }
                .flatMap { $0 == .pending ? nil : $0 },
            viewerReviewedOid: lastViewerReview?.commit?.oid,
            viewerReviewedAt: lastViewerReview?.submittedAt,
            files: files,
            filesTruncated: pull.changedFiles > files.count,
            threads: threads,
            activity: activity,
            bots: bots,
            reviewers: reviewerOrder.compactMap { reviewers[$0] },
            checks: pull.checkCommit.nodes.first?.commit.statusCheckRollup?.contexts.nodes.map(\.item) ?? [],
            previewPages: previewPages(previews, description: pull.body),
            agentSessions: agentSessionLinks(
                description: pull.body,
                comments: pull.comments.nodes.filter { !handled.contains($0.id) }.map(\.body)
            ),
            stack: stack
        )
        cache?.recordPull(detail)
        return detail
    }

    /// Lists the files changed from `base` to `head`, where `base` is an ancestor
    /// of `head`: the diff of the commits after `base` up to and including `head`.
    public func compare(_ ref: PullRef, base: String, head: String) async throws -> CompareResult {
        struct Response: Decodable, Sendable { var files: [RestFile]? }
        let response = try await rest(
            "/repos/\(ref.owner)/\(ref.repo)/compare/\(base)...\(head)?per_page=1", as: Response.self)
        let files = (response.files ?? []).map {
            ChangedFile(
                path: $0.filename, previousPath: $0.previous_filename, status: $0.status, additions: $0.additions,
                deletions: $0.deletions, patch: $0.patch)
        }
        // GitHub's compare lists at most 300 files.
        return CompareResult(files: files, truncated: files.count >= 300)
    }

    /// Finds the commit a pull request's diff is taken against: the merge base of
    /// the base branch and the head.
    public func mergeBase(_ ref: PullRef, base: String, head: String) async throws -> String {
        struct Response: Decodable, Sendable {
            struct Commit: Decodable, Sendable { var sha: String }
            var merge_base_commit: Commit
        }
        let key = "\(ref.owner)/\(ref.repo):\(base)...\(head)"
        if let known = await MergeBaseCache.shared.get(key) { return known }
        let sha = try await rest(
            "/repos/\(ref.owner)/\(ref.repo)/compare/\(base)...\(head)?per_page=1", as: Response.self
        ).merge_base_commit.sha
        await MergeBaseCache.shared.set(key, sha)
        return sha
    }
}

private final class FileContentCache: @unchecked Sendable {
    static let shared = FileContentCache()
    private let lock = NSLock()
    private var entries: [String: FileContent] = [:]
    private var order: [String] = []
    private static let maxEntries = 512

    private func key(_ ref: PullRef, path: String, sha: String) -> String {
        "\(ref.owner)/\(ref.repo)@\(sha):\(path)"
    }

    func get(_ ref: PullRef, path: String, sha: String) -> FileContent? {
        lock.withLock { entries[key(ref, path: path, sha: sha)] }
    }

    func set(_ ref: PullRef, path: String, sha: String, value: FileContent) {
        let k = key(ref, path: path, sha: sha)
        lock.withLock {
            if entries[k] == nil {
                order.append(k)
                if order.count > Self.maxEntries {
                    let oldest = order.removeFirst()
                    entries.removeValue(forKey: oldest)
                }
            }
            entries[k] = value
        }
    }
}

private struct BatchBlobResponse: Decodable {
    struct BlobObject: Decodable {
        var text: String?
        var byteSize: Int?
        var isBinary: Bool?
    }
    struct DynamicKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }
    struct Repo: Decodable {
        var blobs: [String: BlobObject?]
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: DynamicKey.self)
            var result: [String: BlobObject?] = [:]
            for key in container.allKeys {
                result[key.stringValue] = try container.decodeIfPresent(BlobObject.self, forKey: key)
            }
            blobs = result
        }
    }
    var repository: Repo?
}

extension GitHubClient {
    /// Returns a file's cached content synchronously if already warmed in memory.
    public func cachedFileContent(_ ref: PullRef, path: String, sha: String) -> FileContent? {
        FileContentCache.shared.get(ref, path: path, sha: sha)
    }

    /// Loads multiple files' text at a commit in a single GraphQL request per chunk, warming the in-memory cache.
    @discardableResult
    public func fileContents(_ ref: PullRef, paths: [String], sha: String) async throws -> [String: FileContent] {
        var results: [String: FileContent] = [:]
        var missing: [String] = []
        for path in paths {
            if let cached = FileContentCache.shared.get(ref, path: path, sha: sha) {
                results[path] = cached
            } else {
                missing.append(path)
            }
        }
        guard !missing.isEmpty else { return results }

        let chunkSize = 15
        for start in stride(from: 0, to: missing.count, by: chunkSize) {
            let chunk = Array(missing[start..<min(start + chunkSize, missing.count)])
            var varDecls = ["$owner: String!", "$repo: String!"]
            var fields: [String] = []
            var variables: [String: JSON] = ["owner": .string(ref.owner), "repo": .string(ref.repo)]
            for (index, path) in chunk.enumerated() {
                varDecls.append("$e\(index): String!")
                fields.append("f\(index): object(expression: $e\(index)) { ... on Blob { text byteSize isBinary } }")
                variables["e\(index)"] = .string("\(sha):\(path)")
            }
            let query = """
                query BatchBlobs(\(varDecls.joined(separator: ", "))) {
                  repository(owner: $owner, name: $repo) {
                    \(fields.joined(separator: "\n    "))
                  }
                }
                """
            let response = try await graphql(query, variables: variables, as: BatchBlobResponse.self, allowMissing: true)
            guard let blobs = response.repository?.blobs else { continue }
            for (index, path) in chunk.enumerated() {
                let alias = "f\(index)"
                guard let entry = blobs[alias] else { continue }
                let resolved: FileContent?
                if let blob = entry {
                    if blob.isBinary == true {
                        resolved = FileContent(text: nil, reason: .binary)
                    } else if let size = blob.byteSize, size > maxTextBytes {
                        resolved = FileContent(text: nil, reason: .tooLarge)
                    } else if let text = blob.text {
                        resolved = FileContent(text: text, reason: nil)
                    } else if blob.byteSize == 0 {
                        resolved = FileContent(text: "", reason: nil)
                    } else {
                        // Non-UTF8 or non-blob (e.g. submodule); leave uncached so REST handles it.
                        resolved = nil
                    }
                } else {
                    resolved = FileContent(text: nil, reason: .missing)
                }
                if let resolved {
                    FileContentCache.shared.set(ref, path: path, sha: sha, value: resolved)
                    results[path] = resolved
                }
            }
        }
        return results
    }
}

/// Loads a file's text at a commit. Content at a commit SHA never changes, so
/// callers may cache the result indefinitely.
extension GitHubClient {
    public func fileContent(_ ref: PullRef, path: String, sha: String) async throws -> FileContent {
        if let cached = FileContentCache.shared.get(ref, path: path, sha: sha) { return cached }
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await restRaw(
                "/repos/\(ref.owner)/\(ref.repo)/contents/\(Self.encodePath(path))?ref=\(sha)",
                accept: "application/vnd.github.raw+json")
        } catch let error as GitHubError where error.status == 404 {
            let missing = FileContent(text: nil, reason: .missing)
            FileContentCache.shared.set(ref, path: path, sha: sha, value: missing)
            return missing
        } catch let error as GitHubError
            where error.status == 403 && error.message.localizedCaseInsensitiveContains("too large")
        {
            // GitHub answers 403 for blobs over its size limit.
            let large = FileContent(text: nil, reason: .tooLarge)
            FileContentCache.shared.set(ref, path: path, sha: sha, value: large)
            return large
        }

        // Submodules and directories come back as JSON descriptions rather than file bytes.
        let result: FileContent
        if response.value(forHTTPHeaderField: "Content-Type")?.contains("application/json") == true {
            result = FileContent(text: nil, reason: .missing)
        } else if data.count > maxTextBytes {
            result = FileContent(text: nil, reason: .tooLarge)
        } else if isBinary(data) {
            result = FileContent(text: nil, reason: .binary)
        } else {
            result = FileContent(text: String(decoding: data, as: UTF8.self), reason: nil)
        }
        FileContentCache.shared.set(ref, path: path, sha: sha, value: result)
        return result
    }

    /// Lists direct files and subdirectories inside `path` at commit `sha`.
    public func directoryEntries(_ ref: PullRef, path: String, sha: String) async throws -> [DirectoryEntry] {
        let normalized = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if let cached = DirectoryEntriesCache.shared.get(ref, path: normalized, sha: sha) {
            return cached
        }
        let query = """
            query DirectoryEntries($owner: String!, $repo: String!, $expr: String!) {
              repository(owner: $owner, name: $repo) {
                object(expression: $expr) {
                  ... on Tree {
                    entries {
                      name
                      type
                    }
                  }
                }
              }
            }
            """
        let response = try await graphql(
            query,
            variables: [
                "owner": .string(ref.owner),
                "repo": .string(ref.repo),
                "expr": .string("\(sha):\(normalized)"),
            ],
            as: DirectoryEntriesResponse.self,
            allowMissing: true
        )
        let prefix = normalized.isEmpty ? "" : "\(normalized)/"
        let entries: [DirectoryEntry] = (response.repository?.object?.entries ?? []).compactMap { entry in
            let kind: DirectoryEntry.Kind
            switch entry.type {
            case "tree": kind = .dir
            case "blob": kind = .file
            default: return nil
            }
            return DirectoryEntry(name: entry.name, path: prefix + entry.name, kind: kind)
        }
        DirectoryEntriesCache.shared.set(ref, path: normalized, sha: sha, value: entries)
        return entries
    }
}

private struct DirectoryEntriesResponse: Decodable {
    struct Repo: Decodable {
        struct TreeObject: Decodable {
            struct Entry: Decodable {
                let name: String
                let type: String
            }
            let entries: [Entry]?
        }
        let object: TreeObject?
    }
    let repository: Repo?
}

private final class DirectoryEntriesCache: @unchecked Sendable {
    static let shared = DirectoryEntriesCache()
    private let lock = NSLock()
    private var values: [String: [DirectoryEntry]] = [:]

    private func key(_ ref: PullRef, path: String, sha: String) -> String {
        "\(ref.owner)/\(ref.repo)#\(sha):\(path)"
    }

    func get(_ ref: PullRef, path: String, sha: String) -> [DirectoryEntry]? {
        lock.lock()
        defer { lock.unlock() }
        return values[key(ref, path: path, sha: sha)]
    }

    func set(_ ref: PullRef, path: String, sha: String, value: [DirectoryEntry]) {
        lock.lock()
        defer { lock.unlock() }
        if values.count >= 500 { values.removeAll(keepingCapacity: true) }
        values[key(ref, path: path, sha: sha)] = value
    }
}

/// Git's own heuristic: a NUL byte in the first 8000 bytes means binary.
public func isBinary(_ data: Data) -> Bool {
    data.prefix(8000).contains(0)
}
