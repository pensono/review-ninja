const ACTOR = /* GraphQL */ `
  fragment ActorFields on Actor {
    login
    avatarUrl(size: 64)
  }
`;

const PULL_SUMMARY = /* GraphQL */ `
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
    author {
      ...ActorFields
    }
    repository {
      name
      owner {
        login
      }
    }
    commits(last: 1) {
      totalCount
      nodes {
        commit {
          statusCheckRollup {
            state
          }
        }
      }
    }
  }
`;

export const VIEWER_QUERY = /* GraphQL */ `
  query Viewer {
    viewer {
      login
      name
      avatarUrl(size: 64)
    }
  }
`;

/**
 * One section of the inbox. Sections are separate requests because GitHub
 * runs each search in turn: asked for together, they take as long as their sum.
 */
export const INBOX_SECTION_QUERY = /* GraphQL */ `
  ${ACTOR}
  ${PULL_SUMMARY}
  query InboxSection($query: String!) {
    search(query: $query, type: ISSUE, first: 50) {
      issueCount
      nodes {
        ...PullSummaryFields
      }
    }
  }
`;

/** Pull requests by node id; ids GitHub cannot find come back as null. */
export const PULL_SUMMARIES_QUERY = /* GraphQL */ `
  ${ACTOR}
  ${PULL_SUMMARY}
  query PullSummaries($ids: [ID!]!) {
    nodes(ids: $ids) {
      ...PullSummaryFields
    }
  }
`;

const THREAD = /* GraphQL */ `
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
        originalCommit {
          oid
        }
        pullRequestReview {
          submittedAt
          commit {
            oid
          }
        }
      }
    }
    comments(first: 100) {
      nodes {
        id
        bodyHTML
        createdAt
        state
        url
        viewerCanDelete
        author {
          ...ActorFields
        }
      }
    }
  }
`;

export const PULL_QUERY = /* GraphQL */ `
  ${ACTOR}
  ${PULL_SUMMARY}
  ${THREAD}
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
        headRepositoryOwner {
          login
        }
        viewerDidAuthor
        pendingReviews: reviews(states: [PENDING], first: 5) {
          nodes {
            id
            viewerDidAuthor
          }
        }
        viewerLatestReview {
          state
        }
        files(first: 100) {
          pageInfo {
            hasNextPage
            endCursor
          }
          nodes {
            path
            viewerViewedState
          }
        }
        reviewThreads(first: 100) {
          pageInfo {
            hasNextPage
            endCursor
          }
          nodes {
            ...ThreadFields
          }
        }
        reviews(last: 100, states: [APPROVED, CHANGES_REQUESTED, COMMENTED, DISMISSED]) {
          nodes {
            id
            state
            viewerDidAuthor
            commit {
              oid
            }
            body
            bodyHTML
            submittedAt
            url
            isMinimized
            minimizedReason
            comments(first: 100) {
              totalCount
              nodes {
                id
              }
            }
            author {
              __typename
              ...ActorFields
            }
          }
        }
        latestReviews(first: 50) {
          nodes {
            state
            author {
              ...ActorFields
            }
          }
        }
        reviewRequests(first: 50) {
          nodes {
            requestedReviewer {
              __typename
              ... on Actor {
                ...ActorFields
              }
              ... on Team {
                name
                slug
                avatarUrl
              }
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
            author {
              __typename
              ...ActorFields
            }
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
                parents(first: 1) {
                  nodes {
                    oid
                  }
                }
                author {
                  name
                  user {
                    ...ActorFields
                  }
                }
              }
            }
            ... on HeadRefForcePushedEvent {
              id
              createdAt
              actor {
                ...ActorFields
              }
              beforeCommit {
                abbreviatedOid
              }
              afterCommit {
                abbreviatedOid
              }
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
                    ... on CheckRun {
                      name
                      status
                      conclusion
                      detailsUrl
                    }
                    ... on StatusContext {
                      context
                      state
                      targetUrl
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
`;

export const PULL_FILES_PAGE_QUERY = /* GraphQL */ `
  query PullFilesPage($owner: String!, $repo: String!, $number: Int!, $cursor: String!) {
    repository(owner: $owner, name: $repo) {
      pullRequest(number: $number) {
        files(first: 100, after: $cursor) {
          pageInfo {
            hasNextPage
            endCursor
          }
          nodes {
            path
            viewerViewedState
          }
        }
      }
    }
  }
`;

export const PULL_THREADS_PAGE_QUERY = /* GraphQL */ `
  ${ACTOR}
  ${THREAD}
  query PullThreadsPage($owner: String!, $repo: String!, $number: Int!, $cursor: String!) {
    repository(owner: $owner, name: $repo) {
      pullRequest(number: $number) {
        reviewThreads(first: 100, after: $cursor) {
          pageInfo {
            hasNextPage
            endCursor
          }
          nodes {
            ...ThreadFields
          }
        }
      }
    }
  }
`;

/** The pull request's node id and the viewer's unsubmitted review, if any. */
export const REVIEW_CONTEXT_QUERY = /* GraphQL */ `
  query ReviewContext($owner: String!, $repo: String!, $number: Int!) {
    repository(owner: $owner, name: $repo) {
      pullRequest(number: $number) {
        id
        pendingReviews: reviews(states: [PENDING], first: 5) {
          nodes {
            id
            viewerDidAuthor
          }
        }
      }
    }
  }
`;

export const MERGE_OPTIONS = /* GraphQL */ `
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
          enabledBy {
            login
          }
        }
        baseRef {
          rules(first: 100) {
            nodes {
              type
              parameters {
                ... on PullRequestParameters {
                  allowedMergeMethods
                }
              }
              repositoryRuleset {
                databaseId
              }
            }
          }
        }
      }
    }
  }
`;

export const MERGE_PULL = /* GraphQL */ `
  mutation MergePull($input: MergePullRequestInput!) {
    mergePullRequest(input: $input) {
      clientMutationId
    }
  }
`;

export const ENABLE_AUTO_MERGE = /* GraphQL */ `
  mutation EnableAutoMerge($input: EnablePullRequestAutoMergeInput!) {
    enablePullRequestAutoMerge(input: $input) {
      clientMutationId
    }
  }
`;

export const DISABLE_AUTO_MERGE = /* GraphQL */ `
  mutation DisableAutoMerge($input: DisablePullRequestAutoMergeInput!) {
    disablePullRequestAutoMerge(input: $input) {
      clientMutationId
    }
  }
`;

export const CLOSE_PULL = /* GraphQL */ `
  mutation ClosePull($input: ClosePullRequestInput!) {
    closePullRequest(input: $input) {
      clientMutationId
    }
  }
`;

export const REOPEN_PULL = /* GraphQL */ `
  mutation ReopenPull($input: ReopenPullRequestInput!) {
    reopenPullRequest(input: $input) {
      clientMutationId
    }
  }
`;

export const CONVERT_TO_DRAFT = /* GraphQL */ `
  mutation ConvertToDraft($input: ConvertPullRequestToDraftInput!) {
    convertPullRequestToDraft(input: $input) {
      clientMutationId
    }
  }
`;

export const MARK_READY = /* GraphQL */ `
  mutation MarkReady($input: MarkPullRequestReadyForReviewInput!) {
    markPullRequestReadyForReview(input: $input) {
      clientMutationId
    }
  }
`;

export const ADD_COMMENT = /* GraphQL */ `
  mutation AddComment($input: AddCommentInput!) {
    addComment(input: $input) {
      clientMutationId
    }
  }
`;

export const CREATE_REVIEW = /* GraphQL */ `
  mutation CreateReview($input: AddPullRequestReviewInput!) {
    addPullRequestReview(input: $input) {
      pullRequestReview {
        id
      }
    }
  }
`;

export const ADD_THREAD = /* GraphQL */ `
  mutation AddThread($input: AddPullRequestReviewThreadInput!) {
    addPullRequestReviewThread(input: $input) {
      thread {
        id
      }
    }
  }
`;

export const ADD_REPLY = /* GraphQL */ `
  mutation AddReply($input: AddPullRequestReviewThreadReplyInput!) {
    addPullRequestReviewThreadReply(input: $input) {
      comment {
        id
      }
    }
  }
`;

export const SUBMIT_REVIEW = /* GraphQL */ `
  mutation SubmitReview($input: SubmitPullRequestReviewInput!) {
    submitPullRequestReview(input: $input) {
      pullRequestReview {
        id
      }
    }
  }
`;

export const DELETE_REVIEW = /* GraphQL */ `
  mutation DeleteReview($input: DeletePullRequestReviewInput!) {
    deletePullRequestReview(input: $input) {
      pullRequestReview {
        id
      }
    }
  }
`;

export const DELETE_COMMENT = /* GraphQL */ `
  mutation DeleteComment($input: DeletePullRequestReviewCommentInput!) {
    deletePullRequestReviewComment(input: $input) {
      pullRequestReview {
        id
      }
    }
  }
`;

export const RESOLVE_THREAD = /* GraphQL */ `
  mutation ResolveThread($input: ResolveReviewThreadInput!) {
    resolveReviewThread(input: $input) {
      thread {
        id
      }
    }
  }
`;

export const UNRESOLVE_THREAD = /* GraphQL */ `
  mutation UnresolveThread($input: UnresolveReviewThreadInput!) {
    unresolveReviewThread(input: $input) {
      thread {
        id
      }
    }
  }
`;

export const MARK_VIEWED = /* GraphQL */ `
  mutation MarkViewed($input: MarkFileAsViewedInput!) {
    markFileAsViewed(input: $input) {
      clientMutationId
    }
  }
`;

export const UNMARK_VIEWED = /* GraphQL */ `
  mutation UnmarkViewed($input: UnmarkFileAsViewedInput!) {
    unmarkFileAsViewed(input: $input) {
      clientMutationId
    }
  }
`;

export const REVIEWER_CANDIDATES_QUERY = /* GraphQL */ `
  query ReviewerCandidates($owner: String!, $repo: String!, $number: Int!) {
    repository(owner: $owner, name: $repo) {
      owner {
        __typename
        ... on Organization {
          login
        }
      }
      pullRequest(number: $number) {
        suggestedReviewers {
          reviewer {
            login
            name
            avatarUrl
          }
        }
      }
      assignableUsers(first: 100) {
        pageInfo {
          hasNextPage
          endCursor
        }
        nodes {
          login
          name
          avatarUrl
        }
      }
      mentionableUsers(first: 100) {
        pageInfo {
          hasNextPage
          endCursor
        }
        nodes {
          login
          name
          avatarUrl
        }
      }
    }
  }
`;

export const ASSIGNABLE_USERS_PAGE_QUERY = /* GraphQL */ `
  query AssignableUsersPage($owner: String!, $repo: String!, $after: String!) {
    repository(owner: $owner, name: $repo) {
      assignableUsers(first: 100, after: $after) {
        pageInfo {
          hasNextPage
          endCursor
        }
        nodes {
          login
          name
          avatarUrl
        }
      }
    }
  }
`;

export const MENTIONABLE_USERS_PAGE_QUERY = /* GraphQL */ `
  query MentionableUsersPage($owner: String!, $repo: String!, $after: String!) {
    repository(owner: $owner, name: $repo) {
      mentionableUsers(first: 100, after: $after) {
        pageInfo {
          hasNextPage
          endCursor
        }
        nodes {
          login
          name
          avatarUrl
        }
      }
    }
  }
`;

export const REPO_ORG_TEAMS_QUERY = /* GraphQL */ `
  query RepoOrgTeams($owner: String!, $repo: String!) {
    repository(owner: $owner, name: $repo) {
      owner {
        __typename
        ... on Organization {
          teams(first: 50) {
            nodes {
              name
              slug
              avatarUrl
            }
          }
        }
      }
    }
  }
`;

export const ORG_MEMBERS_PAGE_QUERY = /* GraphQL */ `
  query OrgMembersPage($login: String!, $after: String) {
    organization(login: $login) {
      membersWithRole(first: 100, after: $after) {
        pageInfo {
          hasNextPage
          endCursor
        }
        nodes {
          login
          name
          avatarUrl
        }
      }
    }
  }
`;

export const SEARCH_GITHUB_USERS_QUERY = /* GraphQL */ `
  query SearchGitHubUsers($search: String!) {
    search(type: USER, query: $search, first: 15) {
      nodes {
        ... on User {
          login
          name
          avatarUrl
        }
      }
    }
  }
`;
