import Foundation

/// Whether GitHub would merge the pull request now, as its `mergeStateStatus` puts it.
public enum MergeStatus: String, Sendable {
    case clean = "CLEAN"
    /// Something required, such as a review or a check, is missing.
    case blocked = "BLOCKED"
    /// The base branch has moved on, and the branch must be brought up to date.
    case behind = "BEHIND"
    /// The branch has conflicts.
    case dirty = "DIRTY"
    case draft = "DRAFT"
    /// Mergeable, with pre-receive hooks to pass.
    case hasHooks = "HAS_HOOKS"
    /// Still being worked out.
    case unknown = "UNKNOWN"
    /// Mergeable, with checks that are not required failing.
    case unstable = "UNSTABLE"
}

public enum MergeMethod: String, Sendable, CaseIterable {
    case merge = "MERGE"
    case squash = "SQUASH"
    case rebase = "REBASE"

    /// What the merge button says.
    public var action: String {
        switch self {
        case .merge: "Merge"
        case .squash: "Squash and Merge"
        case .rebase: "Rebase and Merge"
        }
    }

    public var name: String {
        switch self {
        case .merge: "Merge commit"
        case .squash: "Squash"
        case .rebase: "Rebase"
        }
    }

    /// Said when it is the only method allowed.
    public var only: String {
        switch self {
        case .merge: "Only merge commits are allowed"
        case .squash: "Only squash merges are allowed"
        case .rebase: "Only rebase merges are allowed"
        }
    }

    /// Compact label for the footer tray when only one method is allowed.
    public var shortOnly: String {
        switch self {
        case .merge: "Merge commit only"
        case .squash: "Squash only"
        case .rebase: "Rebase only"
        }
    }
}

/// What the button at the end of the toolbar does.
public enum HeaderAction: Equatable, Sendable {
    /// Finishing a review; `update` when the viewer has submitted one before.
    case review(update: Bool)
    /// The viewer's latest review approved; another can still be given.
    case approved
    /// The viewer's own open pull request.
    case merge
    /// A merged pull request, which can still be reviewed.
    case merged
}

extension PullDetail {
    /// An unsubmitted review comes first, so its comments are never stranded behind another action.
    public var headerAction: HeaderAction {
        if pendingReviewID != nil { return .review(update: viewerHasReviewed) }
        if summary.state == .merged { return .merged }
        if viewerDidAuthor, summary.state == .open { return .merge }
        if viewerLatestReview == .approved { return .approved }
        return .review(update: viewerHasReviewed)
    }

    /// Whether the top-right popover should offer merge / auto-merge controls:
    /// always for the author's open PR, and also for open PRs that are already approved
    /// when no pending review is waiting to be submitted.
    public var showsMergeInPopover: Bool {
        guard summary.state == .open else { return false }
        if headerAction == .merge || headerAction == .approved { return true }
        return pendingReviewID == nil && summary.reviewDecision == .approved
    }
}

extension PullSummary {
    /// What the viewer can turn the pull request into: a draft or not, and closed or not. Nil where they can't,
    /// because they may not change it or because it has merged.
    public var stateChanges: (draft: Bool?, closed: Bool?) {
        guard viewerCanUpdate == true else { return (nil, nil) }
        switch state {
        case .open: return (!isDraft, true)
        case .closed: return (nil, false)
        case .merged: return (nil, nil)
        }
    }
}

public enum MergeReadiness: Equatable, Sendable {
    /// `note` mentions anything worth knowing that does not stop the merge.
    case ready(note: String?)
    /// Only someone allowed to bypass the base branch's rules can merge it now.
    case needsBypass(String)
    case blocked(String)
}

public func mergeReadiness(
    status: MergeStatus?, isDraft: Bool, decision: ReviewDecision?, canBypass: Bool = false
) -> MergeReadiness {
    // Conflicts still come first: they need resolving whether or not it stays a draft.
    let status = isDraft && status != .dirty ? .draft : status
    switch status {
    case .dirty:
        return .blocked("This branch has conflicts to resolve first.")
    case .draft:
        return .blocked("Drafts can't be merged. Mark it ready for review first.")
    case .clean, .hasHooks:
        return .ready(note: nil)
    case .unstable:
        return .ready(note: "Some checks that aren't required have failed.")
    case .unknown, nil:
        return .blocked("GitHub is still working out whether this can merge.")
    case .blocked, .behind:
        let reason =
            if status == .behind {
                "The branch is behind its base and has to be brought up to date."
            } else {
                switch decision {
                case .reviewRequired: "It needs an approving review."
                case .changesRequested: "A reviewer requested changes."
                case .approved, nil: "Required checks haven't passed."
                }
            }
        return canBypass ? .needsBypass(reason) : .blocked(reason)
    }
}

/// A pull request set to merge on its own once the base branch's requirements are met.
public struct AutoMerge: Equatable, Sendable {
    public var method: MergeMethod
    public var enabledBy: String?

    public init(method: MergeMethod, enabledBy: String? = nil) {
        self.method = method
        self.enabledBy = enabledBy
    }
}

/// What the toolbar's merge button says and looks like for the viewer's own open pull request.
public enum MergeButton: Equatable, Sendable {
    /// Ready for a regular merge right now.
    case ready
    /// A draft pull request, waiting to be marked ready for review.
    case draft
    /// Not ready for a regular merge (blocked without auto-merge, unknown, or still loading).
    case merge
    /// Blocked on requirements, and the viewer can turn auto-merge on.
    case enableAutoMerge
    /// Auto-merge is already turned on and waiting for requirements to be met.
    case autoMerging(MergeMethod)
    /// The branch has conflicts with its base.
    case conflicts
}

/// How the viewer may merge a pull request, looked up when they set out to.
public struct MergeOptions: Equatable, Sendable {
    /// The methods both the repository and the base branch's rules allow, in GitHub's order.
    public var methods: [MergeMethod]
    /// GitHub's choice for the viewer, which is the method they used last.
    public var preferred: MergeMethod?
    public var status: MergeStatus?
    /// Whether the viewer may merge past the base branch's protections and rules.
    public var canBypass: Bool
    /// Set while auto-merge is turned on for this pull request.
    public var autoMerge: AutoMerge?
    /// Whether the viewer may turn auto-merge on.
    public var canEnableAutoMerge: Bool
    /// Whether the viewer may turn auto-merge off.
    public var canDisableAutoMerge: Bool
    /// Whether this pull request belongs to a native GitHub stack (requiring async merge / stack auto-merge).
    public var isStacked: Bool
    /// Whether the target branch (or stack target branch) has a `MERGE_QUEUE` rule.
    public var usesMergeQueue: Bool

    public init(
        methods: [MergeMethod], preferred: MergeMethod?, status: MergeStatus?, canBypass: Bool,
        autoMerge: AutoMerge? = nil, canEnableAutoMerge: Bool = false, canDisableAutoMerge: Bool = false,
        isStacked: Bool = false, usesMergeQueue: Bool = false
    ) {
        self.methods = methods
        self.preferred = preferred
        self.status = status
        self.canBypass = canBypass
        self.autoMerge = autoMerge
        self.canEnableAutoMerge = canEnableAutoMerge
        self.canDisableAutoMerge = canDisableAutoMerge
        self.isStacked = isStacked
        self.usesMergeQueue = usesMergeQueue
    }

    /// The method to start with.
    public var initialMethod: MergeMethod? {
        if let method = autoMerge?.method, methods.contains(method) { return method }
        return preferred.flatMap { methods.contains($0) ? $0 : nil } ?? methods.first
    }

    /// Whether turning auto-merge on makes sense now: blocked on requirements (not ready, conflicted, draft, or
    /// still being worked out), not already on, and allowed by GitHub.
    public func canOfferAutoMerge(isDraft: Bool) -> Bool {
        autoMerge == nil && canEnableAutoMerge && !methods.isEmpty && !isDraft
            && (status == .blocked || status == .behind)
    }
}

public func mergeButton(options: MergeOptions?, isDraft: Bool) -> MergeButton {
    if options?.status == .dirty { return .conflicts }
    if isDraft { return .draft }
    guard let options else { return .merge }
    if let autoMerge = options.autoMerge { return .autoMerging(autoMerge.method) }
    if options.canOfferAutoMerge(isDraft: isDraft) { return .enableAutoMerge }
    if !options.methods.isEmpty,
        options.status == .clean || options.status == .hasHooks || options.status == .unstable
    {
        return .ready
    }
    return .merge
}

/// Rules that hold a merge back until they are met. Others, such as blocking force pushes, don't.
let mergeBlockingRules: Set<String> = [
    "PULL_REQUEST", "REQUIRED_STATUS_CHECKS", "REQUIRED_DEPLOYMENTS", "MERGE_QUEUE", "CODE_SCANNING",
    "REQUIRED_LINEAR_HISTORY", "REQUIRED_SIGNATURES",
]

struct BaseRule: Decodable, Sendable {
    struct Parameters: Decodable, Sendable { var allowedMergeMethods: [String]? }
    struct Ruleset: Decodable, Sendable { var databaseId: Int? }
    var type: String
    var parameters: Parameters?
    var repositoryRuleset: Ruleset?
}

/// The methods allowed by both the repository's settings and every rule on the base branch that limits them.
func allowedMergeMethods(repository: Set<MergeMethod>, rules: [BaseRule]) -> [MergeMethod] {
    var allowed = repository
    for rule in rules {
        guard let methods = rule.parameters?.allowedMergeMethods, !methods.isEmpty else { continue }
        allowed.formIntersection(methods.compactMap(MergeMethod.init))
    }
    return MergeMethod.allCases.filter(allowed.contains)
}

extension GitHubClient {
    public func mergeOptions(_ ref: PullRef) async throws -> MergeOptions {
        struct Response: Decodable {
            struct Repository: Decodable {
                struct Pull: Decodable {
                    struct AutoMergeRequest: Decodable {
                        struct Actor: Decodable { var login: String }
                        var mergeMethod: String
                        var enabledBy: Actor?
                    }
                    struct Base: Decodable {
                        struct Rules: Decodable { var nodes: [BaseRule] }
                        var rules: Rules?
                    }
                    struct Stack: Decodable {
                        var number: Int
                        var size: Int
                        var baseRefName: String
                    }
                    var baseRefName: String?
                    var mergeStateStatus: String?
                    var viewerCanMergeAsAdmin: Bool
                    var viewerCanEnableAutoMerge: Bool
                    var viewerCanEnableStackAutoMerge: Bool?
                    var viewerCanDisableAutoMerge: Bool
                    var viewerCanDisableStackAutoMerge: Bool?
                    var autoMergeRequest: AutoMergeRequest?
                    var stackAutoMergeRequest: AutoMergeRequest?
                    var stack: Stack?
                    var baseRef: Base?
                }
                var mergeCommitAllowed: Bool
                var squashMergeAllowed: Bool
                var rebaseMergeAllowed: Bool
                var autoMergeAllowed: Bool
                var viewerDefaultMergeMethod: String?
                var pullRequest: Pull?
            }
            var repository: Repository?
        }
        let data = try await graphql(
            Queries.mergeOptions,
            variables: ["owner": .string(ref.owner), "repo": .string(ref.repo), "number": .int(ref.number)],
            as: Response.self)
        guard let repository = data.repository, let pull = repository.pullRequest else {
            throw GitHubError("Pull request not found", status: 404)
        }
        var settings = Set<MergeMethod>()
        if repository.mergeCommitAllowed { settings.insert(.merge) }
        if repository.squashMergeAllowed { settings.insert(.squash) }
        if repository.rebaseMergeAllowed { settings.insert(.rebase) }

        let isStacked = pull.stack != nil
        var rules = pull.baseRef?.rules?.nodes ?? []
        if let stack = pull.stack, stack.baseRefName != pull.baseRefName {
            if let stackRules = await refRules(ref, branch: stack.baseRefName) {
                rules = stackRules
            }
        }
        let usesMergeQueue = rules.contains { $0.type == "MERGE_QUEUE" }
        let canBypass =
            if pull.viewerCanMergeAsAdmin { true } else { await canBypassRulesets(ref, rules: rules) }
        let activeAutoMerge = isStacked ? (pull.stackAutoMergeRequest ?? pull.autoMergeRequest) : pull.autoMergeRequest
        let autoMerge = activeAutoMerge.flatMap { request in
            MergeMethod(rawValue: request.mergeMethod).map {
                AutoMerge(method: $0, enabledBy: request.enabledBy?.login)
            }
        }
        let canEnableAuto =
            isStacked ? (pull.viewerCanEnableStackAutoMerge ?? pull.viewerCanEnableAutoMerge) : pull.viewerCanEnableAutoMerge
        let canDisableAuto =
            isStacked ? (pull.viewerCanDisableStackAutoMerge ?? pull.viewerCanDisableAutoMerge) : pull.viewerCanDisableAutoMerge
        return MergeOptions(
            methods: allowedMergeMethods(repository: settings, rules: rules),
            preferred: repository.viewerDefaultMergeMethod.flatMap(MergeMethod.init),
            status: pull.mergeStateStatus.flatMap(MergeStatus.init),
            canBypass: canBypass,
            autoMerge: autoMerge,
            canEnableAutoMerge: repository.autoMergeAllowed && canEnableAuto,
            canDisableAutoMerge: canDisableAuto,
            isStacked: isStacked,
            usesMergeQueue: usesMergeQueue)
    }

    /// Reads repository rules targeting `branch` (used when a stacked PR targets a parent PR's branch rather than
    /// the stack's ultimate target branch).
    private func refRules(_ ref: PullRef, branch: String) async -> [BaseRule]? {
        struct Response: Decodable {
            struct Repository: Decodable {
                struct Ref: Decodable {
                    struct Rules: Decodable { var nodes: [BaseRule] }
                    var rules: Rules?
                }
                var ref: Ref?
            }
            var repository: Repository?
        }
        let qualified = branch.hasPrefix("refs/") ? branch : "refs/heads/\(branch)"
        guard
            let data = try? await graphql(
                Queries.refRules,
                variables: [
                    "owner": .string(ref.owner),
                    "repo": .string(ref.repo),
                    "qualifiedName": .string(qualified),
                ],
                as: Response.self)
        else { return nil }
        return data.repository?.ref?.rules?.nodes
    }

    /// Whether the viewer may bypass every ruleset that holds the merge back. GraphQL's
    /// `viewerCanMergeAsAdmin` only knows about branch protection, so the rulesets are asked one by one.
    private func canBypassRulesets(_ ref: PullRef, rules: [BaseRule]) async -> Bool {
        struct Ruleset: Decodable { var current_user_can_bypass: String? }
        let ids = Set(rules.filter { mergeBlockingRules.contains($0.type) }.compactMap(\.repositoryRuleset?.databaseId))
        guard !ids.isEmpty else { return false }
        for id in ids {
            let ruleset = try? await rest("/repos/\(ref.owner)/\(ref.repo)/rulesets/\(id)", as: Ruleset.self)
            guard let mode = ruleset?.current_user_can_bypass, mode == "always" || mode == "pull_requests_only"
            else { return false }
        }
        return true
    }
}
