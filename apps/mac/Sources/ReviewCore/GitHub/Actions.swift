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

    private struct AsyncMergeResponse: Decodable {
        struct Details: Decodable {
            var uuid: String?
            var message: String?
            var sha: String?
        }
        var status: String
        var details: Details?
        var message: String?
    }

    private static func isStackedMergeError(_ error: Error) -> Bool {
        guard let gh = error as? GitHubError else { return false }
        let msg = gh.message.lowercased()
        return msg.contains("part of a stack")
            || msg.contains("asynchronous merge")
            || msg.contains("merge-async")
    }

    private static func isStackedAutoMergeError(_ error: Error) -> Bool {
        guard let gh = error as? GitHubError else { return false }
        let msg = gh.message.lowercased()
        return msg.contains("stacked pull request") || msg.contains("includestack")
    }

    /// Merges the pull request, unless its head has moved on from `headOid`, which the viewer has not seen.
    /// Stacked pull requests use GitHub's asynchronous merge REST API (`PUT .../merge-async`) and poll until
    /// GitHub reports `merged`, `enqueued`, or `failed`.
    public func merge(
        _ ref: PullRef,
        method: MergeMethod,
        headOid: String,
        bypass: Bool = false,
        isStacked: Bool = false,
        useMergeQueue: Bool = false
    ) async throws {
        if isStacked {
            try await mergeAsync(
                ref, method: method, headOid: headOid, bypass: bypass, useMergeQueue: useMergeQueue)
            return
        }
        let context = try await reviewContext(ref)
        do {
            try await mutate(
                Queries.mergePull,
                [
                    "pullRequestId": .string(context.pullID), "mergeMethod": .string(method.rawValue),
                    "expectedHeadOid": .string(headOid),
                ])
        } catch where Self.isStackedMergeError(error) {
            try await mergeAsync(
                ref, method: method, headOid: headOid, bypass: bypass, useMergeQueue: useMergeQueue)
        }
    }

    /// Merges a pull request (and any open downstack pull requests when stacked) through GitHub's
    /// asynchronous merge REST API (`PUT /repos/{owner}/{repo}/pulls/{number}/merge-async`), then polls
    /// `GET .../merge-async/{uuid}` until the operation finishes.
    public func mergeAsync(
        _ ref: PullRef,
        method: MergeMethod,
        headOid: String,
        bypass: Bool = false,
        useMergeQueue: Bool = false,
        pollInterval: Duration? = nil,
        timeout: Duration = .seconds(90)
    ) async throws {
        let basePath =
            "/repos/\(Self.encodePath(ref.owner))/\(Self.encodePath(ref.repo))/pulls/\(ref.number)/merge-async"
        var body: [String: JSON] = ["sha": .string(headOid)]
        if useMergeQueue && !bypass {
            body["merge_action"] = .string("merge_queue")
        } else {
            body["merge_method"] = .string(method.rawValue.lowercased())
            if bypass {
                body["merge_action"] = .string("direct_merge")
                body["bypass_rules"] = .bool(true)
            }
        }

        let (data, http) = try await restMutateRaw(
            "PUT",
            basePath,
            body: body,
            apiVersion: Self.asyncMergeAPIVersion,
            allowedStatuses: [409]
        )
        let initial = try Self.decoder.decode(AsyncMergeResponse.self, from: data)
        if let uuid = try Self.resolveAsyncMergeState(initial, statusCode: http.statusCode) {
            try await pollAsyncMerge(
                basePath: basePath, uuid: uuid, pollInterval: pollInterval, timeout: timeout)
        }
    }

    /// Returns a UUID to poll when the async merge is still `pending`, `nil` when it completed
    /// (`merged` or `enqueued`), or throws a `GitHubError` on failure.
    private static func resolveAsyncMergeState(_ response: AsyncMergeResponse, statusCode: Int) throws -> String? {
        switch response.status.lowercased() {
        case "merged", "enqueued":
            return nil
        case "failed":
            throw GitHubError(
                response.details?.message ?? response.message ?? "Merge failed.",
                status: 422
            )
        case "pending":
            guard let uuid = response.details?.uuid, !uuid.isEmpty else {
                throw GitHubError(
                    response.details?.message ?? response.message ?? "Merge request did not return a tracking ID.",
                    status: statusCode == 409 ? 409 : 502
                )
            }
            return uuid
        default:
            throw GitHubError(
                response.details?.message ?? response.message ?? "Unexpected merge status: \(response.status)",
                status: 502
            )
        }
    }

    private func pollAsyncMerge(
        basePath: String,
        uuid: String,
        pollInterval: Duration?,
        timeout: Duration
    ) async throws {
        let pollPath = "\(basePath)/\(Self.encodePath(uuid))"
        let deadline = ContinuousClock.now.advanced(by: timeout)
        var attempt = 0
        while true {
            try Task.checkCancellation()
            let wait: Duration =
                if let pollInterval {
                    pollInterval
                } else {
                    switch attempt {
                    case 0: .milliseconds(750)
                    case 1: .milliseconds(1250)
                    default: .seconds(2)
                    }
                }
            attempt += 1
            if ContinuousClock.now >= deadline {
                throw GitHubError(
                    "Merge is still running on GitHub. Refresh shortly to check its status.",
                    status: 504
                )
            }
            try await Task.sleep(for: wait)
            let (data, http) = try await restRaw(
                pollPath,
                accept: "application/vnd.github+json",
                apiVersion: Self.asyncMergeAPIVersion,
                keep: false
            )
            let state = try Self.decoder.decode(AsyncMergeResponse.self, from: data)
            if try Self.resolveAsyncMergeState(state, statusCode: http.statusCode) == nil {
                return
            }
        }
    }

    /// Turns auto-merge on, unless the head has moved on from `headOid`, which the viewer has not seen.
    public func enableAutoMerge(
        _ ref: PullRef,
        method: MergeMethod,
        headOid: String,
        isStacked: Bool = false
    ) async throws {
        let context = try await reviewContext(ref)
        func run(includeStack: Bool) async throws {
            var input: [String: JSON] = [
                "pullRequestId": .string(context.pullID),
                "mergeMethod": .string(method.rawValue),
                "expectedHeadOid": .string(headOid),
            ]
            if includeStack { input["includeStack"] = .bool(true) }
            try await mutate(Queries.enableAutoMerge, input)
        }
        do {
            try await run(includeStack: isStacked)
        } catch where !isStacked && Self.isStackedAutoMergeError(error) {
            try await run(includeStack: true)
        } catch let gh as GitHubError
            where isStacked && gh.message.localizedCaseInsensitiveContains("already mergeable")
        {
            try await mergeAsync(ref, method: method, headOid: headOid)
        }
    }

    public func disableAutoMerge(_ ref: PullRef, isStacked: Bool = false) async throws {
        let context = try await reviewContext(ref)
        func run(includeStack: Bool) async throws {
            var input: [String: JSON] = ["pullRequestId": .string(context.pullID)]
            if includeStack { input["includeStack"] = .bool(true) }
            try await mutate(Queries.disableAutoMerge, input)
        }
        do {
            try await run(includeStack: isStacked)
        } catch let gh as GitHubError
            where !isStacked
                && (Self.isStackedAutoMergeError(gh)
                    || gh.message.localizedCaseInsensitiveContains("not enabled"))
        {
            try await run(includeStack: true)
        }
    }

    public func setClosed(_ ref: PullRef, _ closed: Bool) async throws {
        let context = try await reviewContext(ref)
        try await mutate(closed ? Queries.closePull : Queries.reopenPull, ["pullRequestId": .string(context.pullID)])
    }

    public func setDraft(_ ref: PullRef, _ draft: Bool) async throws {
        let context = try await reviewContext(ref)
        try await mutate(draft ? Queries.convertToDraft : Queries.markReady, ["pullRequestId": .string(context.pullID)])
    }

    public func renamePull(_ ref: PullRef, title: String) async throws {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw GitHubError("Pull request title cannot be empty.", status: 400)
        }
        let context = try await reviewContext(ref)
        try await mutate(
            Queries.updatePullTitle,
            ["pullRequestId": .string(context.pullID), "title": .string(trimmed)])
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

    public func deleteComment(id: String, kind: CommentKind = .reviewComment) async throws {
        switch kind {
        case .reviewComment:
            try await mutate(Queries.deleteComment, ["id": .string(id)])
        case .issueComment:
            try await mutate(Queries.deleteIssueComment, ["id": .string(id)])
        case .review:
            try await mutate(Queries.deleteReview, ["pullRequestReviewId": .string(id)])
        }
    }

    public func updateComment(id: String, kind: CommentKind, body: String) async throws {
        switch kind {
        case .reviewComment:
            try await mutate(
                Queries.updateReviewComment,
                ["pullRequestReviewCommentId": .string(id), "body": .string(body)])
        case .issueComment:
            try await mutate(Queries.updateIssueComment, ["id": .string(id), "body": .string(body)])
        case .review:
            try await mutate(Queries.updateReview, ["pullRequestReviewId": .string(id), "body": .string(body)])
        }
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

    public func setReaction(subjectID: String, content: ReactionContent, _ reacted: Bool) async throws {
        try await mutate(
            reacted ? Queries.addReaction : Queries.removeReaction,
            ["subjectId": .string(subjectID), "content": .string(content.rawValue)])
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

    /// Requests a review from `login` (a GitHub username, or a team slug when `isTeam` is true).
    public func requestReviewer(_ ref: PullRef, login: String, isTeam: Bool = false) async throws {
        let path = "/repos/\(Self.encodePath(ref.owner))/\(Self.encodePath(ref.repo))/pulls/\(ref.number)/requested_reviewers"
        let key = isTeam ? "team_reviewers" : "reviewers"
        try await restMutate("POST", path, body: [key: .array([.string(login)])])
    }

    /// Removes a pending review request for `login` (a GitHub username, or a team slug when `isTeam` is true).
    public func removeReviewer(_ ref: PullRef, login: String, isTeam: Bool = false) async throws {
        let path = "/repos/\(Self.encodePath(ref.owner))/\(Self.encodePath(ref.repo))/pulls/\(ref.number)/requested_reviewers"
        let key = isTeam ? "team_reviewers" : "reviewers"
        try await restMutate("DELETE", path, body: [key: .array([.string(login)])])
    }

    /// People and teams who can be requested to review `ref`: GitHub's suggestions for this pull request,
    /// assignable collaborators, paginated members and teams of the pull request's organization,
    /// and repository participants below them.
    public func reviewerCandidates(_ ref: PullRef) async throws -> [ReviewerCandidate] {
        struct User: Decodable, Sendable {
            var login: String
            var name: String?
            var avatarUrl: URL?
        }
        struct Team: Decodable, Sendable {
            var name: String
            var slug: String
            var avatarUrl: URL?
        }
        struct PageInfo: Decodable, Sendable {
            var hasNextPage: Bool
            var endCursor: String?
        }
        struct Nodes<T: Decodable & Sendable>: Decodable, Sendable { var nodes: [T] }
        struct PagedNodes<T: Decodable & Sendable>: Decodable, Sendable {
            var pageInfo: PageInfo
            var nodes: [T]
        }
        struct Suggested: Decodable, Sendable { var reviewer: User }
        struct Pull: Decodable, Sendable { var suggestedReviewers: [Suggested] }
        struct OwnerOrg: Decodable, Sendable {
            var __typename: String
            var login: String?
        }
        struct Repo: Decodable, Sendable {
            var owner: OwnerOrg?
            var pullRequest: Pull?
            var assignableUsers: PagedNodes<User>
            var mentionableUsers: PagedNodes<User>
        }
        struct MainResponse: Decodable, Sendable { var repository: Repo? }
        struct AssignablePageResponse: Decodable, Sendable {
            struct Repository: Decodable, Sendable { var assignableUsers: PagedNodes<User> }
            var repository: Repository?
        }
        struct MentionablePageResponse: Decodable, Sendable {
            struct Repository: Decodable, Sendable { var mentionableUsers: PagedNodes<User> }
            var repository: Repository?
        }
        struct TeamsResponse: Decodable, Sendable {
            struct Owner: Decodable, Sendable { var teams: Nodes<Team>? }
            struct Repository: Decodable, Sendable { var owner: Owner? }
            var repository: Repository?
        }
        struct OrgMembersResponse: Decodable, Sendable {
            struct Org: Decodable, Sendable { var membersWithRole: PagedNodes<User>? }
            var organization: Org?
        }

        let mainVars: [String: JSON] = [
            "owner": .string(ref.owner),
            "repo": .string(ref.repo),
            "number": .int(ref.number),
        ]
        let repoVars: [String: JSON] = [
            "owner": .string(ref.owner),
            "repo": .string(ref.repo),
        ]

        async let mainTask = graphql(Queries.reviewerCandidates, variables: mainVars, as: MainResponse.self)
        // Team queries are best-effort so tokens without `read:org` or SSO access still work.
        async let teamsTask: TeamsResponse? = try? graphql(
            Queries.repoOrgTeams, variables: repoVars, as: TeamsResponse.self)

        let data = try await mainTask
        let teams = await teamsTask

        let orgLogin: String? =
            if let owner = data.repository?.owner, owner.__typename == "Organization" { owner.login } else { nil }

        // Paginate members of the pull request's organization (capped at 10 pages = 1,000 members).
        async let orgMembersTask: [User] = {
            guard let orgLogin else { return [] }
            var members: [User] = []
            var cursor: String?
            for _ in 0..<10 {
                var vars: [String: JSON] = ["login": .string(orgLogin)]
                if let cursor { vars["after"] = .string(cursor) }
                guard
                    let page = try? await self.graphql(
                        Queries.orgMembersPage, variables: vars, as: OrgMembersResponse.self),
                    let conn = page.organization?.membersWithRole
                else { break }
                members.append(contentsOf: conn.nodes)
                guard conn.pageInfo.hasNextPage, let next = conn.pageInfo.endCursor else { break }
                cursor = next
            }
            return members
        }()

        // Fetch up to 4 additional pages of assignable collaborators (500 total) when the repo has more.
        async let extraAssignableTask: [User] = {
            var extra: [User] = []
            var pageInfo = data.repository?.assignableUsers.pageInfo
            for _ in 0..<4 {
                guard let info = pageInfo, info.hasNextPage, let cursor = info.endCursor else { break }
                let vars: [String: JSON] = [
                    "owner": .string(ref.owner),
                    "repo": .string(ref.repo),
                    "after": .string(cursor),
                ]
                guard
                    let page = try? await self.graphql(
                        Queries.assignableUsersPage, variables: vars, as: AssignablePageResponse.self),
                    let conn = page.repository?.assignableUsers
                else { break }
                extra.append(contentsOf: conn.nodes)
                pageInfo = conn.pageInfo
            }
            return extra
        }()

        // Fetch up to 2 additional pages of repo participants (300 total) when the repo has more.
        async let extraParticipantsTask: [User] = {
            var extra: [User] = []
            var pageInfo = data.repository?.mentionableUsers.pageInfo
            for _ in 0..<2 {
                guard let info = pageInfo, info.hasNextPage, let cursor = info.endCursor else { break }
                let vars: [String: JSON] = [
                    "owner": .string(ref.owner),
                    "repo": .string(ref.repo),
                    "after": .string(cursor),
                ]
                guard
                    let page = try? await self.graphql(
                        Queries.mentionableUsersPage, variables: vars, as: MentionablePageResponse.self),
                    let conn = page.repository?.mentionableUsers
                else { break }
                extra.append(contentsOf: conn.nodes)
                pageInfo = conn.pageInfo
            }
            return extra
        }()

        let orgMembers = await orgMembersTask
        let assignable = (data.repository?.assignableUsers.nodes ?? []) + (await extraAssignableTask)
        let participants = (data.repository?.mentionableUsers.nodes ?? []) + (await extraParticipantsTask)

        var seenUsers: Set<String> = []
        var seenTeams: Set<String> = []
        var out: [ReviewerCandidate] = []

        func addUser(_ user: User, suggested: Bool = false, group: ReviewerCandidate.Group = .org) {
            let key = user.login.lowercased()
            guard seenUsers.insert(key).inserted else { return }
            out.append(
                ReviewerCandidate(
                    login: user.login,
                    name: user.name,
                    avatarURL: user.avatarUrl,
                    suggested: suggested,
                    group: group))
        }

        for item in data.repository?.pullRequest?.suggestedReviewers ?? [] {
            addUser(item.reviewer, suggested: true, group: .org)
        }
        for user in assignable {
            addUser(user, group: .org)
        }
        for user in orgMembers {
            addUser(user, group: .org)
        }
        for team in teams?.repository?.owner?.teams?.nodes ?? [] {
            guard seenTeams.insert(team.slug.lowercased()).inserted else { continue }
            out.append(
                ReviewerCandidate(
                    login: team.slug,
                    name: team.name,
                    avatarURL: team.avatarUrl,
                    isTeam: true,
                    group: .org))
        }
        for user in participants {
            addUser(user, group: .participant)
        }
        return out
    }

    /// Searches all of GitHub for user accounts matching `query`.
    /// When `includeBots` is true, also checks for a matching GitHub App bot (`<slug>[bot]`) via REST,
    /// since GraphQL `search(type: USER)` never returns GitHub App bot accounts.
    public func searchGitHubUsers(_ query: String, includeBots: Bool = false) async throws -> [ReviewerCandidate] {
        struct SearchUser: Decodable, Sendable {
            var login: String?
            var name: String?
            var avatarUrl: URL?
        }
        struct Nodes: Decodable, Sendable { var nodes: [SearchUser] }
        struct Response: Decodable, Sendable { var search: Nodes }
        struct RestBot: Decodable, Sendable {
            var login: String?
            var type: String?
            var avatar_url: URL?
        }

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let botSlug: String? =
            includeBots
            ? {
                let candidate =
                    trimmed.lowercased().hasSuffix("[bot]") ? String(trimmed.dropLast(5)) : trimmed
                return candidate.range(
                    of: #"^[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?$"#, options: .regularExpression) != nil
                    ? candidate : nil
            }()
            : nil

        async let botLookup: ReviewerCandidate? = {
            guard let botSlug else { return nil }
            guard let bot = try? await rest("/users/\(botSlug)%5Bbot%5D", as: RestBot.self),
                bot.type == "Bot", let login = bot.login
            else { return nil }
            return ReviewerCandidate(login: login, name: nil, avatarURL: bot.avatar_url, group: .github)
        }()

        let data = try await graphql(
            Queries.searchGitHubUsers,
            variables: ["search": .string("\(trimmed) type:user")],
            as: Response.self)
        var seen: Set<String> = []
        var out: [ReviewerCandidate] = []
        if let bot = await botLookup, seen.insert(bot.login.lowercased()).inserted {
            out.append(bot)
        }
        for node in data.search.nodes {
            guard let login = node.login, seen.insert(login.lowercased()).inserted else { continue }
            out.append(
                ReviewerCandidate(login: login, name: node.name, avatarURL: node.avatarUrl, group: .github))
        }
        return out
    }
}
