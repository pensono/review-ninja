import Foundation

/// One of the pull request's commits; `PullDetail.commits` lists them oldest first.
public struct PullCommit: Hashable, Sendable {
    public var oid: String
    public var shortOid: String
    public var headline: String
    public var url: URL?
    public var date: Date
    public var author: Actor?
    /// The commit it was made on, where the diff of a run of commits starting with it begins.
    public var parentOid: String?

    public init(
        oid: String, shortOid: String, headline: String, url: URL? = nil, date: Date, author: Actor? = nil,
        parentOid: String?
    ) {
        self.oid = oid
        self.shortOid = shortOid
        self.headline = headline
        self.url = url
        self.date = date
        self.author = author
        self.parentOid = parentOid
    }
}

/// A run of the pull request's commits, as inclusive indices into its commit list.
public struct CommitRange: Hashable, Sendable {
    public var from: Int
    public var to: Int

    public init(from: Int, to: Int) {
        self.from = min(from, to)
        self.to = max(from, to)
    }

    public var count: Int { to - from + 1 }
}

/// The two commits a diff is between. For the whole pull request `base` is the
/// base branch's tip, and the diff starts at its merge base with `head`; for a
/// run of commits it is the commit before the first, its own merge base with `head`.
public struct Revision: Hashable, Sendable {
    public var base: String
    public var head: String

    public init(base: String, head: String) {
        self.base = base
        self.head = head
    }
}

/// The files changed between two commits.
public struct CompareResult: Sendable, Equatable {
    public var files: [ChangedFile]
    /// True when GitHub stopped listing files at its limit of 300.
    public var truncated: Bool
}

/// The smallest run that holds every commit given; nil when none of them belong to the pull request.
public func rangeOf(_ commits: [PullCommit], oids: [String]) -> CommitRange? {
    let indices = oids.compactMap { oid in commits.firstIndex { $0.oid == oid } }
    guard let low = indices.min(), let high = indices.max() else { return nil }
    return CommitRange(from: low, to: high)
}

/// Nil when the commit before the run is unknown, as for a pull request's root commit.
public func rangeRevision(_ commits: [PullCommit], _ range: CommitRange) -> Revision? {
    guard commits.indices.contains(range.from), commits.indices.contains(range.to),
        let base = commits[range.from].parentOid
    else { return nil }
    return Revision(base: base, head: commits[range.to].oid)
}

/// What was pushed after a commit: some commits, none, or unknown when the commit is not among those listed,
/// as after a force push.
public enum PushedSince: Equatable, Sendable {
    case commits(CommitRange)
    case nothing
    case unknown
}

public func pushedSince(_ commits: [PullCommit], reviewed: String) -> PushedSince {
    guard let index = commits.firstIndex(where: { $0.oid == reviewed }) else { return .unknown }
    return index == commits.count - 1 ? .nothing : .commits(CommitRange(from: index + 1, to: commits.count - 1))
}

/// "Fix the parser" for one commit, "3 commits" for a run, and "2 commits, staged changes" for a session's run
/// that ends with what is staged.
public func rangeLabel(_ commits: [PullCommit], _ range: CommitRange) -> String {
    if range.count == 1 { return commits[range.from].headline }
    let picked = commits[range.from...range.to]
    let count = picked.filter { !$0.isLocalChange }.count
    let local = [PullCommit.staged, PullCommit.unstaged].filter { oid in picked.contains { $0.oid == oid } }
    guard !local.isEmpty else { return "\(count) commits" }
    let changes = local.map { $0 == PullCommit.staged ? "staged" : "unstaged" }.joined(separator: " and ") + " changes"
    if count == 0 { return changes.prefix(1).uppercased() + changes.dropFirst() }
    return "\(count) \(count == 1 ? "commit" : "commits"), \(changes)"
}

/// What a checkout of a pull request's branch has on top of its `head`: the commits not pushed yet, then the
/// stand-ins for what is staged and what is not. `local` is the checkout's commits, as a session lists them. Nil
/// when the checkout lacks the head, so its changes are not on top of the pull request's.
public func pendingCommits(head: String, local: [PullCommit]) -> [PullCommit]? {
    guard let stage = local.firstIndex(where: \.isLocalChange) else { return nil }
    if local[stage].parentOid == head { return Array(local[stage...]) }
    guard let at = local.firstIndex(where: { $0.oid == head }), at < stage else { return nil }
    return Array(local[(at + 1)...])
}

/// Nil for a run that is every commit of the pull request, which is just its
/// whole diff. `total` is the pull request's commit count, which the list
/// falls short of when it holds only the latest commits.
public func narrowed(_ range: CommitRange?, commits: [PullCommit], total: Int) -> CommitRange? {
    guard let range else { return nil }
    return range.from == 0 && range.to == commits.count - 1 && commits.count == total ? nil : range
}
