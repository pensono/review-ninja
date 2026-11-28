import Foundation

/// What a conditional request found.
public struct Changed: Equatable, Sendable {
    /// For what was asked after as it is now, to ask with next time.
    public var etag: String?
    public var changed: Bool
    /// The fewest seconds GitHub asks to wait before asking again, when it says.
    public var pollInterval: Int?
}

/// GitHub's tags for a pull request, the check runs on its head and the statuses of its head.
public struct PullTags: Equatable, Sendable {
    public var head: String
    public var pull: String?
    public var checks: String?
    public var status: String?

    public init(head: String, pull: String? = nil, checks: String? = nil, status: String? = nil) {
        self.head = head
        self.pull = pull
        self.checks = checks
        self.status = status
    }

    /// Whether these say something changed since `previous`. Another head has its own checks, which say nothing
    /// about whether those of the last one changed.
    public func differ(from previous: PullTags) -> Bool {
        pull != previous.pull || (head == previous.head && (checks != previous.checks || status != previous.status))
    }
}

extension GitHubClient {
    /// The tags for a pull request with `head` as it is now, asking GitHub only whether each changed since
    /// `previous`. GitHub asks anything polling it to use these and to ask one thing at a time.
    public func pullTags(_ ref: PullRef, head: String, since previous: PullTags?) async throws -> PullTags {
        let repo = "/repos/\(ref.owner)/\(ref.repo)"
        let same = previous?.head == head ? previous : nil
        let pull = try await changed("\(repo)/pulls/\(ref.number)", since: previous?.pull)
        let checks = try await changed("\(repo)/commits/\(head)/check-runs?per_page=100", since: same?.checks)
        let status = try await changed("\(repo)/commits/\(head)/status", since: same?.status)
        return PullTags(head: head, pull: pull.etag, checks: checks.etag, status: status.etag)
    }

    /// Whether the viewer has a new notification since `etag`, which is how GitHub tells of activity they follow.
    public func notificationsTag(since etag: String?) async throws -> Changed {
        try await changed("/notifications?per_page=1", since: etag)
    }
}
