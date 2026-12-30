/// What the app shows that a change on GitHub can make out of date.
public enum Record: Hashable, Sendable, CaseIterable {
    /// The pull request itself: its files, conversations, timeline, and state.
    case pull
    /// Whether and how it can merge.
    case mergeOptions
    /// The inbox's sections.
    case inbox
    /// Pinned and recently opened pull requests.
    case saved
}

/// Something the viewer changes on a pull request on GitHub.
public enum PullChange: Sendable, Equatable {
    case viewed(path: String, Bool)
    case resolved(threadID: String, Bool)
    case react(subjectID: String, content: ReactionContent, Bool)
    case closed(Bool)
    case draft(Bool)
    case rename(title: String)
    case addThread(path: String, target: CommentTarget, body: String, publish: Bool)
    case reply(threadID: String, body: String, publish: Bool)
    case comment(body: String)
    case updateComment(id: String, kind: CommentKind, body: String)
    case deleteComment(id: String, kind: CommentKind = .reviewComment)
    case submitReview(ReviewEvent, body: String)
    case discardReview
    case requestReviewer(login: String, isTeam: Bool = false)
    case removeReviewer(login: String, isTeam: Bool = false)
    case merge(
        MergeMethod, headOid: String, bypass: Bool = false, isStacked: Bool = false, useMergeQueue: Bool = false)
    case enableAutoMerge(MergeMethod, headOid: String, isStacked: Bool = false)
    case disableAutoMerge(isStacked: Bool = false)

    /// For a change that turns something on or off, what it turns and which way. A later change with the same key
    /// replaces one not yet sent, so only the latest goes to GitHub.
    public var toggle: (key: String, on: Bool)? {
        switch self {
        case .viewed(let path, let on): ("viewed:\(path)", on)
        case .resolved(let id, let on): ("resolved:\(id)", on)
        case .react(let id, let content, let on): ("react:\(id):\(content.rawValue)", on)
        case .closed(let on): ("closed", on)
        case .draft(let on): ("draft", on)
        default: nil
        }
    }

    /// The same change turned the other way, or itself if it doesn't turn anything.
    public func turned(_ on: Bool) -> PullChange {
        switch self {
        case .viewed(let path, _): .viewed(path: path, on)
        case .resolved(let id, _): .resolved(threadID: id, on)
        case .react(let id, let content, _): .react(subjectID: id, content: content, on)
        case .closed: .closed(on)
        case .draft: .draft(on)
        default: self
        }
    }

    /// What to load again once GitHub has the change. What the change shows by itself, like a file's checkmark, is
    /// already right and isn't listed.
    public var affects: Set<Record> {
        switch self {
        case .viewed, .react: []
        // A pull request may need every conversation resolved before it merges.
        case .resolved, .enableAutoMerge, .disableAutoMerge: [.mergeOptions]
        case .addThread, .reply, .comment, .updateComment, .deleteComment, .discardReview: [.pull]
        case .rename: [.pull, .inbox, .saved]
        case .closed, .draft, .submitReview, .requestReviewer, .removeReviewer, .merge:
            [.pull, .mergeOptions, .inbox, .saved]
        }
    }
}

extension GitHubClient {
    public func send(_ change: PullChange, to ref: PullRef) async throws {
        switch change {
        case .viewed(let path, let on): try await setViewed(ref, path: path, on)
        case .resolved(let id, let on): try await setResolved(threadID: id, on)
        case .react(let id, let content, let on): try await setReaction(subjectID: id, content: content, on)
        case .closed(let on): try await setClosed(ref, on)
        case .draft(let on): try await setDraft(ref, on)
        case .rename(let title): try await renamePull(ref, title: title)
        case .addThread(let path, let target, let body, let publish):
            try await addThread(ref, path: path, target: target, body: body, publish: publish)
        case .reply(let id, let body, let publish): try await reply(ref, threadID: id, body: body, publish: publish)
        case .comment(let body): try await comment(ref, body: body)
        case .updateComment(let id, let kind, let body): try await updateComment(id: id, kind: kind, body: body)
        case .deleteComment(let id, let kind): try await deleteComment(id: id, kind: kind)
        case .submitReview(let event, let body): try await submitReview(ref, event: event, body: body)
        case .discardReview: try await discardReview(ref)
        case .requestReviewer(let login, let isTeam): try await requestReviewer(ref, login: login, isTeam: isTeam)
        case .removeReviewer(let login, let isTeam): try await removeReviewer(ref, login: login, isTeam: isTeam)
        case .merge(let method, let headOid, let bypass, let isStacked, let useMergeQueue):
            try await merge(
                ref, method: method, headOid: headOid, bypass: bypass, isStacked: isStacked,
                useMergeQueue: useMergeQueue)
        case .enableAutoMerge(let method, let headOid, let isStacked):
            try await enableAutoMerge(ref, method: method, headOid: headOid, isStacked: isStacked)
        case .disableAutoMerge(let isStacked):
            try await disableAutoMerge(ref, isStacked: isStacked)
        }
    }
}
