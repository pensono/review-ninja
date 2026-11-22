import Foundation

public struct Actor: Hashable, Codable, Sendable {
    public var login: String
    public var avatarURL: URL?

    public init(login: String, avatarURL: URL? = nil) {
        self.login = login
        self.avatarURL = avatarURL
    }
}

public struct Viewer: Hashable, Sendable {
    public var login: String
    public var name: String?
    public var avatarURL: URL?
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

    public var description: String { "\(owner)/\(repo)#\(number)" }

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
}

public enum InboxSectionID: String, CaseIterable, Sendable, Identifiable {
    case highPriority
    case reviewRequested
    case authored
    case reviewed

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .highPriority: "High Priority"
        case .reviewRequested: "Needs your review"
        case .authored: "Created by you"
        case .reviewed: "Reviewed by you"
        }
    }

    /// Nil for High Priority, whose searches come from the viewer's rules.
    var search: String? {
        switch self {
        case .highPriority: nil
        case .reviewRequested: "is:pr is:open archived:false review-requested:@me sort:updated-desc"
        case .authored: "is:pr is:open archived:false author:@me sort:updated-desc"
        case .reviewed: "is:pr is:open archived:false reviewed-by:@me -author:@me sort:updated-desc"
        }
    }
}

public struct InboxSection: Sendable, Equatable {
    public var id: InboxSectionID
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

public struct ReviewComment: Identifiable, Hashable, Sendable {
    public var id: String
    public var author: Actor?
    /// Markdown source.
    public var body: String
    public var createdAt: Date
    /// True while the comment belongs to the viewer's unsubmitted review.
    public var isPending: Bool
    public var viewerCanDelete: Bool
    public var url: URL?

    public init(
        id: String, author: Actor? = nil, body: String, createdAt: Date = .now, isPending: Bool = false,
        viewerCanDelete: Bool = false, url: URL? = nil
    ) {
        self.id = id
        self.author = author
        self.body = body
        self.createdAt = createdAt
        self.isPending = isPending
        self.viewerCanDelete = viewerCanDelete
        self.url = url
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

    public init(
        id: String, path: String, line: Int?, startLine: Int? = nil, side: DiffSide = .right,
        startSide: DiffSide? = nil, isFileLevel: Bool = false, isResolved: Bool = false,
        isOutdated: Bool = false, viewerCanReply: Bool = true, viewerCanResolve: Bool = true,
        viewerCanUnresolve: Bool = false, comments: [ReviewComment] = []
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
    }
}

/// A review or a top-level comment, for the pull request's activity list.
public struct ActivityEntry: Identifiable, Hashable, Sendable {
    public var id: String
    public var author: Actor?
    public var date: Date
    /// Set for reviews; nil for plain comments.
    public var reviewState: ReviewState?
    public var body: String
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
    /// The full comment on GitHub.
    public var url: URL?
    public var date: Date
}

/// A project's ready deployment of the pull request.
public struct Preview: Hashable, Sendable {
    /// The project's name, which starts the domains of its deployments.
    public var name: String
    public var url: URL

    public init(name: String, url: URL) {
        self.name = name
        self.url = url
    }
}

/// A page the Preview tab offers: a deployment, or a page of one the description links to.
public struct PreviewPage: Hashable, Sendable {
    public var label: String
    public var url: URL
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
}

public struct PullDetail: Sendable, Equatable {
    public var summary: PullSummary
    public var additions: Int
    public var deletions: Int
    public var changedFiles: Int
    public var body: String
    public var baseRefName: String
    public var baseOid: String
    public var headLabel: String
    public var headOid: String
    public var commitCount: Int
    public var viewerDidAuthor: Bool
    public var pendingReviewID: String?
    /// Whether the viewer has submitted a review before, which a new one would update.
    public var viewerHasReviewed: Bool
    public var files: [ChangedFile]
    public var filesTruncated: Bool
    public var threads: [ReviewThread]
    /// People's comments and reviews; automated ones are summarized in `bots`.
    public var activity: [ActivityEntry]
    public var bots: [BotSummary]
    public var reviewers: [ReviewerState]
    public var checks: [CheckItem]
    /// Empty when nothing is deployed, which hides the Preview tab.
    public var previewPages: [PreviewPage]

    public var ref: PullRef { summary.ref }

    public var pendingCommentCount: Int {
        threads.reduce(0) { $0 + $1.comments.filter(\.isPending).count }
    }
}

public struct FileContent: Sendable, Equatable {
    public enum Unavailable: Sendable { case binary, tooLarge, missing }

    public var text: String?
    public var reason: Unavailable?
}
