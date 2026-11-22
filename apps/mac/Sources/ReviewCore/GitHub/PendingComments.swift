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

    let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
    func line(_ thread: ReviewThread) -> Int { thread.isFileLevel ? -1 : (thread.line ?? .max) }
    return items.sorted {
        let a = (rank[$0.thread.path] ?? .max, $0.thread.path, line($0.thread), $0.comment.createdAt)
        let b = (rank[$1.thread.path] ?? .max, $1.thread.path, line($1.thread), $1.comment.createdAt)
        return a < b
    }
}

/// Where a thread sits in its file, in a few words.
public func threadPlace(_ thread: ReviewThread) -> String {
    if thread.isFileLevel { return "File" }
    guard let line = thread.line else { return "Outdated" }
    if let start = thread.startLine, start != line { return "Lines \(start)–\(line)" }
    return "Line \(line)"
}
