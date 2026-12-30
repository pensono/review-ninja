enum Queries {
    private static let actor = """
        fragment ActorFields on Actor {
          __typename
          login
          avatarUrl(size: 64)
        }
        """

    private static let reactionGroup = """
        fragment ReactionGroupFields on ReactionGroup {
          content
          viewerHasReacted
          reactors(first: 10) {
            totalCount
            nodes { ... on Actor { login } }
          }
        }
        """

    /// Count-only variant for `reviewThreads` (100×100 nested comments), avoiding a 100k-node GraphQL cost spike.
    private static let reactionGroupCounts = """
        fragment ReactionGroupCountFields on ReactionGroup {
          content
          viewerHasReacted
          reactors { totalCount }
        }
        """

    private static let pullSummary = """
        fragment PullSummaryFields on PullRequest {
          id
          number
          title
          url
          state
          isDraft
          viewerCanUpdate
          createdAt
          updatedAt
          headRefName
          reviewDecision
          author { ...ActorFields }
          repository { name owner { login } }
          commits(last: 1) {
            totalCount
            nodes { commit { statusCheckRollup { state } } }
          }
          summaryThreads: reviewThreads(first: 100) {
            nodes { isResolved }
          }
          labels(first: 10) {
            nodes { name color }
          }
        }
        """

    private static let thread = """
        fragment ThreadFields on PullRequestReviewThread {
          id
          path
          line
          startLine
          originalLine
          originalStartLine
          diffSide
          startDiffSide
          subjectType
          isResolved
          isOutdated
          viewerCanReply
          viewerCanResolve
          viewerCanUnresolve
          first: comments(first: 1) {
            nodes {
              diffHunk
              originalCommit { oid }
              pullRequestReview { submittedAt commit { oid } }
            }
          }
          comments(first: 100) {
            nodes {
              id
              body
              bodyHTML
              createdAt
              state
              url
              viewerCanDelete
              viewerCanUpdate
              viewerDidAuthor
              viewerCanReact
              reactionGroups { ...ReactionGroupCountFields }
              author { ...ActorFields }
            }
          }
        }
        """

    static let viewer = """
        query Viewer {
          viewer { login name avatarUrl(size: 64) }
        }
        """

    /// One section of the inbox. Sections are separate requests because GitHub
    /// runs each search in turn: asked for together, they take as long as their sum.
    static let inboxSection = """
        \(actor)
        \(pullSummary)
        query InboxSection($query: String!) {
          search(query: $query, type: ISSUE, first: 50) {
            issueCount
            nodes { ...PullSummaryFields }
          }
        }
        """

    /// Pull requests by node id; ids GitHub cannot find come back as null.
    static let pullSummaries = """
        \(actor)
        \(pullSummary)
        query PullSummaries($ids: [ID!]!) {
          nodes(ids: $ids) { ...PullSummaryFields }
        }
        """

    private static let timelineItemTypes = """
        [
          PULL_REQUEST_COMMIT,
          HEAD_REF_FORCE_PUSHED_EVENT,
          READY_FOR_REVIEW_EVENT,
          CONVERT_TO_DRAFT_EVENT,
          REVIEW_REQUESTED_EVENT,
          REVIEW_REQUEST_REMOVED_EVENT,
          REVIEW_DISMISSED_EVENT,
          MERGED_EVENT,
          CLOSED_EVENT,
          REOPENED_EVENT,
          RENAMED_TITLE_EVENT,
          BASE_REF_CHANGED_EVENT,
          HEAD_REF_DELETED_EVENT,
          HEAD_REF_RESTORED_EVENT,
          AUTO_MERGE_ENABLED_EVENT,
          AUTO_MERGE_DISABLED_EVENT,
          ADDED_TO_MERGE_QUEUE_EVENT,
          REMOVED_FROM_MERGE_QUEUE_EVENT,
          CROSS_REFERENCED_EVENT,
          LABELED_EVENT,
          UNLABELED_EVENT,
          ASSIGNED_EVENT,
          UNASSIGNED_EVENT
        ]
        """

    private static let timelineItemFields = """
        fragment TimelineItemFields on PullRequestTimelineItems {
          __typename
          ... on PullRequestCommit {
            id
            url
            commit {
              oid
              abbreviatedOid
              messageHeadline
              committedDate
              parents(first: 1) { nodes { oid } }
              author { name user { ...ActorFields } }
            }
          }
          ... on HeadRefForcePushedEvent {
            id
            createdAt
            actor { ...ActorFields }
            beforeCommit { abbreviatedOid }
            afterCommit { abbreviatedOid }
          }
          ... on ReadyForReviewEvent {
            id
            createdAt
            actor { ...ActorFields }
          }
          ... on ConvertToDraftEvent {
            id
            createdAt
            actor { ...ActorFields }
          }
          ... on ReviewRequestedEvent {
            id
            createdAt
            actor { ...ActorFields }
            requestedReviewer {
              __typename
              ... on Actor { ...ActorFields }
              ... on Team { name slug }
            }
          }
          ... on ReviewRequestRemovedEvent {
            id
            createdAt
            actor { ...ActorFields }
            requestedReviewer {
              __typename
              ... on Actor { ...ActorFields }
              ... on Team { name slug }
            }
          }
          ... on ReviewDismissedEvent {
            id
            createdAt
            actor { ...ActorFields }
            dismissalMessage
            review { author { ...ActorFields } }
          }
          ... on MergedEvent {
            id
            createdAt
            actor { ...ActorFields }
            mergeRefName
            mergeCommit: commit { abbreviatedOid }
          }
          ... on ClosedEvent {
            id
            createdAt
            actor { ...ActorFields }
          }
          ... on ReopenedEvent {
            id
            createdAt
            actor { ...ActorFields }
          }
          ... on RenamedTitleEvent {
            id
            createdAt
            actor { ...ActorFields }
            previousTitle
            currentTitle
          }
          ... on BaseRefChangedEvent {
            id
            createdAt
            actor { ...ActorFields }
            previousRefName
            currentRefName
          }
          ... on HeadRefDeletedEvent {
            id
            createdAt
            actor { ...ActorFields }
            headRefName
          }
          ... on HeadRefRestoredEvent {
            id
            createdAt
            actor { ...ActorFields }
          }
          ... on AutoMergeEnabledEvent {
            id
            createdAt
            actor { ...ActorFields }
          }
          ... on AutoMergeDisabledEvent {
            id
            createdAt
            actor { ...ActorFields }
          }
          ... on AddedToMergeQueueEvent {
            id
            createdAt
            actor { ...ActorFields }
          }
          ... on RemovedFromMergeQueueEvent {
            id
            createdAt
            actor { ...ActorFields }
          }
          ... on CrossReferencedEvent {
            id
            createdAt
            actor { ...ActorFields }
            isCrossRepository
            source {
              __typename
              ... on PullRequest {
                number
                title
                url
                repository { nameWithOwner }
              }
              ... on Issue {
                number
                title
                url
                repository { nameWithOwner }
              }
            }
          }
          ... on LabeledEvent {
            id
            createdAt
            actor { ...ActorFields }
            label { name color }
          }
          ... on UnlabeledEvent {
            id
            createdAt
            actor { ...ActorFields }
            label { name color }
          }
          ... on AssignedEvent {
            id
            createdAt
            actor { ...ActorFields }
            assignee {
              __typename
              ... on Actor { ...ActorFields }
            }
          }
          ... on UnassignedEvent {
            id
            createdAt
            actor { ...ActorFields }
            assignee {
              __typename
              ... on Actor { ...ActorFields }
            }
          }
        }
        """

    static let pull = """
        \(actor)
        \(reactionGroup)
        \(reactionGroupCounts)
        \(pullSummary)
        \(thread)
        \(timelineItemFields)
        query Pull($owner: String!, $repo: String!, $number: Int!) {
          repository(owner: $owner, name: $repo) {
            pullRequest(number: $number) {
              ...PullSummaryFields
              additions
              deletions
              changedFiles
              body
              bodyHTML
              viewerCanReact
              reactionGroups { ...ReactionGroupFields }
              baseRefName
              baseRefOid
              headRefName
              headRefOid
              isCrossRepository
              headRepositoryOwner { login }
              viewerDidAuthor
              pendingReviews: reviews(states: [PENDING], first: 5) {
                nodes { id viewerDidAuthor }
              }
              viewerLatestReview { state }
              files(first: 100) {
                pageInfo { hasNextPage endCursor }
                nodes { path viewerViewedState }
              }
              reviewThreads(first: 100) {
                pageInfo { hasNextPage endCursor }
                nodes { ...ThreadFields }
              }
              reviews(last: 100, states: [APPROVED, CHANGES_REQUESTED, COMMENTED, DISMISSED]) {
                nodes {
                  id
                  state
                  viewerDidAuthor
                  commit { oid }
                  body
                  bodyHTML
                  submittedAt
                  url
                  isMinimized
                  minimizedReason
                  viewerCanUpdate
                  viewerCanReact
                  reactionGroups { ...ReactionGroupFields }
                  comments(first: 100) { totalCount nodes { id } }
                  author { __typename ...ActorFields }
                }
              }
              latestReviews(first: 50) {
                nodes {
                  state
                  commit { oid }
                  author { __typename ...ActorFields }
                }
              }
              reviewRequests(first: 50) {
                nodes {
                  requestedReviewer {
                    __typename
                    ... on Actor { ...ActorFields }
                    ... on Team { name slug avatarUrl }
                  }
                }
              }
              comments(last: 50) {
                nodes {
                  id
                  body
                  bodyHTML
                  createdAt
                  updatedAt
                  url
                  isMinimized
                  minimizedReason
                  viewerCanDelete
                  viewerCanUpdate
                  viewerDidAuthor
                  viewerCanReact
                  reactionGroups { ...ReactionGroupFields }
                  author { __typename ...ActorFields }
                }
              }
              timelineItems(first: 100, itemTypes: \(timelineItemTypes)) {
                pageInfo { hasNextPage endCursor }
                nodes { ...TimelineItemFields }
              }
              checkCommit: commits(last: 1) {
                nodes {
                  commit {
                    statusCheckRollup {
                      contexts(first: 100) {
                        nodes {
                          __typename
                          ... on CheckRun { name status conclusion detailsUrl }
                          ... on StatusContext { context state targetUrl }
                        }
                      }
                    }
                  }
                }
              }
              stackEntry { position }
              stack {
                number
                size
                baseRefName
                entries(first: 100) {
                  nodes {
                    position
                    pullRequest {
                      number
                      title
                      state
                      isDraft
                      reviewDecision
                      headRefName
                      url
                      commits(last: 1) {
                        nodes {
                          commit {
                            statusCheckRollup { state }
                          }
                        }
                      }
                    }
                  }
                }
              }
            }
          }
        }
        """

    static let pullFilesPage = """
        query PullFilesPage($owner: String!, $repo: String!, $number: Int!, $cursor: String!) {
          repository(owner: $owner, name: $repo) {
            pullRequest(number: $number) {
              files(first: 100, after: $cursor) {
                pageInfo { hasNextPage endCursor }
                nodes { path viewerViewedState }
              }
            }
          }
        }
        """

    static let pullThreadsPage = """
        \(actor)
        \(reactionGroupCounts)
        \(thread)
        query PullThreadsPage($owner: String!, $repo: String!, $number: Int!, $cursor: String!) {
          repository(owner: $owner, name: $repo) {
            pullRequest(number: $number) {
              reviewThreads(first: 100, after: $cursor) {
                pageInfo { hasNextPage endCursor }
                nodes { ...ThreadFields }
              }
            }
          }
        }
        """

    static let commentReactors = """
        \(reactionGroup)
        query CommentReactors($ids: [ID!]!) {
          nodes(ids: $ids) {
            ... on PullRequestReviewComment {
              id
              reactionGroups { ...ReactionGroupFields }
            }
          }
        }
        """

    static let pullTimelinePage = """
        \(actor)
        \(timelineItemFields)
        query PullTimelinePage($owner: String!, $repo: String!, $number: Int!, $cursor: String!) {
          repository(owner: $owner, name: $repo) {
            pullRequest(number: $number) {
              timelineItems(first: 100, after: $cursor, itemTypes: \(timelineItemTypes)) {
                pageInfo { hasNextPage endCursor }
                nodes { ...TimelineItemFields }
              }
            }
          }
        }
        """

    /// The pull request's node id and the viewer's unsubmitted review, if any.
    static let reviewContext = """
        query ReviewContext($owner: String!, $repo: String!, $number: Int!) {
          repository(owner: $owner, name: $repo) {
            pullRequest(number: $number) {
              id
              pendingReviews: reviews(states: [PENDING], first: 5) {
                nodes { id viewerDidAuthor }
              }
            }
          }
        }
        """

    static let mergeOptions = """
        query MergeOptions($owner: String!, $repo: String!, $number: Int!) {
          repository(owner: $owner, name: $repo) {
            mergeCommitAllowed
            squashMergeAllowed
            rebaseMergeAllowed
            autoMergeAllowed
            viewerDefaultMergeMethod
            pullRequest(number: $number) {
              baseRefName
              mergeStateStatus
              viewerCanMergeAsAdmin
              viewerCanEnableAutoMerge
              viewerCanEnableStackAutoMerge: viewerCanEnableAutoMerge(includeStack: true)
              viewerCanDisableAutoMerge
              viewerCanDisableStackAutoMerge: viewerCanDisableAutoMerge(includeStack: true)
              autoMergeRequest {
                mergeMethod
                enabledBy { login }
              }
              stackAutoMergeRequest: autoMergeRequest(includeStack: true) {
                mergeMethod
                enabledBy { login }
              }
              stack {
                number
                size
                baseRefName
              }
              baseRef {
                rules(first: 100) {
                  nodes {
                    type
                    parameters { ... on PullRequestParameters { allowedMergeMethods } }
                    repositoryRuleset { databaseId }
                  }
                }
              }
            }
          }
        }
        """

    static let refRules = """
        query RefRules($owner: String!, $repo: String!, $qualifiedName: String!) {
          repository(owner: $owner, name: $repo) {
            ref(qualifiedName: $qualifiedName) {
              rules(first: 100) {
                nodes {
                  type
                  parameters { ... on PullRequestParameters { allowedMergeMethods } }
                  repositoryRuleset { databaseId }
                }
              }
            }
          }
        }
        """

    static let mergePull = """
        mutation MergePull($input: MergePullRequestInput!) {
          mergePullRequest(input: $input) { clientMutationId }
        }
        """

    static let enableAutoMerge = """
        mutation EnableAutoMerge($input: EnablePullRequestAutoMergeInput!) {
          enablePullRequestAutoMerge(input: $input) { clientMutationId }
        }
        """

    static let disableAutoMerge = """
        mutation DisableAutoMerge($input: DisablePullRequestAutoMergeInput!) {
          disablePullRequestAutoMerge(input: $input) { clientMutationId }
        }
        """

    static let closePull = """
        mutation ClosePull($input: ClosePullRequestInput!) {
          closePullRequest(input: $input) { clientMutationId }
        }
        """

    static let reopenPull = """
        mutation ReopenPull($input: ReopenPullRequestInput!) {
          reopenPullRequest(input: $input) { clientMutationId }
        }
        """

    static let convertToDraft = """
        mutation ConvertToDraft($input: ConvertPullRequestToDraftInput!) {
          convertPullRequestToDraft(input: $input) { clientMutationId }
        }
        """

    static let markReady = """
        mutation MarkReady($input: MarkPullRequestReadyForReviewInput!) {
          markPullRequestReadyForReview(input: $input) { clientMutationId }
        }
        """

    static let updatePullTitle = """
        mutation UpdatePullTitle($input: UpdatePullRequestInput!) {
          updatePullRequest(input: $input) { pullRequest { id title } }
        }
        """

    static let addComment = """
        mutation AddComment($input: AddCommentInput!) {
          addComment(input: $input) { clientMutationId }
        }
        """

    static let createReview = """
        mutation CreateReview($input: AddPullRequestReviewInput!) {
          addPullRequestReview(input: $input) { pullRequestReview { id } }
        }
        """

    static let addThread = """
        mutation AddThread($input: AddPullRequestReviewThreadInput!) {
          addPullRequestReviewThread(input: $input) { thread { id } }
        }
        """

    static let addReply = """
        mutation AddReply($input: AddPullRequestReviewThreadReplyInput!) {
          addPullRequestReviewThreadReply(input: $input) { comment { id } }
        }
        """

    static let submitReview = """
        mutation SubmitReview($input: SubmitPullRequestReviewInput!) {
          submitPullRequestReview(input: $input) { pullRequestReview { id } }
        }
        """

    static let deleteReview = """
        mutation DeleteReview($input: DeletePullRequestReviewInput!) {
          deletePullRequestReview(input: $input) { pullRequestReview { id } }
        }
        """

    static let deleteComment = """
        mutation DeleteComment($input: DeletePullRequestReviewCommentInput!) {
          deletePullRequestReviewComment(input: $input) { pullRequestReview { id } }
        }
        """

    static let deleteIssueComment = """
        mutation DeleteIssueComment($input: DeleteIssueCommentInput!) {
          deleteIssueComment(input: $input) { clientMutationId }
        }
        """

    static let updateReviewComment = """
        mutation UpdateReviewComment($input: UpdatePullRequestReviewCommentInput!) {
          updatePullRequestReviewComment(input: $input) { pullRequestReviewComment { id } }
        }
        """

    static let updateIssueComment = """
        mutation UpdateIssueComment($input: UpdateIssueCommentInput!) {
          updateIssueComment(input: $input) { issueComment { id } }
        }
        """

    static let updateReview = """
        mutation UpdateReview($input: UpdatePullRequestReviewInput!) {
          updatePullRequestReview(input: $input) { pullRequestReview { id } }
        }
        """

    static let resolveThread = """
        mutation ResolveThread($input: ResolveReviewThreadInput!) {
          resolveReviewThread(input: $input) { thread { id } }
        }
        """

    static let unresolveThread = """
        mutation UnresolveThread($input: UnresolveReviewThreadInput!) {
          unresolveReviewThread(input: $input) { thread { id } }
        }
        """

    static let markViewed = """
        mutation MarkViewed($input: MarkFileAsViewedInput!) {
          markFileAsViewed(input: $input) { clientMutationId }
        }
        """

    static let unmarkViewed = """
        mutation UnmarkViewed($input: UnmarkFileAsViewedInput!) {
          unmarkFileAsViewed(input: $input) { clientMutationId }
        }
        """

    static let addReaction = """
        mutation AddReaction($input: AddReactionInput!) {
          addReaction(input: $input) { clientMutationId }
        }
        """

    static let removeReaction = """
        mutation RemoveReaction($input: RemoveReactionInput!) {
          removeReaction(input: $input) { clientMutationId }
        }
        """

    static let reviewerCandidates = """
        query ReviewerCandidates($owner: String!, $repo: String!, $number: Int!) {
          repository(owner: $owner, name: $repo) {
            owner {
              __typename
              ... on Organization { login }
            }
            pullRequest(number: $number) {
              suggestedReviewers {
                reviewer { login name avatarUrl }
              }
            }
            assignableUsers(first: 100) {
              pageInfo { hasNextPage endCursor }
              nodes { login name avatarUrl }
            }
            mentionableUsers(first: 100) {
              pageInfo { hasNextPage endCursor }
              nodes { login name avatarUrl }
            }
          }
        }
        """

    static let assignableUsersPage = """
        query AssignableUsersPage($owner: String!, $repo: String!, $after: String!) {
          repository(owner: $owner, name: $repo) {
            assignableUsers(first: 100, after: $after) {
              pageInfo { hasNextPage endCursor }
              nodes { login name avatarUrl }
            }
          }
        }
        """

    static let mentionableUsersPage = """
        query MentionableUsersPage($owner: String!, $repo: String!, $after: String!) {
          repository(owner: $owner, name: $repo) {
            mentionableUsers(first: 100, after: $after) {
              pageInfo { hasNextPage endCursor }
              nodes { login name avatarUrl }
            }
          }
        }
        """

    static let repoOrgTeams = """
        query RepoOrgTeams($owner: String!, $repo: String!) {
          repository(owner: $owner, name: $repo) {
            owner {
              __typename
              ... on Organization {
                teams(first: 50) {
                  nodes { name slug avatarUrl }
                }
              }
            }
          }
        }
        """

    static let orgMembersPage = """
        query OrgMembersPage($login: String!, $after: String) {
          organization(login: $login) {
            membersWithRole(first: 100, after: $after) {
              pageInfo { hasNextPage endCursor }
              nodes { login name avatarUrl }
            }
          }
        }
        """

    static let searchGitHubUsers = """
        query SearchGitHubUsers($search: String!) {
          search(type: USER, query: $search, first: 15) {
            nodes {
              ... on User { login name avatarUrl }
            }
          }
        }
        """
}
