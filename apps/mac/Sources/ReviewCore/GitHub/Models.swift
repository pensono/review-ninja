import Foundation

public struct Actor: Hashable, Codable, Sendable {
    public var login: String
    public var avatarURL: URL?
    public var isBot: Bool

    public init(login: String, avatarURL: URL? = nil, isBot: Bool = false) {
        self.login = login
        self.avatarURL = avatarURL
        self.isBot = isBot
    }

    /// The login GitHub's search API (`author:`) expects. GraphQL strips `[bot]` from `Bot` logins,
    /// while `author:` requires the `[bot]` suffix to match PRs opened by a GitHub App.
    public var searchLogin: String {
        guard isBot, !login.lowercased().hasSuffix("[bot]") else { return login }
        return "\(login)[bot]"
    }

    private enum CodingKeys: String, CodingKey {
        case login, avatarURL, isBot
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        login = try container.decode(String.self, forKey: .login)
        avatarURL = try container.decodeIfPresent(URL.self, forKey: .avatarURL)
        isBot = try container.decodeIfPresent(Bool.self, forKey: .isBot) ?? false
    }
}

public struct Viewer: Hashable, Sendable {
    public var login: String
    public var name: String?
    public var avatarURL: URL?
}

public struct RepoRef: Hashable, Codable, Sendable {
    public var owner: String
    public var repo: String

    public init(owner: String, repo: String) {
        self.owner = owner
        self.repo = repo
    }
}

public struct PullRef: Hashable, Codable, Sendable, CustomStringConvertible {
    public var owner: String
    public var repo: String
    public var number: Int

    public init(owner: String, repo: String, number: Int) {
        self.owner = owner
        self.repo = repo
        self.number = number
    }

    public var repoRef: RepoRef { RepoRef(owner: owner, repo: repo) }

    public var description: String { "\(owner)/\(repo)#\(number)" }

    /// Matches a direct GitHub pull request URL (`https://github.com/owner/repo/pull/123`), excluding
    /// sub-pages like `/commits/<sha>` and comment anchors like `#discussion_r...`.
    public init?(pullURL url: URL) {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host?.lowercased(), host == "github.com" || host == "www.github.com",
              url.fragment == nil,
              url.query == nil
        else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard parts.count == 4,
              parts[2] == "pull",
              let number = Int(parts[3]), number > 0
        else { return nil }
        self.init(owner: parts[0], repo: parts[1], number: number)
    }

    /// Accepts a pull request URL or the `owner/repo#123` shorthand.
    public init?(parsing text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let part = "[A-Za-z0-9_.-]+"
        let patterns = [
            "github\\.com/(\(part))/(\(part))/pull/([0-9]+)",
            "^(\(part))/(\(part))#([0-9]+)$",
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                let match = regex.firstMatch(
                    in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
                let owner = Range(match.range(at: 1), in: trimmed),
                let repo = Range(match.range(at: 2), in: trimmed),
                let number = Range(match.range(at: 3), in: trimmed),
                let value = Int(trimmed[number])
            else { continue }
            self.init(owner: String(trimmed[owner]), repo: String(trimmed[repo]), number: value)
            return
        }
        return nil
    }
}

public enum PullState: String, Codable, Sendable {
    case open = "OPEN"
    case closed = "CLOSED"
    case merged = "MERGED"
}

public enum CheckState: String, Codable, Sendable {
    case success = "SUCCESS"
    case failure = "FAILURE"
    case error = "ERROR"
    case pending = "PENDING"
    case expected = "EXPECTED"

    public var isFailing: Bool { self == .failure || self == .error }
}

public enum ReviewDecision: String, Codable, Sendable {
    case approved = "APPROVED"
    case changesRequested = "CHANGES_REQUESTED"
    case reviewRequired = "REVIEW_REQUIRED"
}

public enum ReviewState: String, Sendable {
    case pending = "PENDING"
    case commented = "COMMENTED"
    case approved = "APPROVED"
    case changesRequested = "CHANGES_REQUESTED"
    case dismissed = "DISMISSED"
}

public enum ReviewEvent: String, Sendable, CaseIterable {
    case comment = "COMMENT"
    case approve = "APPROVE"
    case requestChanges = "REQUEST_CHANGES"
}

public enum DiffSide: String, Sendable {
    case left = "LEFT"
    case right = "RIGHT"
}

public enum ReactionContent: String, CaseIterable, Hashable, Codable, Sendable, Identifiable {
    case thumbsUp = "THUMBS_UP"
    case thumbsDown = "THUMBS_DOWN"
    case laugh = "LAUGH"
    case hooray = "HOORAY"
    case confused = "CONFUSED"
    case heart = "HEART"
    case rocket = "ROCKET"
    case eyes = "EYES"

    public var id: String { rawValue }

    public var emoji: String {
        switch self {
        case .thumbsUp: "👍"
        case .thumbsDown: "👎"
        case .laugh: "😄"
        case .hooray: "🎉"
        case .confused: "😕"
        case .heart: "❤️"
        case .rocket: "🚀"
        case .eyes: "👀"
        }
    }

    public var label: String {
        switch self {
        case .thumbsUp: "Thumbs up"
        case .thumbsDown: "Thumbs down"
        case .laugh: "Laugh"
        case .hooray: "Hooray"
        case .confused: "Confused"
        case .heart: "Heart"
        case .rocket: "Rocket"
        case .eyes: "Eyes"
        }
    }
}

public struct ReactionGroup: Identifiable, Hashable, Codable, Sendable {
    public var content: ReactionContent
    public var count: Int
    public var viewerHasReacted: Bool
    /// Logins of people who reacted (up to the first 10 returned by GitHub).
    public var users: [String]

    public var id: ReactionContent { content }

    public init(content: ReactionContent, count: Int, viewerHasReacted: Bool = false, users: [String] = []) {
        self.content = content
        self.count = count
        self.viewerHasReacted = viewerHasReacted
        self.users = users
    }

    private enum CodingKeys: String, CodingKey {
        case content, count, viewerHasReacted, users
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        content = try container.decode(ReactionContent.self, forKey: .content)
        count = try container.decode(Int.self, forKey: .count)
        viewerHasReacted = try container.decode(Bool.self, forKey: .viewerHasReacted)
        users = try container.decodeIfPresent([String].self, forKey: .users) ?? []
    }

    /// Human-readable summary of who reacted (e.g. `"alice and bob"` or `"alice, bob, and 3 more"`),
    /// falling back to `"\(content.label) (\(count))"` when reactor logins are unavailable.
    public var reactorsTooltip: String {
        guard !users.isEmpty else { return "\(content.label) (\(count))" }
        let remaining = max(0, count - users.count)
        if remaining > 0 {
            return "\(users.joined(separator: ", ")), and \(remaining) more"
        }
        switch users.count {
        case 1: return users[0]
        case 2: return "\(users[0]) and \(users[1])"
        default: return "\(users.dropLast().joined(separator: ", ")), and \(users.last!)"
        }
    }
}

/// Applies an idempotent toggle of `content` to `groups`, keeping GitHub's canonical emoji order.
public func togglingReaction(
    _ content: ReactionContent,
    on: Bool,
    viewer: String? = nil,
    in groups: [ReactionGroup]
) -> [ReactionGroup] {
    var updated = groups
    let trimmedViewer = viewer?.trimmingCharacters(in: .whitespacesAndNewlines)
    let viewerLogin = trimmedViewer?.isEmpty == false ? trimmedViewer : nil
    if let index = updated.firstIndex(where: { $0.content == content }) {
        guard updated[index].viewerHasReacted != on else { return updated }
        let nextCount = updated[index].count + (on ? 1 : -1)
        if nextCount <= 0 {
            updated.remove(at: index)
        } else {
            updated[index].count = nextCount
            updated[index].viewerHasReacted = on
            if let viewerLogin {
                if on {
                    if !updated[index].users.contains(where: {
                        $0.caseInsensitiveCompare(viewerLogin) == .orderedSame
                    }) {
                        updated[index].users.append(viewerLogin)
                    }
                } else {
                    updated[index].users.removeAll {
                        $0.caseInsensitiveCompare(viewerLogin) == .orderedSame
                    }
                }
            }
        }
        return updated
    }
    guard on else { return updated }
    let order = Dictionary(uniqueKeysWithValues: ReactionContent.allCases.enumerated().map { ($1, $0) })
    let newRank = order[content] ?? ReactionContent.allCases.count
    let insertAt = updated.firstIndex { (order[$0.content] ?? ReactionContent.allCases.count) > newRank } ?? updated.endIndex
    updated.insert(
        ReactionGroup(
            content: content,
            count: 1,
            viewerHasReacted: true,
            users: viewerLogin.map { [$0] } ?? []
        ),
        at: insertAt)
    return updated
}

public struct PullLabel: Hashable, Codable, Sendable {
    public var name: String
    /// Six-digit hex color from GitHub without `#` (e.g. `"d73a4a"`).
    public var color: String?

    public init(name: String, color: String? = nil) {
        self.name = name
        self.color = color
    }
}

public struct PullSummary: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var ref: PullRef
    public var title: String
    public var url: URL?
    public var state: PullState
    public var isDraft: Bool
    public var author: Actor?
    public var createdAt: Date
    public var updatedAt: Date
    public var reviewDecision: ReviewDecision?
    public var checkState: CheckState?
    /// Whether the viewer may close, reopen, or change whether it is a draft; nil in summaries kept from before
    /// it was asked for.
    public var viewerCanUpdate: Bool?
    /// The head branch name; nil in summaries kept from before it was asked for.
    public var headRefName: String? = nil
    /// Unresolved review threads on the pull request; nil in summaries kept from before it was asked for.
    public var openThreadCount: Int? = nil
    /// Labels on the pull request; nil in summaries kept from before they were asked for.
    public var labels: [PullLabel]? = nil
}

/// The inbox's own searches; custom sections are searched by their rules instead.
public enum InboxSectionID: String, CaseIterable, Sendable, Identifiable {
    case reviewRequested
    case authored
    case reviewed

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .reviewRequested: "Needs your review"
        case .authored: "Created by you"
        case .reviewed: "Reviewed by you"
        }
    }

    var search: String {
        switch self {
        case .reviewRequested: "is:pr is:open archived:false review-requested:@me sort:updated-desc"
        case .authored: "is:pr is:open archived:false author:@me sort:updated-desc"
        case .reviewed: "is:pr is:open archived:false reviewed-by:@me -author:@me sort:updated-desc"
        }
    }
}

public struct InboxSection: Sendable, Equatable {
    /// An `InboxSectionID`'s raw value, or a custom section's id.
    public var id: String
    public var total: Int
    public var pulls: [PullSummary]
}

public struct ChangedFile: Identifiable, Hashable, Sendable {
    public var path: String
    public var previousPath: String?
    /// GitHub's status for the file: `added`, `removed`, `modified`, `renamed`, and so on.
    public var status: String
    public var additions: Int
    public var deletions: Int
    public var patch: String?
    public var viewed: Bool

    public var id: String { path }

    public init(
        path: String, previousPath: String? = nil, status: String, additions: Int = 0, deletions: Int = 0,
        patch: String? = nil, viewed: Bool = false
    ) {
        self.path = path
        self.previousPath = previousPath
        self.status = status
        self.additions = additions
        self.deletions = deletions
        self.patch = patch
        self.viewed = viewed
    }
}

public enum CommentKind: String, Sendable, Equatable {
    case reviewComment
    case issueComment
    case review
}

public struct ReviewComment: Identifiable, Hashable, Sendable {
    public var id: String
    public var author: Actor?
    /// Markdown source.
    public var body: String
    public var createdAt: Date
    /// True while the comment belongs to the viewer's unsubmitted review.
    public var isPending: Bool
    public var viewerCanDelete: Bool
    public var viewerCanUpdate: Bool
    public var url: URL?
    /// True while the comment is shown optimistically before GitHub confirms it.
    public var isSending: Bool
    public var reactions: [ReactionGroup]
    public var viewerCanReact: Bool

    public init(
        id: String, author: Actor? = nil, body: String, createdAt: Date = .now, isPending: Bool = false,
        viewerCanDelete: Bool = false, viewerCanUpdate: Bool = false, url: URL? = nil, isSending: Bool = false,
        reactions: [ReactionGroup] = [], viewerCanReact: Bool = false
    ) {
        self.id = id
        self.author = author
        self.body = body
        self.createdAt = createdAt
        self.isPending = isPending
        self.viewerCanDelete = viewerCanDelete
        self.viewerCanUpdate = viewerCanUpdate
        self.url = url
        self.isSending = isSending
        self.reactions = reactions
        self.viewerCanReact = viewerCanReact
    }
}

public struct ReviewThread: Identifiable, Hashable, Sendable {
    public var id: String
    public var path: String
    /// Nil when the thread is outdated or about the whole file.
    public var line: Int?
    public var startLine: Int?
    public var side: DiffSide
    public var startSide: DiffSide?
    public var isFileLevel: Bool
    public var isResolved: Bool
    public var isOutdated: Bool
    public var viewerCanReply: Bool
    public var viewerCanResolve: Bool
    public var viewerCanUnresolve: Bool
    public var comments: [ReviewComment]
    /// The code it was left on; empty for a whole file.
    public var excerpt: [ExcerptLine]
    /// The commit its first comment's review looked at, when GitHub says.
    public var reviewedOid: String?
    /// When that review was submitted; nil while it is pending.
    public var reviewedAt: Date?

    public init(
        id: String, path: String, line: Int?, startLine: Int? = nil, side: DiffSide = .right,
        startSide: DiffSide? = nil, isFileLevel: Bool = false, isResolved: Bool = false,
        isOutdated: Bool = false, viewerCanReply: Bool = true, viewerCanResolve: Bool = true,
        viewerCanUnresolve: Bool = false, comments: [ReviewComment] = [], excerpt: [ExcerptLine] = [],
        reviewedOid: String? = nil, reviewedAt: Date? = nil
    ) {
        self.id = id
        self.path = path
        self.line = line
        self.startLine = startLine
        self.side = side
        self.startSide = startSide
        self.isFileLevel = isFileLevel
        self.isResolved = isResolved
        self.isOutdated = isOutdated
        self.viewerCanReply = viewerCanReply
        self.viewerCanResolve = viewerCanResolve
        self.viewerCanUnresolve = viewerCanUnresolve
        self.comments = comments
        self.excerpt = excerpt
        self.reviewedOid = reviewedOid
        self.reviewedAt = reviewedAt
    }
}

public struct PushedCommit: Hashable, Sendable {
    public var oid: String
    public var shortOid: String
    public var headline: String
    public var url: URL?
    public var date: Date

    public init(oid: String, shortOid: String, headline: String, url: URL? = nil, date: Date) {
        self.oid = oid
        self.shortOid = shortOid
        self.headline = headline
        self.url = url
        self.date = date
    }
}

/// A review's comment on the code, with where it was left.
public struct InlineComment: Hashable, Sendable {
    public var threadID: String
    public var path: String
    public var line: Int?
    /// Who started the thread, when the comment is a reply to someone else.
    public var replyTo: String?
    public var comment: ReviewComment
    public var isResolved = false
    public var isOutdated = false
}

/// One item of the pull request's history: a comment, a review, a push, or a lifecycle event.
public struct ActivityEntry: Identifiable, Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case opened(draft: Bool)
        case comment
        /// `inlineComments` counts them all; `inline` has those in threads that were loaded.
        case review(ReviewState, inlineComments: Int, inline: [InlineComment])
        case push([PushedCommit])
        case forcePush(before: String?, after: String?)
        case readyForReview
        case convertedToDraft
        case reviewRequested(reviewer: String)
        case reviewRequestRemoved(reviewer: String)
        case reviewDismissed(reviewAuthor: String?)
        case merged(commit: String?, target: String?)
        case closed
        case reopened
        case renamed(from: String, to: String)
        case baseRefChanged(from: String, to: String)
        case headRefDeleted(branch: String)
        case headRefRestored
        case autoMerge(enabled: Bool)
        case mergeQueue(added: Bool)
        case crossReferenced(number: Int, title: String, repo: String?, url: URL?)
        case labeled(name: String, color: String?, added: Bool)
        case assigned(assignee: String, added: Bool)
    }

    public var id: String
    /// Commit authors without a GitHub account have no avatar.
    public var author: Actor?
    public var date: Date
    public var kind: Kind
    /// Markdown source; empty for pushes and compact events, and for reviews that only left inline comments.
    public var body: String
    /// Posted by an app rather than a person.
    public var isAutomated: Bool
    /// Why the post is hidden on GitHub, such as "outdated"; empty when GitHub gives no reason.
    public var hiddenReason: String?
    /// True while the entry is shown optimistically before GitHub confirms it.
    public var isSending: Bool
    public var reactions: [ReactionGroup]
    public var viewerCanReact: Bool
    public var viewerCanUpdate: Bool
    public var viewerCanDelete: Bool

    public init(
        id: String, author: Actor? = nil, date: Date, kind: Kind, body: String = "", isAutomated: Bool = false,
        hiddenReason: String? = nil, isSending: Bool = false,
        reactions: [ReactionGroup] = [], viewerCanReact: Bool = false, viewerCanUpdate: Bool = false,
        viewerCanDelete: Bool = false
    ) {
        self.id = id
        self.author = author
        self.date = date
        self.kind = kind
        self.body = body
        self.isAutomated = isAutomated
        self.hiddenReason = hiddenReason
        self.isSending = isSending
        self.reactions = reactions
        self.viewerCanReact = viewerCanReact
        self.viewerCanUpdate = viewerCanUpdate
        self.viewerCanDelete = viewerCanDelete
    }

    /// Pushes, lifecycle events, automated posts and hidden posts start collapsed; people's posts start open.
    public var collapsedByDefault: Bool {
        switch kind {
        case .comment, .review: isAutomated || hiddenReason != nil
        case .reviewDismissed: body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        default: true
        }
    }
}

/// A commit as the timeline lists it, before runs of them are gathered into pushes.
public struct TimelineCommit: Sendable {
    public var id: String
    public var author: Actor?
    public var commit: PushedCommit

    public init(id: String, author: Actor?, commit: PushedCommit) {
        self.id = id
        self.author = author
        self.commit = commit
    }
}

/// GitHub's reason for hiding a post, in words: "OFF_TOPIC" is "off topic".
public func hiddenReason(isMinimized: Bool, reason: String?) -> String? {
    guard isMinimized else { return nil }
    return (reason ?? "").lowercased().replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
}

/// Leaves out only special status comments that dedicated UI stands in for, keeping reviews with inline comments.
public func withoutStatusReports(_ entries: [ActivityEntry], handled: Set<String>) -> [ActivityEntry] {
    entries.filter { entry in
        guard handled.contains(entry.id) else { return true }
        if case .review(_, let count, _) = entry.kind { return count > 0 }
        return false
    }
}

/// Orders the posts and force pushes with the commits, gathering each run of
/// commits by one author with nothing between them into a push, and each run of
/// body-less inline comment reviews by one author into a single review entry.
/// GitHub doesn't say when commits were pushed, so their commit dates stand in.
public func buildActivity(_ entries: [ActivityEntry], commits: [TimelineCommit]) -> [ActivityEntry] {
    enum Item {
        case entry(ActivityEntry)
        case commit(TimelineCommit)
        /// Opening the pull request always comes first, even when initial commits predate PR creation.
        var priority: Int {
            if case .entry(let entry) = self, case .opened = entry.kind { return 0 }
            return 1
        }
        var date: Date {
            switch self {
            case .entry(let entry): entry.date
            case .commit(let commit): commit.commit.date
            }
        }
    }
    let items = (entries.map(Item.entry) + commits.map(Item.commit)).enumerated()
        .sorted {
            ($0.element.priority, $0.element.date, $0.offset) < ($1.element.priority, $1.element.date, $1.offset)
        }
        .map(\.element)
    var out: [ActivityEntry] = []
    for item in items {
        switch item {
        case .entry(let entry):
            if let last = out.last, canGroupInlineReviews(last, entry),
                case .review(_, let prevCount, let prevInline) = last.kind,
                case .review(_, let nextCount, let nextInline) = entry.kind
            {
                out[out.count - 1].kind = .review(
                    .commented, inlineComments: prevCount + nextCount, inline: prevInline + nextInline)
                out[out.count - 1].date = entry.date
            } else {
                out.append(entry)
            }
        case .commit(let timeline):
            if let last = out.last, case .push(let pushed) = last.kind, last.author?.login == timeline.author?.login {
                out[out.count - 1].kind = .push(pushed + [timeline.commit])
                out[out.count - 1].date = timeline.commit.date
            } else {
                out.append(
                    ActivityEntry(id: timeline.id, author: timeline.author, date: timeline.commit.date, kind: .push([timeline.commit])))
            }
        }
    }
    return out
}

private func canGroupInlineReviews(_ a: ActivityEntry, _ b: ActivityEntry) -> Bool {
    guard let login = a.author?.login, login == b.author?.login,
        a.isAutomated == b.isAutomated, a.hiddenReason == nil, b.hiddenReason == nil,
        a.reactions.isEmpty, b.reactions.isEmpty,
        a.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        b.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        case .review(.commented, let aCount, _) = a.kind, aCount > 0,
        case .review(.commented, let bCount, _) = b.kind, bCount > 0
    else { return false }
    return true
}

public enum BotStatus: Int, Comparable, Sendable {
    case neutral, success, warning, pending, failure

    public static func < (a: BotStatus, b: BotStatus) -> Bool { a.rawValue < b.rawValue }
}

public struct BotLink: Hashable, Sendable {
    public var label: String
    public var url: URL
    /// When what the link points to last changed, if the service says.
    public var date: Date?

    public init(label: String, url: URL, date: Date? = nil) {
        self.label = label
        self.url = url
        self.date = date
    }
}

/// One project reported by a deploy bot (such as Vercel), with its deployment and logs links.
public struct BotProject: Hashable, Sendable {
    public var name: String
    public var status: BotStatus
    public var deploymentURL: URL?
    public var logsURL: URL?
    /// When this project's deployment last changed, if reported.
    public var date: Date?

    public init(
        name: String,
        status: BotStatus,
        deploymentURL: URL? = nil,
        logsURL: URL? = nil,
        date: Date? = nil
    ) {
        self.name = name
        self.status = status
        self.deploymentURL = deploymentURL
        self.logsURL = logsURL
        self.date = date
    }
}

/// The gist of an automated service's comments: a deploy, a preview database, a code review.
public struct BotSummary: Identifiable, Hashable, Sendable {
    /// The comment or review the summary was read from.
    public var id: String
    public var name: String
    public var avatarURL: URL?
    public var status: BotStatus
    /// One line, such as "regbase-research ready · 3 skipped".
    public var text: String
    public var links: [BotLink]
    /// Per-project deployment and logs links for deploy bots such as Vercel.
    public var projects: [BotProject]
    /// The full comment on GitHub.
    public var url: URL?
    public var date: Date
    /// Commit SHAs covered by the bot's active review state (may be abbreviated, e.g. 7-char SHAs).
    public var reviewedOids: [String]

    public init(
        id: String,
        name: String,
        avatarURL: URL?,
        status: BotStatus,
        text: String,
        links: [BotLink],
        projects: [BotProject] = [],
        url: URL?,
        date: Date,
        reviewedOids: [String] = []
    ) {
        self.id = id
        self.name = name
        self.avatarURL = avatarURL
        self.status = status
        self.text = text
        self.links = links
        self.projects = projects
        self.url = url
        self.date = date
        self.reviewedOids = reviewedOids
    }
}

/// A project's ready deployment of the pull request.
public struct Preview: Hashable, Sendable {
    /// The project's name, which starts the domains of its deployments.
    public var name: String
    public var url: URL
    /// Normalized Vercel deployment ID (e.g. `dpl_...`), when available from the bot's inspector URL.
    public var deploymentID: String?
    /// Timestamp of this deployment, when reported by the deploy bot.
    public var deployedAt: Date?
    /// Whether this deployment is ready (vs still building or failed).
    public var deploymentReady: Bool?
    /// Vercel deployment dashboard URL (e.g. `https://vercel.com/<team>/<project>/<id>`), when available.
    public var inspectorURL: URL?

    public init(
        name: String,
        url: URL,
        deploymentID: String? = nil,
        deployedAt: Date? = nil,
        deploymentReady: Bool? = nil,
        inspectorURL: URL? = nil
    ) {
        self.name = name
        self.url = url
        self.deploymentID = deploymentID
        self.deployedAt = deployedAt
        self.deploymentReady = deploymentReady
        self.inspectorURL = inspectorURL
    }
}

/// A page the Preview tab offers: a deployment, or a page of one the description links to.
public struct PreviewPage: Hashable, Sendable {
    public var label: String
    public var url: URL
    public var deploymentID: String?
    public var deployedAt: Date?
    public var deploymentReady: Bool?
    public var inspectorURL: URL?

    public init(
        label: String,
        url: URL,
        deploymentID: String? = nil,
        deployedAt: Date? = nil,
        deploymentReady: Bool? = nil,
        inspectorURL: URL? = nil
    ) {
        self.label = label
        self.url = url
        self.deploymentID = deploymentID
        self.deployedAt = deployedAt
        self.deploymentReady = deploymentReady
        self.inspectorURL = inspectorURL
    }
}

public struct CheckItem: Hashable, Sendable {
    public var name: String
    public var state: CheckState?
    public var url: URL?
}

public struct ReviewerState: Hashable, Sendable {
    public var reviewer: Actor
    /// Nil while a review is requested but not yet given.
    public var state: ReviewState?
    /// Non-nil when the reviewer is a team, holding the slug GitHub expects in review-request endpoints.
    public var teamSlug: String?
    /// Commit SHA the reviewer's latest review was submitted on, when available.
    public var reviewedOid: String?
    /// True when the reviewer is a GitHub App/bot account (`__typename == "Bot"`).
    public var isBot: Bool

    public init(
        reviewer: Actor,
        state: ReviewState?,
        teamSlug: String? = nil,
        reviewedOid: String? = nil,
        isBot: Bool = false
    ) {
        self.reviewer = reviewer
        self.state = state
        self.teamSlug = teamSlug
        self.reviewedOid = reviewedOid
        self.isBot = isBot
    }
}

/// Someone who can be requested to review a pull request.
public struct ReviewerCandidate: Hashable, Codable, Sendable, Identifiable {
    public enum Group: String, Hashable, Codable, Sendable {
        /// Suggested reviewers, assignable collaborators, and organization members or teams.
        case org
        /// People who have participated in the repository (commits, issues, PRs, comments).
        case participant
        /// Other GitHub users found via global search.
        case github
    }

    public var id: String { isTeam ? "team:\(login)" : login }
    /// User login, or team slug when `isTeam` is true.
    public var login: String
    /// Display name when available.
    public var name: String?
    public var avatarURL: URL?
    public var isTeam: Bool
    /// True when GitHub suggests this reviewer specifically for this pull request.
    public var suggested: Bool
    public var group: Group

    public init(
        login: String,
        name: String? = nil,
        avatarURL: URL? = nil,
        isTeam: Bool = false,
        suggested: Bool = false,
        group: Group = .org
    ) {
        self.login = login
        self.name = name
        self.avatarURL = avatarURL
        self.isTeam = isTeam
        self.suggested = suggested
        self.group = group
    }
}

/// One pull request inside a native GitHub pull request stack.
public struct PullStackEntry: Sendable, Equatable, Hashable, Codable, Identifiable {
    public var id: Int { number }
    /// 1-based position in the stack, where `1` is closest to `PullStack.baseRefName`.
    public var position: Int
    public var number: Int
    public var title: String
    public var state: PullState
    public var isDraft: Bool
    public var reviewDecision: ReviewDecision?
    public var checkState: CheckState?
    public var headRefName: String?
    public var url: URL?

    public init(
        position: Int,
        number: Int,
        title: String,
        state: PullState,
        isDraft: Bool = false,
        reviewDecision: ReviewDecision? = nil,
        checkState: CheckState? = nil,
        headRefName: String? = nil,
        url: URL? = nil
    ) {
        self.position = position
        self.number = number
        self.title = title
        self.state = state
        self.isDraft = isDraft
        self.reviewDecision = reviewDecision
        self.checkState = checkState
        self.headRefName = headRefName
        self.url = url
    }
}

/// A native GitHub stack of dependent pull requests that merge together into `baseRefName`.
public struct PullStack: Sendable, Equatable, Hashable, Codable {
    /// Repository-scoped stack number shown by GitHub.
    public var number: Int
    /// Total number of pull requests in the stack.
    public var size: Int
    /// 1-based position of the currently viewed pull request within the stack.
    public var position: Int
    /// Branch that the entire stack ultimately targets (e.g. `main`).
    public var baseRefName: String
    /// Entries ordered bottom-to-top (`position` ascending, starting at `1`).
    public var entries: [PullStackEntry]

    public init(
        number: Int,
        size: Int,
        position: Int,
        baseRefName: String,
        entries: [PullStackEntry]
    ) {
        self.number = number
        self.size = size
        self.position = position
        self.baseRefName = baseRefName
        self.entries = entries
    }

    /// Open pull requests below this pull request in the stack, which GitHub merges together with it.
    public var openDownstackEntries: [PullStackEntry] {
        entries.filter { $0.position < position && $0.state == .open }
    }
}

public struct PullDetail: Sendable, Equatable {
    public var summary: PullSummary
    public var additions: Int
    public var deletions: Int
    public var changedFiles: Int
    public var body: String
    public var reactions: [ReactionGroup] = []
    public var viewerCanReact: Bool = false
    public var baseRefName: String
    public var baseOid: String
    public var headLabel: String
    public var headOid: String
    public var commitCount: Int
    /// Oldest first; only the latest 100 when there are more.
    public var commits: [PullCommit]
    public var viewerDidAuthor: Bool
    public var pendingReviewID: String?
    /// Whether the viewer has submitted a review before, which a new one would update.
    public var viewerHasReviewed: Bool
    /// The verdict of the viewer's latest submitted review.
    public var viewerLatestReview: ReviewState?
    /// The head commit when the viewer last submitted a review.
    public var viewerReviewedOid: String? = nil
    /// When the viewer submitted that review.
    public var viewerReviewedAt: Date? = nil
    public var files: [ChangedFile]
    public var filesTruncated: Bool
    public var threads: [ReviewThread]
    /// Oldest first, with the review threads' comments under the reviews that left them. Status reports are
    /// summarized in `bots` instead; other automated posts are listed.
    public var activity: [ActivityEntry]
    public var bots: [BotSummary]
    public var reviewers: [ReviewerState]
    public var checks: [CheckItem]
    /// Empty when nothing is deployed, which hides the Preview tab.
    public var previewPages: [PreviewPage]
    /// Web UI sessions for AI coding agents linked from the PR description or comments (empty hides the Agent tab).
    public var agentSessions: [AgentSessionLink] = []
    /// Native GitHub pull request stack membership, when this pull request belongs to a stack.
    public var stack: PullStack? = nil
    /// True when hydrated synchronously from a synced `PullSummary` before full detail arrives from disk or GitHub.
    public var isPartial: Bool = false

    public var ref: PullRef { summary.ref }

    /// Builds a partial `PullDetail` from an already-synced `PullSummary` so views can render known state
    /// immediately while the sync engine loads the full pull request in the background.
    public static func partial(from summary: PullSummary, viewerLogin: String? = nil) -> PullDetail {
        let viewerDidAuthor: Bool = {
            guard let author = summary.author?.login, let viewerLogin else { return false }
            return author.caseInsensitiveCompare(viewerLogin) == .orderedSame
        }()
        return PullDetail(
            summary: summary,
            additions: 0,
            deletions: 0,
            changedFiles: 0,
            body: "",
            reactions: [],
            viewerCanReact: false,
            baseRefName: "",
            baseOid: "",
            headLabel: summary.headRefName ?? "",
            headOid: "",
            commitCount: 0,
            commits: [],
            viewerDidAuthor: viewerDidAuthor,
            pendingReviewID: nil,
            viewerHasReviewed: false,
            viewerLatestReview: nil,
            viewerReviewedOid: nil,
            viewerReviewedAt: nil,
            files: [],
            filesTruncated: false,
            threads: [],
            activity: [],
            bots: [],
            reviewers: [],
            checks: [],
            previewPages: [],
            agentSessions: [],
            isPartial: true
        )
    }

    public var pendingCommentCount: Int {
        threads.reduce(0) { $0 + $1.comments.filter(\.isPending).count }
    }

    /// Marks the thread with `id` as resolved or unresolved, keeping viewer permissions and `summary.openThreadCount` in sync.
    @discardableResult
    public mutating func setThreadResolved(id: String, resolved: Bool) -> Bool {
        guard let index = threads.firstIndex(where: { $0.id == id }) else { return false }
        threads[index].isResolved = resolved
        threads[index].viewerCanResolve = !resolved
        threads[index].viewerCanUnresolve = resolved
        summary.openThreadCount = threads.filter { !$0.isResolved }.count
        return true
    }
}

public struct FileContent: Sendable, Equatable {
    public enum Unavailable: Sendable { case binary, tooLarge, missing }

    public var text: String?
    public var reason: Unavailable?
}
