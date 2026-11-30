enum Queries {
    private static let actor = """
        fragment ActorFields on Actor {
          login
          avatarUrl(size: 64)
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

    static let pull = """
        \(actor)
        \(pullSummary)
        \(thread)
        query Pull($owner: String!, $repo: String!, $number: Int!) {
          repository(owner: $owner, name: $repo) {
            pullRequest(number: $number) {
              ...PullSummaryFields
              additions
              deletions
              changedFiles
              body
              bodyHTML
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
                  comments(first: 100) { totalCount nodes { id } }
                  author { __typename ...ActorFields }
                }
              }
              latestReviews(first: 50) {
                nodes {
                  state
                  author { ...ActorFields }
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
                  author { __typename ...ActorFields }
                }
              }
              timelineItems(last: 100, itemTypes: [PULL_REQUEST_COMMIT, HEAD_REF_FORCE_PUSHED_EVENT]) {
                nodes {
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
                }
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
              mergeStateStatus
              viewerCanMergeAsAdmin
              viewerCanEnableAutoMerge
              viewerCanDisableAutoMerge
              autoMergeRequest {
                mergeMethod
                enabledBy { login }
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
