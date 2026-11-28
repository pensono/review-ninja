import Foundation

/// Where a new review comment goes.
public enum CommentTarget: Sendable, Equatable {
    case file
    case line(Int, side: DiffSide)
    /// A range of lines; `line` is the last one.
    case lines(start: Int, startSide: DiffSide, line: Int, side: DiffSide)
}

private struct ReviewContext {
    var pullID: String
    var pendingReviewID: String?
}

private struct Discard: Decodable {}

private let pendingReviewConflict =
    "You have a pending review on this pull request. Add the comment to it, or submit or discard the review first."

extension GitHubClient {
    /// Reads the pull request's node id and the viewer's unsubmitted review. This is
    /// looked up at action time rather than taken from what is on screen, which can
    /// be stale if a review was started elsewhere.
    private func reviewContext(_ ref: PullRef) async throws -> ReviewContext {
        struct Response: Decodable {
            struct Repository: Decodable {
                struct Pull: Decodable {
                    struct Reviews: Decodable {
                        struct Review: Decodable {
                            var id: String
                            var viewerDidAuthor: Bool
                        }
                        var nodes: [Review]
                    }
                    var id: String
                    var pendingReviews: Reviews
                }
                var pullRequest: Pull?
            }
            var repository: Repository?
        }
        let data = try await graphql(
            Queries.reviewContext,
            variables: ["owner": .string(ref.owner), "repo": .string(ref.repo), "number": .int(ref.number)],
            as: Response.self)
        guard let pull = data.repository?.pullRequest else {
            throw GitHubError("Pull request not found", status: 404)
        }
        return ReviewContext(
            pullID: pull.id, pendingReviewID: pull.pendingReviews.nodes.first(where: \.viewerDidAuthor)?.id)
    }

    private func mutate(_ query: String, _ input: [String: JSON]) async throws {
        _ = try await graphql(query, variables: ["input": .object(input)], as: Discard.self)
    }

    private func createPendingReview(_ pullID: String) async throws -> String {
        struct Response: Decodable {
            struct Payload: Decodable {
                struct Review: Decodable { var id: String }
                var pullRequestReview: Review
            }
            var addPullRequestReview: Payload
        }
        return try await graphql(
            Queries.createReview, variables: ["input": ["pullRequestId": .string(pullID)]], as: Response.self
        ).addPullRequestReview.pullRequestReview.id
    }

    /// Runs `add` against a review. When the review had to be created for this
    /// call and `add` fails, the empty review is removed so it does not linger as
    /// a pending review the user never asked for.
    private func withReview(_ context: ReviewContext, add: (String) async throws -> Void) async throws -> String {
        if let id = context.pendingReviewID {
            try await add(id)
            return id
        }
        let id = try await createPendingReview(context.pullID)
        do {
            try await add(id)
        } catch {
            try? await mutate(Queries.deleteReview, ["pullRequestReviewId": .string(id)])
            throw error
        }
        return id
    }

    /// Adds a comment to the viewer's pending review, starting one if needed.
    /// With `publish`, the comment is posted immediately instead, which is only
    /// possible when no review is pending.
    public func addThread(_ ref: PullRef, path: String, target: CommentTarget, body: String, publish: Bool)
        async throws
    {
        let context = try await reviewContext(ref)
        if publish && context.pendingReviewID != nil { throw GitHubError(pendingReviewConflict, status: 409) }

        var input: [String: JSON] = ["path": .string(path), "body": .string(body)]
        switch target {
        case .file:
            input["subjectType"] = "FILE"
        case .line(let line, let side):
            input["line"] = .int(line)
            input["side"] = .string(side.rawValue)
        case .lines(let start, let startSide, let line, let side):
            input["line"] = .int(line)
            input["side"] = .string(side.rawValue)
            if start != line {
                input["startLine"] = .int(start)
                input["startSide"] = .string(startSide.rawValue)
            }
        }
        let fields = input
        let reviewID = try await withReview(context) { id in
            try await mutate(Queries.addThread, fields.merging(["pullRequestReviewId": .string(id)]) { $1 })
        }
        if publish { try await submit(reviewID: reviewID, event: .comment, body: "") }
    }

    public func reply(_ ref: PullRef, threadID: String, body: String, publish: Bool) async throws {
        let context = try await reviewContext(ref)
        if publish && context.pendingReviewID != nil { throw GitHubError(pendingReviewConflict, status: 409) }
        let reviewID = try await withReview(context) { id in
            try await mutate(
                Queries.addReply,
                [
                    "pullRequestReviewThreadId": .string(threadID),
                    "pullRequestReviewId": .string(id),
                    "body": .string(body),
                ])
        }
        if publish { try await submit(reviewID: reviewID, event: .comment, body: "") }
    }

    /// Merges the pull request, unless its head has moved on from `headOid`, which the viewer has not seen.
    public func merge(_ ref: PullRef, method: MergeMethod, headOid: String) async throws {
        let context = try await reviewContext(ref)
        try await mutate(
            Queries.mergePull,
            [
                "pullRequestId": .string(context.pullID), "mergeMethod": .string(method.rawValue),
                "expectedHeadOid": .string(headOid),
            ])
    }

    /// Turns auto-merge on, unless the head has moved on from `headOid`, which the viewer has not seen.
    public func enableAutoMerge(_ ref: PullRef, method: MergeMethod, headOid: String) async throws {
        let context = try await reviewContext(ref)
        try await mutate(
            Queries.enableAutoMerge,
            [
                "pullRequestId": .string(context.pullID), "mergeMethod": .string(method.rawValue),
                "expectedHeadOid": .string(headOid),
            ])
    }

    public func disableAutoMerge(_ ref: PullRef) async throws {
        let context = try await reviewContext(ref)
        try await mutate(Queries.disableAutoMerge, ["pullRequestId": .string(context.pullID)])
    }

    public func setClosed(_ ref: PullRef, _ closed: Bool) async throws {
        let context = try await reviewContext(ref)
        try await mutate(closed ? Queries.closePull : Queries.reopenPull, ["pullRequestId": .string(context.pullID)])
    }

    public func setDraft(_ ref: PullRef, _ draft: Bool) async throws {
        let context = try await reviewContext(ref)
        try await mutate(draft ? Queries.convertToDraft : Queries.markReady, ["pullRequestId": .string(context.pullID)])
    }

    /// Comments on the whole pull request, outside any review.
    public func comment(_ ref: PullRef, body: String) async throws {
        let context = try await reviewContext(ref)
        try await mutate(Queries.addComment, ["subjectId": .string(context.pullID), "body": .string(body)])
    }

    private func submit(reviewID: String, event: ReviewEvent, body: String) async throws {
        var input: [String: JSON] = ["pullRequestReviewId": .string(reviewID), "event": .string(event.rawValue)]
        if !body.isEmpty { input["body"] = .string(body) }
        try await mutate(Queries.submitReview, input)
    }

    public func deleteComment(id: String) async throws {
        try await mutate(Queries.deleteComment, ["id": .string(id)])
    }

    public func setResolved(threadID: String, _ resolved: Bool) async throws {
        try await mutate(resolved ? Queries.resolveThread : Queries.unresolveThread, ["threadId": .string(threadID)])
    }

    public func setViewed(_ ref: PullRef, path: String, _ viewed: Bool) async throws {
        let context = try await reviewContext(ref)
        try await mutate(
            viewed ? Queries.markViewed : Queries.unmarkViewed,
            ["pullRequestId": .string(context.pullID), "path": .string(path)])
    }

    /// Submits the viewer's pending review, or a new review if none is pending.
    public func submitReview(_ ref: PullRef, event: ReviewEvent, body: String) async throws {
        let context = try await reviewContext(ref)
        if let id = context.pendingReviewID {
            try await submit(reviewID: id, event: event, body: body)
            return
        }
        var input: [String: JSON] = ["pullRequestId": .string(context.pullID), "event": .string(event.rawValue)]
        if !body.isEmpty { input["body"] = .string(body) }
        try await mutate(Queries.createReview, input)
    }

    public func discardReview(_ ref: PullRef) async throws {
        let context = try await reviewContext(ref)
        guard let id = context.pendingReviewID else { return }
        try await mutate(Queries.deleteReview, ["pullRequestReviewId": .string(id)])
    }
}
