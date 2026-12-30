import { DEFAULT_PRIORITY, mergeSearches, priorityQueries, type PriorityRules } from "@/lib/priority";
import { mergeTriageSearches, triageQueries, type TriageList } from "@/lib/triage";
import type { DirectoryEntry } from "@/lib/tree";

import { buildActivity, hiddenReason, type TimelineCommit, withoutStatusReports } from "./activity";
import { CODEX_LOGIN, GREPTILE_LOGIN, isSummarizedBot, summarizeBots } from "./bots";
import { gotoQueries, sortGotoResults } from "./goto";
import { previewPages } from "./previews";
import { encodePath, GitHubError, graphql, rest, restRaw } from "./client";
import { threadExcerpt } from "./excerpt";
import {
  COMMENT_REACTORS_QUERY,
  INBOX_SECTION_QUERY,
  PULL_SUMMARIES_QUERY,
  PULL_FILES_PAGE_QUERY,
  PULL_QUERY,
  PULL_THREADS_PAGE_QUERY,
  PULL_TIMELINE_PAGE_QUERY,
  VIEWER_QUERY,
} from "./queries";
import {
  type ActivityEntry,
  type Actor,
  type ChangedFile,
  type CheckItem,
  type CheckState,
  type FileContent,
  type FileStatus,
  type InlineComment,
  type InboxSection,
  type InboxSectionId,
  type CompareResult,
  type PullCommit,
  type PullDetail,
  type PullRef,
  type PullState,
  REACTION_CONTENTS,
  type PullSummary,
  type ReactionContent,
  type ReactionGroup,
  type ReviewDecision,
  type ReviewerState,
  type ReviewState,
  type ReviewThread,
  type ViewedState,
  type Viewer,
} from "./types";

/** GitHub's REST file listing stops at 3000 files. */
const MAX_FILES = 3000;
const PAGE_SIZE = 100;
/** Files larger than this are not sent to the browser. */
const MAX_TEXT_BYTES = 2 * 1024 * 1024;

interface GqlActor {
  __typename?: string;
  login: string;
  avatarUrl: string;
}

interface GqlReactionGroup {
  content: string;
  viewerHasReacted: boolean;
  reactors: { totalCount: number; nodes?: ({ login?: string | null } | null)[] };
}

const VALID_REACTION_CONTENTS = new Set<string>(REACTION_CONTENTS);

function reactionsOf(groups?: GqlReactionGroup[] | null): ReactionGroup[] {
  if (!groups) return [];
  const out: ReactionGroup[] = [];
  for (const group of groups) {
    if (group.reactors.totalCount > 0 && VALID_REACTION_CONTENTS.has(group.content)) {
      const users = (group.reactors.nodes ?? [])
        .map((n) => n?.login)
        .filter((login): login is string => Boolean(login));
      out.push({
        content: group.content as ReactionContent,
        count: group.reactors.totalCount,
        viewerHasReacted: group.viewerHasReacted,
        ...(users.length > 0 ? { users } : {}),
      });
    }
  }
  return out;
}

interface GqlAuthor extends GqlActor {
  __typename: string;
}

interface GqlRequestedReviewer {
  __typename: string;
  login?: string;
  name?: string;
  slug?: string;
}

type GqlTimelineItem =
  | {
      __typename: "PullRequestCommit";
      id: string;
      url: string;
      commit: {
        oid: string;
        abbreviatedOid: string;
        messageHeadline: string;
        committedDate: string;
        parents: { nodes: { oid: string }[] };
        author: { name: string | null; user: GqlActor | null } | null;
      };
    }
  | {
      __typename: "HeadRefForcePushedEvent";
      id: string;
      createdAt: string;
      actor: GqlActor | null;
      beforeCommit: { abbreviatedOid: string } | null;
      afterCommit: { abbreviatedOid: string } | null;
    }
  | {
      __typename:
        | "ReadyForReviewEvent"
        | "ConvertToDraftEvent"
        | "ClosedEvent"
        | "ReopenedEvent"
        | "HeadRefRestoredEvent"
        | "AutoMergeEnabledEvent"
        | "AutoMergeDisabledEvent"
        | "AddedToMergeQueueEvent"
        | "RemovedFromMergeQueueEvent";
      id: string;
      createdAt: string;
      actor: GqlActor | null;
    }
  | {
      __typename: "ReviewRequestedEvent" | "ReviewRequestRemovedEvent";
      id: string;
      createdAt: string;
      actor: GqlActor | null;
      requestedReviewer: GqlRequestedReviewer | null;
    }
  | {
      __typename: "ReviewDismissedEvent";
      id: string;
      createdAt: string;
      actor: GqlActor | null;
      dismissalMessageHTML: string | null;
      review: { author: GqlActor | null } | null;
    }
  | {
      __typename: "MergedEvent";
      id: string;
      createdAt: string;
      actor: GqlActor | null;
      mergeRefName: string | null;
      mergeCommit: { abbreviatedOid: string } | null;
    }
  | {
      __typename: "RenamedTitleEvent";
      id: string;
      createdAt: string;
      actor: GqlActor | null;
      previousTitle: string;
      currentTitle: string;
    }
  | {
      __typename: "BaseRefChangedEvent";
      id: string;
      createdAt: string;
      actor: GqlActor | null;
      previousRefName: string;
      currentRefName: string;
    }
  | {
      __typename: "HeadRefDeletedEvent";
      id: string;
      createdAt: string;
      actor: GqlActor | null;
      headRefName: string;
    }
  | {
      __typename: "CrossReferencedEvent";
      id: string;
      createdAt: string;
      actor: GqlActor | null;
      isCrossRepository: boolean;
      source: {
        __typename: string;
        number?: number;
        title?: string;
        url?: string;
        repository?: { nameWithOwner: string } | null;
      } | null;
    }
  | {
      __typename: "LabeledEvent" | "UnlabeledEvent";
      id: string;
      createdAt: string;
      actor: GqlActor | null;
      label: { name: string; color: string | null } | null;
    }
  | {
      __typename: "AssignedEvent" | "UnassignedEvent";
      id: string;
      createdAt: string;
      actor: GqlActor | null;
      assignee: { __typename: string; login?: string } | null;
    };

interface GqlPullSummary {
  id: string;
  number: number;
  title: string;
  url: string;
  viewerCanUpdate: boolean;
  state: PullSummary["state"];
  isDraft: boolean;
  createdAt: string;
  updatedAt: string;
  headRefName?: string;
  reviewDecision: PullSummary["reviewDecision"];
  author: GqlActor | null;
  repository: { name: string; owner: { login: string } };
  commits: {
    totalCount: number;
    nodes: { commit: { statusCheckRollup: { state: CheckState } | null } }[];
  };
  summaryThreads?: {
    nodes: { isResolved: boolean }[];
  };
  labels?: {
    nodes: { name: string; color: string | null }[];
  };
}

interface GqlThread {
  id: string;
  path: string;
  line: number | null;
  startLine: number | null;
  originalLine: number | null;
  originalStartLine: number | null;
  diffSide: "LEFT" | "RIGHT";
  startDiffSide: "LEFT" | "RIGHT" | null;
  subjectType: "LINE" | "FILE";
  isResolved: boolean;
  isOutdated: boolean;
  viewerCanReply: boolean;
  viewerCanResolve: boolean;
  viewerCanUnresolve: boolean;
  first: {
    nodes: {
      diffHunk: string;
      originalCommit: { oid: string } | null;
      pullRequestReview: { submittedAt: string | null; commit: { oid: string } | null } | null;
    }[];
  };
  comments: {
    nodes: {
      id: string;
      body?: string;
      bodyHTML: string;
      createdAt: string;
      state: "PENDING" | "SUBMITTED";
      url: string;
      viewerCanDelete: boolean;
      viewerCanUpdate?: boolean;
      viewerDidAuthor?: boolean;
      viewerCanReact?: boolean;
      reactionGroups?: GqlReactionGroup[];
      author: GqlActor | null;
    }[];
  };
}

interface PageInfo {
  hasNextPage: boolean;
  endCursor: string | null;
}

interface GqlViewedFile {
  path: string;
  viewerViewedState: ViewedState;
}

type GqlCheckContext =
  | {
      __typename: "CheckRun";
      name: string;
      status: string;
      conclusion: string | null;
      detailsUrl: string | null;
    }
  | { __typename: "StatusContext"; context: string; state: CheckState; targetUrl: string | null };

interface GqlPull extends GqlPullSummary {
  additions: number;
  deletions: number;
  changedFiles: number;
  body: string;
  bodyHTML: string;
  viewerCanReact?: boolean;
  reactionGroups?: GqlReactionGroup[];
  baseRefName: string;
  baseRefOid: string;
  headRefName: string;
  headRefOid: string;
  isCrossRepository: boolean;
  headRepositoryOwner: { login: string } | null;
  viewerDidAuthor: boolean;
  pendingReviews: { nodes: { id: string; viewerDidAuthor: boolean }[] };
  viewerLatestReview: { state: ReviewState } | null;
  files: { pageInfo: PageInfo; nodes: GqlViewedFile[] } | null;
  reviewThreads: { pageInfo: PageInfo; nodes: GqlThread[] };
  reviews: {
    nodes: {
      id: string;
      state: ReviewState;
      viewerDidAuthor: boolean;
      commit: { oid: string } | null;
      body: string;
      bodyHTML: string;
      submittedAt: string | null;
      url: string;
      isMinimized: boolean;
      minimizedReason: string | null;
      viewerCanUpdate?: boolean;
      viewerCanReact?: boolean;
      reactionGroups?: GqlReactionGroup[];
      comments: { totalCount: number; nodes: { id: string }[] };
      author: GqlAuthor | null;
    }[];
  };
  latestReviews: { nodes: { state: ReviewState; commit: { oid: string } | null; author: GqlAuthor | null }[] } | null;
  reviewRequests: {
    nodes: {
      requestedReviewer:
        | { __typename: "Team"; name: string; slug: string; avatarUrl: string | null }
        | { __typename: "User" | "Bot" | "Mannequin"; login: string; avatarUrl: string }
        | null;
    }[];
  } | null;
  comments: {
    nodes: {
      id: string;
      body: string;
      bodyHTML: string;
      createdAt: string;
      updatedAt: string;
      url: string;
      isMinimized: boolean;
      minimizedReason: string | null;
      viewerCanDelete?: boolean;
      viewerCanUpdate?: boolean;
      viewerDidAuthor?: boolean;
      viewerCanReact?: boolean;
      reactionGroups?: GqlReactionGroup[];
      author: GqlAuthor | null;
    }[];
  };
  timelineItems: { pageInfo?: PageInfo; nodes: GqlTimelineItem[] };
  checkCommit: {
    nodes: {
      commit: { statusCheckRollup: { contexts: { nodes: GqlCheckContext[] } } | null };
    }[];
  };
  stackEntry?: { position: number } | null;
  stack?: {
    number: number;
    size: number;
    baseRefName: string;
    entries: {
      nodes: ({
        position: number;
        pullRequest: {
          number: number;
          title: string;
          state: PullState;
          isDraft: boolean;
          reviewDecision: ReviewDecision;
          headRefName?: string;
          url: string;
          commits?: {
            nodes: { commit: { statusCheckRollup: { state: CheckState } | null } }[];
          };
        } | null;
      } | null)[];
    };
  } | null;
}

interface RestFile {
  filename: string;
  previous_filename?: string;
  status: FileStatus;
  additions: number;
  deletions: number;
  patch?: string;
}

function actor(a: GqlActor | null): Actor | null {
  if (!a) return null;
  return a.__typename === "Bot" ? { login: a.login, avatarUrl: a.avatarUrl, isBot: true } : { login: a.login, avatarUrl: a.avatarUrl };
}

function summary(p: GqlPullSummary): PullSummary {
  return {
    id: p.id,
    owner: p.repository.owner.login,
    repo: p.repository.name,
    number: p.number,
    title: p.title,
    url: p.url,
    state: p.state,
    isDraft: p.isDraft,
    author: actor(p.author),
    createdAt: p.createdAt,
    updatedAt: p.updatedAt,
    reviewDecision: p.reviewDecision,
    checkState: p.commits.nodes[0]?.commit.statusCheckRollup?.state ?? null,
    viewerCanUpdate: p.viewerCanUpdate,
    ...(p.headRefName ? { headRefName: p.headRefName } : {}),
    ...(p.summaryThreads
      ? { openThreadCount: p.summaryThreads.nodes.filter((t) => !t.isResolved).length }
      : {}),
    ...(p.labels ? { labels: p.labels.nodes.map((l) => ({ name: l.name, color: l.color })) } : {}),
  };
}

function thread(t: GqlThread): ReviewThread {
  const first = t.first.nodes[0];
  const hunk = t.subjectType === "LINE" ? (first?.diffHunk ?? "") : "";
  return {
    id: t.id,
    path: t.path,
    line: t.line,
    startLine: t.startLine,
    side: t.diffSide,
    startSide: t.startDiffSide,
    subjectType: t.subjectType,
    isResolved: t.isResolved,
    isOutdated: t.isOutdated,
    viewerCanReply: t.viewerCanReply,
    viewerCanResolve: t.viewerCanResolve,
    viewerCanUnresolve: t.viewerCanUnresolve,
    comments: t.comments.nodes.map((c) => ({
      id: c.id,
      author: actor(c.author),
      body: c.body,
      bodyHTML: c.bodyHTML,
      createdAt: c.createdAt,
      isPending: c.state === "PENDING",
      viewerCanDelete: c.viewerCanDelete,
      viewerCanUpdate: Boolean(c.viewerCanUpdate && c.viewerDidAuthor),
      url: c.url,
      reactions: reactionsOf(c.reactionGroups),
      viewerCanReact: c.viewerCanReact ?? false,
    })),
    excerpt: hunk
      ? threadExcerpt(hunk, t.diffSide, t.startDiffSide, t.originalLine, t.originalStartLine)
      : [],
    reviewedOid: first?.pullRequestReview?.commit?.oid ?? first?.originalCommit?.oid ?? null,
    reviewedAt: first?.pullRequestReview?.submittedAt ?? null,
  };
}

const PASSING = new Set(["SUCCESS", "NEUTRAL", "SKIPPED"]);

export function checkItem(c: GqlCheckContext): CheckItem {
  if (c.__typename === "StatusContext") {
    return { name: c.context, state: c.state, url: c.targetUrl };
  }
  let state: CheckState;
  if (c.status !== "COMPLETED" || c.conclusion === null) state = "PENDING";
  else if (PASSING.has(c.conclusion)) state = "SUCCESS";
  else if (c.conclusion === "STALE") state = null;
  else state = "FAILURE";
  return { name: c.name, state, url: c.detailsUrl };
}

function commitsOf(timeline: GqlTimelineItem[]): (PullCommit & { id: string })[] {
  return timeline.flatMap((item) => {
    if (item.__typename !== "PullRequestCommit") return [];
    const { commit } = item;
    const user = commit.author?.user;
    return [
      {
        id: item.id,
        author: user ? actor(user) : commit.author?.name ? { login: commit.author.name, avatarUrl: null } : null,
        oid: commit.oid,
        shortOid: commit.abbreviatedOid,
        headline: commit.messageHeadline,
        url: item.url,
        at: commit.committedDate,
        parentOid: commit.parents.nodes[0]?.oid ?? null,
      },
    ];
  });
}

function reviewerDisplayName(who: GqlRequestedReviewer | null): string | null {
  if (!who) return null;
  if (who.__typename === "Team") return who.name ?? who.slug ?? null;
  return who.login ?? null;
}

function activity(
  p: GqlPull,
  timeline: GqlTimelineItem[],
  handled: Set<string>,
  threads: ReviewThread[],
): ActivityEntry[] {
  const isAutomated = (id: string, author: GqlAuthor | null) => handled.has(id) || author?.__typename === "Bot";
  const inlineById = new Map<string, InlineComment>();
  for (const t of threads) {
    const starter = t.comments[0]?.author?.login ?? "ghost";
    t.comments.forEach((comment, index) => {
      const replyTo = index > 0 && starter !== comment.author?.login ? starter : null;
      inlineById.set(comment.id, {
        threadId: t.id,
        path: t.path,
        line: t.line,
        replyTo,
        comment,
        isResolved: t.isResolved,
        isOutdated: t.isOutdated,
      });
    });
  }
  const firstDraftEvent = timeline.find(
    (item) => item.__typename === "ReadyForReviewEvent" || item.__typename === "ConvertToDraftEvent",
  );
  const openedAsDraft =
    firstDraftEvent?.__typename === "ReadyForReviewEvent"
      ? true
      : firstDraftEvent?.__typename === "ConvertToDraftEvent"
        ? false
        : p.isDraft;

  const entries: ActivityEntry[] = [
    {
      id: `opened:${p.id}`,
      author: actor(p.author),
      at: p.createdAt,
      kind: { type: "opened", draft: openedAsDraft },
      bodyHTML: "",
      automated: false,
      hiddenReason: null,
    },
    ...p.comments.nodes.map((c): ActivityEntry => ({
      id: c.id,
      author: actor(c.author),
      at: c.createdAt,
      kind: { type: "comment" },
      body: c.body,
      bodyHTML: c.bodyHTML,
      automated: isAutomated(c.id, c.author),
      hiddenReason: hiddenReason(c.isMinimized, c.minimizedReason),
      reactions: reactionsOf(c.reactionGroups),
      viewerCanReact: c.viewerCanReact ?? false,
      viewerCanUpdate: Boolean(c.viewerCanUpdate && c.viewerDidAuthor),
      viewerCanDelete: c.viewerCanDelete ?? false,
    })),
  ];
  for (const r of p.reviews.nodes) {
    const inlineComments = r.comments.totalCount;
    if (!r.submittedAt || (r.state === "COMMENTED" && !r.bodyHTML && inlineComments === 0)) continue;
    entries.push({
      id: r.id,
      author: actor(r.author),
      at: r.submittedAt,
      kind: {
        type: "review",
        state: r.state,
        inlineComments,
        inline: r.comments.nodes.flatMap((c) => inlineById.get(c.id) ?? []),
      },
      body: r.body,
      bodyHTML: r.bodyHTML,
      automated: isAutomated(r.id, r.author),
      hiddenReason: hiddenReason(r.isMinimized, r.minimizedReason),
      reactions: reactionsOf(r.reactionGroups),
      viewerCanReact: r.viewerCanReact ?? false,
      viewerCanUpdate: Boolean(r.viewerCanUpdate && r.viewerDidAuthor),
    });
  }
  const mergedTimestamps = timeline
    .filter((item): item is Extract<GqlTimelineItem, { __typename: "MergedEvent" }> => item.__typename === "MergedEvent")
    .map((item) => Date.parse(item.createdAt));

  const commits: TimelineCommit[] = commitsOf(timeline);
  const pushEvent = (
    id: string,
    who: GqlActor | null,
    at: string,
    kind: ActivityEntry["kind"],
    bodyHTML = "",
  ) => {
    entries.push({ id, author: actor(who), at, kind, bodyHTML, automated: false, hiddenReason: null });
  };

  for (const item of timeline) {
    switch (item.__typename) {
      case "PullRequestCommit":
        break;
      case "HeadRefForcePushedEvent":
        pushEvent(item.id, item.actor, item.createdAt, {
          type: "force-push",
          before: item.beforeCommit?.abbreviatedOid ?? null,
          after: item.afterCommit?.abbreviatedOid ?? null,
        });
        break;
      case "ReadyForReviewEvent":
        pushEvent(item.id, item.actor, item.createdAt, { type: "ready-for-review" });
        break;
      case "ConvertToDraftEvent":
        pushEvent(item.id, item.actor, item.createdAt, { type: "converted-to-draft" });
        break;
      case "ReviewRequestedEvent": {
        const reviewer = reviewerDisplayName(item.requestedReviewer);
        if (reviewer) pushEvent(item.id, item.actor, item.createdAt, { type: "review-requested", reviewer });
        break;
      }
      case "ReviewRequestRemovedEvent": {
        const reviewer = reviewerDisplayName(item.requestedReviewer);
        if (reviewer) pushEvent(item.id, item.actor, item.createdAt, { type: "review-request-removed", reviewer });
        break;
      }
      case "ReviewDismissedEvent":
        pushEvent(
          item.id,
          item.actor,
          item.createdAt,
          { type: "review-dismissed", reviewAuthor: item.review?.author?.login ?? null },
          item.dismissalMessageHTML ?? "",
        );
        break;
      case "MergedEvent":
        pushEvent(item.id, item.actor, item.createdAt, {
          type: "merged",
          commit: item.mergeCommit?.abbreviatedOid ?? null,
          target: item.mergeRefName ?? null,
        });
        break;
      case "ClosedEvent": {
        const closedMs = Date.parse(item.createdAt);
        // GitHub emits ClosedEvent alongside MergedEvent when merging; skip the duplicate.
        if (mergedTimestamps.some((ms) => Math.abs(ms - closedMs) <= 2000)) break;
        pushEvent(item.id, item.actor, item.createdAt, { type: "closed" });
        break;
      }
      case "ReopenedEvent":
        pushEvent(item.id, item.actor, item.createdAt, { type: "reopened" });
        break;
      case "RenamedTitleEvent":
        pushEvent(item.id, item.actor, item.createdAt, {
          type: "renamed",
          from: item.previousTitle,
          to: item.currentTitle,
        });
        break;
      case "BaseRefChangedEvent":
        pushEvent(item.id, item.actor, item.createdAt, {
          type: "base-ref-changed",
          from: item.previousRefName,
          to: item.currentRefName,
        });
        break;
      case "HeadRefDeletedEvent":
        pushEvent(item.id, item.actor, item.createdAt, { type: "head-ref-deleted", branch: item.headRefName });
        break;
      case "HeadRefRestoredEvent":
        pushEvent(item.id, item.actor, item.createdAt, { type: "head-ref-restored" });
        break;
      case "AutoMergeEnabledEvent":
        pushEvent(item.id, item.actor, item.createdAt, { type: "auto-merge", enabled: true });
        break;
      case "AutoMergeDisabledEvent":
        pushEvent(item.id, item.actor, item.createdAt, { type: "auto-merge", enabled: false });
        break;
      case "AddedToMergeQueueEvent":
        pushEvent(item.id, item.actor, item.createdAt, { type: "merge-queue", added: true });
        break;
      case "RemovedFromMergeQueueEvent":
        pushEvent(item.id, item.actor, item.createdAt, { type: "merge-queue", added: false });
        break;
      case "CrossReferencedEvent":
        if (item.source?.number !== undefined && item.source.title) {
          pushEvent(item.id, item.actor, item.createdAt, {
            type: "cross-referenced",
            number: item.source.number,
            title: item.source.title,
            repo: item.isCrossRepository ? (item.source.repository?.nameWithOwner ?? null) : null,
            url: item.source.url ?? null,
          });
        }
        break;
      case "LabeledEvent":
        if (item.label) {
          pushEvent(item.id, item.actor, item.createdAt, {
            type: "labeled",
            name: item.label.name,
            color: item.label.color,
            added: true,
          });
        }
        break;
      case "UnlabeledEvent":
        if (item.label) {
          pushEvent(item.id, item.actor, item.createdAt, {
            type: "labeled",
            name: item.label.name,
            color: item.label.color,
            added: false,
          });
        }
        break;
      case "AssignedEvent":
        if (item.assignee?.login) {
          pushEvent(item.id, item.actor, item.createdAt, {
            type: "assigned",
            assignee: item.assignee.login,
            added: true,
          });
        }
        break;
      case "UnassignedEvent":
        if (item.assignee?.login) {
          pushEvent(item.id, item.actor, item.createdAt, {
            type: "assigned",
            assignee: item.assignee.login,
            added: false,
          });
        }
        break;
    }
  }
  return buildActivity(withoutStatusReports(entries, handled), commits);
}

function reviewers(p: GqlPull): ReviewerState[] {
  const byLogin = new Map<string, ReviewerState>();
  for (const r of p.latestReviews?.nodes ?? []) {
    if (r.author && !isSummarizedBot(r.author.login)) {
      byLogin.set(r.author.login, {
        reviewer: { login: r.author.login, avatarUrl: r.author.avatarUrl },
        state: r.state,
        reviewedOid: r.commit?.oid ?? null,
        isBot: r.author.__typename === "Bot",
      });
    }
  }
  // A pending request wins over an earlier review: the author is waiting on a re-review.
  for (const r of p.reviewRequests?.nodes ?? []) {
    const who = r.requestedReviewer;
    if (!who) continue;
    if (who.__typename === "Team") {
      byLogin.set(`team:${who.slug || who.name}`, {
        reviewer: { login: who.name, avatarUrl: who.avatarUrl },
        state: null,
        teamSlug: who.slug,
      });
    } else {
      byLogin.set(who.login, {
        reviewer: { login: who.login, avatarUrl: who.avatarUrl },
        state: null,
        isBot: who.__typename === "Bot",
      });
    }
  }
  return [...byLogin.values()];
}

export async function fetchViewer(token: string): Promise<Viewer> {
  const data = await graphql<{ viewer: Viewer }>(token, VIEWER_QUERY);
  return data.viewer;
}

const INBOX_SEARCHES: Record<InboxSectionId, string> = {
  "review-requested": "is:pr is:open archived:false review-requested:@me sort:updated-desc",
  authored: "is:pr is:open archived:false author:@me sort:updated-desc",
  reviewed: "is:pr is:open archived:false reviewed-by:@me -author:@me sort:updated-desc",
};

/** What the inbox route serves: one of the inbox's searches, or `custom` for a custom section's rules. */
export type InboxSearch = InboxSectionId | "custom";

export function isInboxSearch(value: string): value is InboxSearch {
  return value === "custom" || value in INBOX_SEARCHES;
}

const SEARCH_LIMIT = 50;

async function searchPulls(token: string, query: string): Promise<{ total: number; pulls: PullSummary[] }> {
  const data = await graphql<{
    search: { issueCount: number; nodes: (GqlPullSummary | Record<string, never>)[] };
  }>(token, INBOX_SECTION_QUERY, { query });
  return {
    total: data.search.issueCount,
    // Search can return non-pull-request nodes as empty objects; drop them.
    pulls: data.search.nodes.filter((n): n is GqlPullSummary => "id" in n).map(summary),
  };
}

/** Pull requests in `repos` matching a number or a few words, to go to one. */
export async function searchGoto(
  token: string,
  text: string,
  repos: readonly string[],
  current: string | null,
): Promise<PullSummary[]> {
  const results = await Promise.all(gotoQueries(text, repos).map((query) => searchPulls(token, query)));
  return sortGotoResults(
    results.flatMap((result) => result.pulls),
    current,
    text,
  ).slice(0, SEARCH_LIMIT);
}

/** Up to 100 pull requests by node id, leaving out any GitHub cannot find. */
export async function fetchSummaries(token: string, ids: string[]): Promise<PullSummary[]> {
  if (ids.length === 0) return [];
  const data = await graphql<{ nodes: (GqlPullSummary | Record<string, never> | null)[] }>(
    token,
    PULL_SUMMARIES_QUERY,
    { ids: ids.slice(0, 100) },
    { allowMissing: true },
  );
  return data.nodes.filter((n): n is GqlPullSummary => !!n && "id" in n).map(summary);
}

export async function fetchInboxSection(
  token: string,
  search: InboxSearch,
  rules: PriorityRules = DEFAULT_PRIORITY,
): Promise<InboxSection> {
  if (search === "custom") {
    const results = await Promise.all(priorityQueries(rules).map((query) => searchPulls(token, query)));
    return { id: search, ...mergeSearches(results, SEARCH_LIMIT) };
  }
  return { id: search, ...(await searchPulls(token, INBOX_SEARCHES[search])) };
}

export async function fetchTriageList(token: string, list: TriageList): Promise<InboxSection> {
  const queries = triageQueries(list);
  if (queries.length === 0) return { id: list.id, total: 0, pulls: [] };
  const results = await Promise.all(queries.map((query) => searchPulls(token, query)));
  return { id: list.id, ...mergeTriageSearches(results, list.sort, SEARCH_LIMIT) };
}

async function fetchFilePage(token: string, ref: PullRef, page: number): Promise<RestFile[]> {
  return rest<RestFile[]>(
    token,
    `/repos/${ref.owner}/${ref.repo}/pulls/${ref.number}/files?per_page=${PAGE_SIZE}&page=${page}`,
  );
}

async function fetchRemainingViewedStates(
  token: string,
  ref: PullRef,
  first: PageInfo,
): Promise<GqlViewedFile[]> {
  const out: GqlViewedFile[] = [];
  let page = first;
  while (page.hasNextPage && page.endCursor) {
    const data = await graphql<{
      repository: { pullRequest: { files: { pageInfo: PageInfo; nodes: GqlViewedFile[] } } };
    }>(token, PULL_FILES_PAGE_QUERY, { ...ref, cursor: page.endCursor });
    const files = data.repository.pullRequest.files;
    out.push(...files.nodes);
    page = files.pageInfo;
  }
  return out;
}

async function fetchRemainingThreads(
  token: string,
  ref: PullRef,
  first: PageInfo,
): Promise<GqlThread[]> {
  const out: GqlThread[] = [];
  let page = first;
  while (page.hasNextPage && page.endCursor) {
    const data = await graphql<{
      repository: { pullRequest: { reviewThreads: { pageInfo: PageInfo; nodes: GqlThread[] } } };
    }>(token, PULL_THREADS_PAGE_QUERY, { ...ref, cursor: page.endCursor });
    const threads = data.repository.pullRequest.reviewThreads;
    out.push(...threads.nodes);
    page = threads.pageInfo;
  }
  return out;
}

async function fetchRemainingTimelineItems(
  token: string,
  ref: PullRef,
  first: PageInfo,
): Promise<GqlTimelineItem[]> {
  const out: GqlTimelineItem[] = [];
  let page = first;
  let pages = 0;
  while (page.hasNextPage && page.endCursor && pages < 5) {
    pages += 1;
    const data = await graphql<{
      repository: { pullRequest: { timelineItems: { pageInfo: PageInfo; nodes: GqlTimelineItem[] } } };
    }>(token, PULL_TIMELINE_PAGE_QUERY, { ...ref, cursor: page.endCursor });
    const items = data.repository.pullRequest.timelineItems;
    out.push(...items.nodes);
    page = items.pageInfo;
  }
  return out;
}

async function fetchCommentReactors(token: string, ids: readonly string[]): Promise<Map<string, ReactionGroup[]>> {
  const byId = new Map<string, ReactionGroup[]>();
  for (let i = 0; i < ids.length; i += 100) {
    const batch = ids.slice(i, i + 100);
    const data = await graphql<{
      nodes: ({ id?: string; reactionGroups?: GqlReactionGroup[] } | null)[];
    }>(token, COMMENT_REACTORS_QUERY, { ids: batch }, { allowMissing: true }).catch(() => null);
    for (const node of data?.nodes ?? []) {
      if (node?.id && node.reactionGroups) {
        byId.set(node.id, reactionsOf(node.reactionGroups));
      }
    }
  }
  return byId;
}

export async function fetchPull(token: string, ref: PullRef): Promise<PullDetail> {
  // The first page of files does not depend on the GraphQL result, so start both together.
  const firstFilesPage = fetchFilePage(token, ref, 1);
  // Avoid an unhandled rejection if the GraphQL query fails first.
  firstFilesPage.catch(() => {});

  const data = await graphql<{ repository: { pullRequest: GqlPull | null } | null }>(
    token,
    PULL_QUERY,
    { ...ref },
  );
  const pull = data.repository?.pullRequest;
  if (!pull) throw new GitHubError("Pull request not found", 404);

  const listed = Math.min(pull.changedFiles, MAX_FILES);
  const pageCount = Math.ceil(listed / PAGE_SIZE);
  const laterPages = Array.from({ length: Math.max(0, pageCount - 1) }, (_, i) =>
    fetchFilePage(token, ref, i + 2),
  );
  const emptyPage: PageInfo = { hasNextPage: false, endCursor: null };

  const [restPages, moreViewed, moreThreads, moreTimeline] = await Promise.all([
    Promise.all([firstFilesPage, ...laterPages]),
    fetchRemainingViewedStates(token, ref, pull.files?.pageInfo ?? emptyPage),
    fetchRemainingThreads(token, ref, pull.reviewThreads.pageInfo),
    fetchRemainingTimelineItems(token, ref, pull.timelineItems.pageInfo ?? emptyPage),
  ]);

  const viewed = new Map<string, ViewedState>();
  for (const f of [...(pull.files?.nodes ?? []), ...moreViewed]) {
    viewed.set(f.path, f.viewerViewedState);
  }

  const files: ChangedFile[] = restPages.flat().map((f) => ({
    path: f.filename,
    previousPath: f.previous_filename ?? null,
    status: f.status,
    additions: f.additions,
    deletions: f.deletions,
    patch: f.patch ?? null,
    viewed: viewed.get(f.filename) ?? "UNVIEWED",
  }));

  const contexts = pull.checkCommit.nodes[0]?.commit.statusCheckRollup?.contexts.nodes ?? [];

  const threads = [...pull.reviewThreads.nodes, ...moreThreads].map(thread);
  const reactedCommentIds = threads.flatMap((t) =>
    t.comments.filter((c) => (c.reactions?.length ?? 0) > 0).map((c) => c.id),
  );
  if (reactedCommentIds.length > 0) {
    const reactorsByComment = await fetchCommentReactors(token, reactedCommentIds);
    if (reactorsByComment.size > 0) {
      for (const t of threads) {
        for (const c of t.comments) {
          const hydrated = reactorsByComment.get(c.id);
          if (hydrated) c.reactions = hydrated;
        }
      }
    }
  }
  const timeline = [...pull.timelineItems.nodes, ...moreTimeline];
  const openCodexFindings = threads.filter(
    (t) => !t.isResolved && t.comments[0]?.author?.login === CODEX_LOGIN,
  ).length;
  const openGreptileFindings = threads.filter(
    (t) => !t.isResolved && t.comments[0]?.author?.login === GREPTILE_LOGIN,
  ).length;
  const greptileApproved = (pull.latestReviews?.nodes ?? []).some(
    (r) => r.author?.login === GREPTILE_LOGIN && r.state === "APPROVED",
  );
  const pullReactions = reactionsOf(pull.reactionGroups);
  const greptileThumbsUp = pullReactions.some(
    (r) => r.content === "THUMBS_UP" && (r.users ?? []).some((u) => u.toLowerCase() === GREPTILE_LOGIN),
  );
  const { bots, handled, previews } = summarizeBots(
    [
      ...pull.comments.nodes.map((c) => ({
        id: c.id,
        login: c.author?.login ?? "",
        avatarUrl: c.author?.avatarUrl ?? null,
        body: c.body,
        url: c.url,
        // Services edit one comment as they go, so its last edit is the news.
        at: c.updatedAt,
      })),
      ...pull.reviews.nodes.map((r) => ({
        id: r.id,
        login: r.author?.login ?? "",
        avatarUrl: r.author?.avatarUrl ?? null,
        body: r.body,
        url: r.url,
        at: r.submittedAt ?? "",
        commitOid: r.commit?.oid ?? null,
      })),
    ],
    openCodexFindings,
    { openGreptileFindings, greptileApproved, greptileThumbsUp },
  );

  const lastViewerReview = pull.reviews.nodes.findLast((r) => r.viewerDidAuthor && r.commit);

  const stack = pull.stack
    ? (() => {
        const entries = pull.stack.entries.nodes
          .flatMap((node) => {
            if (!node?.pullRequest) return [];
            const pr = node.pullRequest;
            const checkState = pr.commits?.nodes[0]?.commit.statusCheckRollup?.state ?? null;
            return [
              {
                position: node.position,
                number: pr.number,
                title: pr.title,
                state: pr.state,
                isDraft: pr.isDraft,
                reviewDecision: pr.reviewDecision ?? null,
                checkState,
                ...(pr.headRefName ? { headRefName: pr.headRefName } : {}),
                url: pr.url,
              },
            ];
          })
          .sort((a, b) => a.position - b.position);
        const position =
          pull.stackEntry?.position ?? entries.find((e) => e.number === pull.number)?.position ?? 1;
        return {
          number: pull.stack.number,
          size: Math.max(pull.stack.size, entries.length),
          position,
          baseRefName: pull.stack.baseRefName,
          entries,
        };
      })()
    : null;

  return {
    ...summary(pull),
    openThreadCount: threads.filter((t) => !t.isResolved).length,
    additions: pull.additions,
    deletions: pull.deletions,
    changedFiles: pull.changedFiles,
    bodyHTML: pull.bodyHTML,
    reactions: pullReactions,
    viewerCanReact: pull.viewerCanReact ?? false,
    baseRefName: pull.baseRefName,
    baseRefOid: pull.baseRefOid,
    headRefName: pull.headRefName,
    headRefOid: pull.headRefOid,
    headLabel:
      pull.isCrossRepository && pull.headRepositoryOwner
        ? `${pull.headRepositoryOwner.login}:${pull.headRefName}`
        : pull.headRefName,
    commitCount: pull.commits.totalCount,
    commits: commitsOf(timeline),
    viewerDidAuthor: pull.viewerDidAuthor,
    pendingReviewId: pull.pendingReviews.nodes.find((r) => r.viewerDidAuthor)?.id ?? null,
    viewerHasReviewed: !!pull.viewerLatestReview && pull.viewerLatestReview.state !== "PENDING",
    viewerLatestReview:
      pull.viewerLatestReview && pull.viewerLatestReview.state !== "PENDING" ? pull.viewerLatestReview.state : null,
    viewerReviewedOid: lastViewerReview?.commit?.oid ?? null,
    viewerReviewedAt: lastViewerReview?.submittedAt ?? null,
    files,
    filesTruncated: pull.changedFiles > files.length,
    threads,
    reviewers: reviewers(pull),
    activity: activity(pull, timeline, handled, threads),
    bots,
    checks: contexts.map(checkItem),
    previewPages: previewPages(previews, pull.body),
    ...(stack ? { stack } : {}),
  };
}

const mergeBases = new Map<string, string>();

/**
 * Finds the commit a pull request's diff is taken against: the merge base of
 * the base branch and the head. The answer for a pair of SHAs never changes,
 * so it is remembered for the life of the server process.
 */
export async function fetchMergeBase(
  token: string,
  repo: { owner: string; repo: string },
  baseSha: string,
  headSha: string,
): Promise<string> {
  const key = `${repo.owner}/${repo.repo}:${baseSha}...${headSha}`;
  const known = mergeBases.get(key);
  if (known) return known;
  const data = await rest<{ merge_base_commit: { sha: string } }>(
    token,
    `/repos/${repo.owner}/${repo.repo}/compare/${baseSha}...${headSha}?per_page=1`,
  );
  mergeBases.set(key, data.merge_base_commit.sha);
  return data.merge_base_commit.sha;
}

/** GitHub's compare lists at most this many files, all on the first page. */
const COMPARE_FILE_LIMIT = 300;

/**
 * Lists the files changed from `base` to `head`, where `base` is an ancestor
 * of `head`: the diff of the commits after `base` up to and including `head`.
 */
export async function fetchCompare(
  token: string,
  repo: { owner: string; repo: string },
  base: string,
  head: string,
): Promise<CompareResult> {
  const data = await rest<{ files?: RestFile[] }>(
    token,
    `/repos/${repo.owner}/${repo.repo}/compare/${base}...${head}?per_page=1`,
  );
  const files = (data.files ?? []).map((f) => ({
    path: f.filename,
    previousPath: f.previous_filename ?? null,
    status: f.status,
    additions: f.additions,
    deletions: f.deletions,
    patch: f.patch ?? null,
    viewed: "UNVIEWED" as const,
  }));
  return { files, truncated: files.length >= COMPARE_FILE_LIMIT };
}

/**
 * Loads a file's text at a commit. Content at a commit SHA never changes, so
 * callers may cache the result indefinitely.
 */
export async function fetchFileContent(
  token: string,
  repo: { owner: string; repo: string },
  path: string,
  sha: string,
): Promise<FileContent> {
  let res: Response;
  try {
    res = await restRaw(
      token,
      `/repos/${repo.owner}/${repo.repo}/contents/${encodePath(path)}?ref=${sha}`,
      { accept: "application/vnd.github.raw+json" },
    );
  } catch (error) {
    if (error instanceof GitHubError && error.status === 404) {
      return { text: null, reason: "missing" };
    }
    // GitHub answers 403 for blobs over its size limit.
    if (error instanceof GitHubError && error.status === 403 && /too large/i.test(error.message)) {
      return { text: null, reason: "too-large" };
    }
    throw error;
  }

  // Submodules and directories come back as JSON descriptions rather than file bytes.
  if (res.headers.get("content-type")?.includes("application/json")) {
    return { text: null, reason: "missing" };
  }

  const bytes = new Uint8Array(await res.arrayBuffer());
  if (bytes.byteLength > MAX_TEXT_BYTES) return { text: null, reason: "too-large" };
  if (isBinary(bytes)) return { text: null, reason: "binary" };
  return { text: new TextDecoder("utf-8").decode(bytes), reason: null };
}

interface BatchBlobObject {
  text?: string | null;
  byteSize?: number | null;
  isBinary?: boolean | null;
}

/**
 * Loads multiple files' text at a commit in a single GraphQL request per chunk, avoiding
 * one-by-one REST round-trips when warming a pull request's files.
 */
export async function fetchFileContents(
  token: string,
  repo: { owner: string; repo: string },
  paths: readonly string[],
  sha: string,
): Promise<Record<string, FileContent>> {
  const results: Record<string, FileContent> = {};
  const chunkSize = 15;
  for (let start = 0; start < paths.length; start += chunkSize) {
    const chunk = paths.slice(start, start + chunkSize);
    const varDecls = ["$owner: String!", "$repo: String!"];
    const fields: string[] = [];
    const variables: Record<string, string> = { owner: repo.owner, repo: repo.repo };
    chunk.forEach((filePath, index) => {
      varDecls.push(`$e${index}: String!`);
      fields.push(`f${index}: object(expression: $e${index}) { ... on Blob { text byteSize isBinary } }`);
      variables[`e${index}`] = `${sha}:${filePath}`;
    });
    const query = `query BatchBlobs(${varDecls.join(", ")}) {
      repository(owner: $owner, name: $repo) {
        ${fields.join("\n        ")}
      }
    }`;
    const data = await graphql<{ repository: Record<string, BatchBlobObject | null> | null }>(
      token,
      query,
      variables,
    );
    const blobs = data.repository;
    if (!blobs) continue;
    chunk.forEach((filePath, index) => {
      const alias = `f${index}`;
      if (!(alias in blobs)) return;
      const blob = blobs[alias];
      if (blob === null) {
        results[filePath] = { text: null, reason: "missing" };
      } else if (blob.isBinary) {
        results[filePath] = { text: null, reason: "binary" };
      } else if (typeof blob.byteSize === "number" && blob.byteSize > MAX_TEXT_BYTES) {
        results[filePath] = { text: null, reason: "too-large" };
      } else if (typeof blob.text === "string") {
        results[filePath] = { text: blob.text, reason: null };
      } else if (blob.byteSize === 0) {
        results[filePath] = { text: "", reason: null };
      }
    });
  }
  return results;
}

const DIRECTORY_ENTRIES_QUERY = `
  query DirectoryEntries($owner: String!, $repo: String!, $expr: String!) {
    repository(owner: $owner, name: $repo) {
      object(expression: $expr) {
        ... on Tree {
          entries {
            name
            type
          }
        }
      }
    }
  }
`;

/** Lists direct files and subdirectories inside `dirPath` at commit `sha`. */
export async function fetchDirectoryEntries(
  token: string,
  ref: PullRef,
  dirPath: string,
  sha: string,
): Promise<DirectoryEntry[]> {
  const normalized = dirPath.replace(/^\/+|\/+$/g, "");
  const data = await graphql<{
    repository: {
      object: { entries?: Array<{ name: string; type: string }> } | null;
    } | null;
  }>(
    token,
    DIRECTORY_ENTRIES_QUERY,
    { owner: ref.owner, repo: ref.repo, expr: `${sha}:${normalized}` },
    { allowMissing: true },
  );
  const prefix = normalized ? `${normalized}/` : "";
  const entries: DirectoryEntry[] = [];
  for (const entry of data.repository?.object?.entries ?? []) {
    if (entry.type === "tree") {
      entries.push({ name: entry.name, path: `${prefix}${entry.name}`, kind: "dir" });
    } else if (entry.type === "blob") {
      entries.push({ name: entry.name, path: `${prefix}${entry.name}`, kind: "file" });
    }
  }
  return entries;
}

/** Git's own heuristic: a NUL byte in the first 8000 bytes means binary. */
export function isBinary(bytes: Uint8Array): boolean {
  const limit = Math.min(bytes.byteLength, 8000);
  for (let i = 0; i < limit; i++) {
    if (bytes[i] === 0) return true;
  }
  return false;
}
