import Foundation

public struct PendingComment: Identifiable, Hashable, Sendable {
    public var thread: ReviewThread
    public var comment: ReviewComment
    /// The login of who started the conversation, when the comment replies to a published thread.
    public var replyTo: String?

    public var id: String { comment.id }
}

/// The viewer's unsubmitted comments, by file in `order` and then by line.
/// Files missing from `order` come last, alphabetically.
public func pendingComments(_ threads: [ReviewThread], order: [String]) -> [PendingComment] {
    var items: [PendingComment] = []
    for thread in threads {
        let replyTo = thread.comments.first.flatMap { $0.isPending ? nil : ($0.author?.login ?? "ghost") }
        for comment in thread.comments where comment.isPending {
            items.append(PendingComment(thread: thread, comment: comment, replyTo: replyTo))
        }
    }

    let rank = fileRanks(order)
    return items.sorted {
        let a = (rank[$0.thread.path] ?? .max, $0.thread.path, sortLine($0.thread), $0.comment.createdAt)
        let b = (rank[$1.thread.path] ?? .max, $1.thread.path, sortLine($1.thread), $1.comment.createdAt)
        return a < b
    }
}

/// One reviewer's look at one commit: the conversations they started in their reviews of it.
public struct ReviewPass: Identifiable, Hashable, Sendable {
    public var reviewer: Actor?
    /// Nil when GitHub doesn't say which commit was reviewed.
    public var oid: String?
    /// When its latest review was submitted, or its first comment left while the review is pending.
    public var at: Date
    public var threads: [ReviewThread]

    public var id: String { "\(reviewer?.login ?? "")@\(oid ?? "")" }
}

/// Conversations by who started them and the commit they reviewed, the latest pass first. In a pass the open ones
/// come before the resolved ones, each by file in `order` and then by line.
public func threadsByPass(_ threads: [ReviewThread], order: [String]) -> [ReviewPass] {
    var passes: [String: ReviewPass] = [:]
    for thread in threads {
        let first = thread.comments.first
        let at = thread.reviewedAt ?? first?.createdAt ?? .distantPast
        var pass = ReviewPass(reviewer: first?.author, oid: thread.reviewedOid, at: at, threads: [])
        pass = passes[pass.id] ?? pass
        pass.threads.append(thread)
        pass.at = max(pass.at, at)
        passes[pass.id] = pass
    }
    let rank = fileRanks(order)
    let started = { (thread: ReviewThread) in thread.comments.first?.createdAt ?? .distantPast }
    return passes.values
        .map { pass in
            var pass = pass
            pass.threads.sort {
                let a = ($0.isResolved ? 1 : 0, rank[$0.path] ?? .max, $0.path, sortLine($0), started($0))
                let b = ($1.isResolved ? 1 : 0, rank[$1.path] ?? .max, $1.path, sortLine($1), started($1))
                return a < b
            }
            return pass
        }
        .sorted { ($0.at, $1.id) > ($1.at, $0.id) }
}

private func fileRanks(_ order: [String]) -> [String: Int] {
    Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
}

private func sortLine(_ thread: ReviewThread) -> Int { thread.isFileLevel ? -1 : (thread.line ?? .max) }

/// Where a thread sits in its file, in a few words.
public func threadPlace(_ thread: ReviewThread) -> String {
    if thread.isFileLevel { return "File" }
    guard let line = thread.line else { return "Outdated" }
    if let start = thread.startLine, start != line { return "Lines \(start)–\(line)" }
    return "Line \(line)"
}
