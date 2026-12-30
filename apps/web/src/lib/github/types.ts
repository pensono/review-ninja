/**
 * Wire types shared by the route handlers and the client. Everything here is
 * plain JSON: no classes, no Dates.
 */

export interface Actor {
  login: string;
  avatarUrl: string;
  isBot?: boolean;
}

/**
 * The login GitHub's search API (`author:`) expects. GraphQL strips `[bot]` from `Bot` logins,
 * while `author:` requires the `[bot]` suffix to match PRs opened by a GitHub App.
 */
export function actorSearchLogin(actor: Pick<Actor, "login" | "isBot">): string {
  if (actor.isBot && !actor.login.toLowerCase().endsWith("[bot]")) {
    return `${actor.login}[bot]`;
  }
  return actor.login;
}

export interface Viewer extends Actor {
  name: string | null;
}

export type PullState = "OPEN" | "CLOSED" | "MERGED";
export type ReviewDecision = "APPROVED" | "CHANGES_REQUESTED" | "REVIEW_REQUIRED" | null;
export type CheckState = "SUCCESS" | "FAILURE" | "ERROR" | "PENDING" | "EXPECTED" | null;

export interface PullRef {
  owner: string;
  repo: string;
  number: number;
}

export interface PullLabel {
  name: string;
  /** Six-digit hex color from GitHub without `#` (e.g. `"d73a4a"`). */
  color: string | null;
}

export interface PullSummary extends PullRef {
  id: string;
  title: string;
  url: string;
  state: PullState;
  isDraft: boolean;
  author: Actor | null;
  createdAt: string;
  updatedAt: string;
  reviewDecision: ReviewDecision;
  checkState: CheckState;
  /** Whether the viewer may close, reopen, or change whether it is a draft. */
  viewerCanUpdate: boolean;
  /** The head branch name; omitted in summaries kept from before it was fetched. */
  headRefName?: string;
  /** Unresolved review threads on the pull request; omitted in summaries kept from before it was fetched. */
  openThreadCount?: number;
  /** Labels on the pull request; omitted in summaries kept from before they were fetched. */
  labels?: PullLabel[];
}

/** The inbox's own searches; custom sections are searched by their rules instead. */
export type InboxSectionId = "review-requested" | "authored" | "reviewed";

export interface InboxSection {
  /** An `InboxSectionId`, or a custom section's id. */
  id: string;
  /** How many pull requests match; `pulls` holds only the most recently updated. */
  total: number;
  pulls: PullSummary[];
}

/** The inbox's own sections, in their default order. */
export const INBOX_SECTIONS: readonly { id: InboxSectionId; title: string }[] = [
  { id: "review-requested", title: "Needs your review" },
  { id: "authored", title: "Your pull requests" },
  { id: "reviewed", title: "Reviewed by you" },
];

export type FileStatus =
  | "added"
  | "removed"
  | "modified"
  | "renamed"
  | "copied"
  | "changed"
  | "unchanged";

export type ViewedState = "VIEWED" | "UNVIEWED" | "DISMISSED";

export interface ChangedFile {
  path: string;
  /** Set for renames and copies. */
  previousPath: string | null;
  status: FileStatus;
  additions: number;
  deletions: number;
  /**
   * GitHub's unified diff for the file. Null when GitHub omits it: binary
   * files, pure renames, and diffs too large to inline.
   */
  patch: string | null;
  viewed: ViewedState;
}

export type DiffSide = "LEFT" | "RIGHT";

export const REACTION_CONTENTS = [
  "THUMBS_UP",
  "THUMBS_DOWN",
  "LAUGH",
  "HOORAY",
  "CONFUSED",
  "HEART",
  "ROCKET",
  "EYES",
] as const;

export type ReactionContent = (typeof REACTION_CONTENTS)[number];

export const REACTION_META: Record<ReactionContent, { emoji: string; label: string }> = {
  THUMBS_UP: { emoji: "👍", label: "Thumbs up" },
  THUMBS_DOWN: { emoji: "👎", label: "Thumbs down" },
  LAUGH: { emoji: "😄", label: "Laugh" },
  HOORAY: { emoji: "🎉", label: "Hooray" },
  CONFUSED: { emoji: "😕", label: "Confused" },
  HEART: { emoji: "❤️", label: "Heart" },
  ROCKET: { emoji: "🚀", label: "Rocket" },
  EYES: { emoji: "👀", label: "Eyes" },
};

export interface ReactionGroup {
  content: ReactionContent;
  count: number;
  viewerHasReacted: boolean;
  /** Logins of people who reacted (up to the first 10 returned by GitHub). */
  users?: string[];
}

/**
 * Human-readable summary of who reacted (e.g. `"alice and bob"` or `"alice, bob, and 3 more"`),
 * falling back to `"{Label} ({count})"` when reactor logins are unavailable.
 */
export function formatReactionTooltip(group: ReactionGroup): string {
  const users = group.users ?? [];
  if (users.length === 0) {
    return `${REACTION_META[group.content].label} (${group.count})`;
  }
  const remaining = Math.max(0, group.count - users.length);
  if (remaining > 0) {
    return `${users.join(", ")}, and ${remaining} more`;
  }
  if (users.length === 1) return users[0];
  if (users.length === 2) return `${users[0]} and ${users[1]}`;
  return `${users.slice(0, -1).join(", ")}, and ${users[users.length - 1]}`;
}

export type CommentKind = "review-comment" | "issue-comment" | "review";

export interface ReviewComment {
  id: string;
  author: Actor | null;
  /** Raw Markdown source, when available for editing. */
  body?: string;
  bodyHTML: string;
  createdAt: string;
  /** True while the comment belongs to the viewer's unsubmitted review. */
  isPending: boolean;
  viewerCanDelete: boolean;
  viewerCanUpdate?: boolean;
  url: string;
  /** True while the comment is shown optimistically before GitHub confirms it. */
  isSending?: boolean;
  reactions?: ReactionGroup[];
  viewerCanReact?: boolean;
}

export interface ReviewThread {
  id: string;
  path: string;
  /** Null when the thread is outdated or attached to the whole file. */
  line: number | null;
  startLine: number | null;
  side: DiffSide;
  startSide: DiffSide | null;
  subjectType: "LINE" | "FILE";
  isResolved: boolean;
  isOutdated: boolean;
  viewerCanReply: boolean;
  viewerCanResolve: boolean;
  viewerCanUnresolve: boolean;
  comments: ReviewComment[];
  /** The code it was left on. Empty for a whole file; absent from pull requests kept by older versions. */
  excerpt?: ExcerptLine[];
  /** The commit the review it was started in was of, and when that review was submitted (null while pending). */
  reviewedOid?: string | null;
  reviewedAt?: string | null;
}

export interface ExcerptLine {
  kind: "add" | "del" | "context";
  /** On the base for a removed line, on the head for an added one, and on the thread's side otherwise. */
  number: number | null;
  text: string;
  /** Whether the thread is about this line, or only shows it as context. */
  commented: boolean;
}

export type ReviewState = "APPROVED" | "CHANGES_REQUESTED" | "COMMENTED" | "DISMISSED" | "PENDING";

/** Who did something; commit authors without a GitHub account have no avatar. */
export interface ActivityAuthor {
  login: string;
  avatarUrl: string | null;
}

export interface PushedCommit {
  oid: string;
  shortOid: string;
  headline: string;
  url: string;
  at: string;
}

/** A review's comment on the code, with where it was left. */
export interface InlineComment {
  threadId: string;
  path: string;
  line: number | null;
  /** Who started the thread, when the comment is a reply to someone else. */
  replyTo: string | null;
  comment: ReviewComment;
  isResolved: boolean;
  isOutdated: boolean;
}

/** One of the pull request's commits; `PullDetail.commits` lists them oldest first. */
export interface PullCommit extends PushedCommit {
  author: ActivityAuthor | null;
  /** The commit it was made on, where the diff of a run of commits starting with it begins. */
  parentOid: string | null;
}

/** The files changed between two commits. */
export interface CompareResult {
  files: ChangedFile[];
  /** True when GitHub stopped listing files at its limit of 300. */
  truncated: boolean;
}

export type ActivityKind =
  | { type: "opened"; draft: boolean }
  | { type: "comment" }
  /** `inlineComments` counts them all; `inline` has those in threads that were loaded. */
  | { type: "review"; state: ReviewState; inlineComments: number; inline: InlineComment[] }
  | { type: "push"; commits: PushedCommit[] }
  | { type: "force-push"; before: string | null; after: string | null }
  | { type: "ready-for-review" }
  | { type: "converted-to-draft" }
  | { type: "review-requested"; reviewer: string }
  | { type: "review-request-removed"; reviewer: string }
  | { type: "review-dismissed"; reviewAuthor: string | null }
  | { type: "merged"; commit: string | null; target: string | null }
  | { type: "closed" }
  | { type: "reopened" }
  | { type: "renamed"; from: string; to: string }
  | { type: "base-ref-changed"; from: string; to: string }
  | { type: "head-ref-deleted"; branch: string }
  | { type: "head-ref-restored" }
  | { type: "auto-merge"; enabled: boolean }
  | { type: "merge-queue"; added: boolean }
  | { type: "cross-referenced"; number: number; title: string; repo: string | null; url: string | null }
  | { type: "labeled"; name: string; color: string | null; added: boolean }
  | { type: "assigned"; assignee: string; added: boolean };

/** One item of the pull request's history: a comment, a review, a push, or a lifecycle event. */
export interface ActivityEntry {
  id: string;
  author: ActivityAuthor | null;
  at: string;
  kind: ActivityKind;
  /** Raw Markdown source, when available for editing. */
  body?: string;
  /** Empty for pushes, and for reviews that only left inline comments. */
  bodyHTML: string;
  /** Posted by an app rather than a person. */
  automated: boolean;
  /** Why the post is hidden on GitHub, such as "outdated"; null when it isn't. */
  hiddenReason: string | null;
  /** True while the entry is shown optimistically before GitHub confirms it. */
  isSending?: boolean;
  reactions?: ReactionGroup[];
  viewerCanReact?: boolean;
  viewerCanUpdate?: boolean;
  viewerCanDelete?: boolean;
}

export interface CheckItem {
  name: string;
  state: CheckState;
  url: string | null;
}

export type BotStatus = "success" | "failure" | "warning" | "pending" | "neutral";

/** The gist of an automated service's comments: a deploy, a preview database, a code review. */
export interface BotLink {
  label: string;
  url: string;
  /** When what the link points to last changed, if the service says. */
  at?: string;
}

/** One project reported by a deploy bot (such as Vercel), with its deployment and logs links. */
export interface BotProject {
  name: string;
  status: BotStatus;
  deploymentUrl?: string;
  logsUrl?: string;
  /** When this project's deployment last changed, if reported. */
  at?: string;
}

/** A deployment of the pull request's head that can be browsed. */
export interface Preview {
  /** The project deployed, e.g. "web". */
  name: string;
  url: string;
  /** Normalized Vercel deployment ID (`dpl_...`), when available from the bot's inspector URL. */
  deploymentId?: string;
  /** ISO timestamp of this deployment, when reported by the deploy bot. */
  deployedAt?: string;
  /** Whether this deployment is ready (vs still building or failed). */
  deploymentReady?: boolean;
  /** Vercel deployment dashboard URL, when available. */
  inspectorUrl?: string;
}

/** A page to open in the Preview tab: a deployment, or a page of one the description links to. */
export interface PreviewPage {
  label: string;
  url: string;
  deploymentId?: string;
  deployedAt?: string;
  deploymentReady?: boolean;
  inspectorUrl?: string;
}

export interface BotSummary {
  /** The comment or review the summary was read from. */
  id: string;
  name: string;
  avatarUrl: string | null;
  status: BotStatus;
  /** One line, e.g. "regbase-research ready · 3 skipped". */
  text: string;
  links: BotLink[];
  /** Per-project deployment and logs links for deploy bots such as Vercel. */
  projects?: BotProject[];
  /** The full comment on GitHub. */
  url: string | null;
  at: string;
  /** Commit SHAs covered by the bot's active review state (may be abbreviated, e.g. 7-char SHAs). */
  reviewedOids?: string[];
}

export interface ReviewerState {
  reviewer: Actor | { login: string; avatarUrl: string | null };
  /** Null while a review has been requested but not given. */
  state: ReviewState | null;
  /** Set when the reviewer is a team, holding the slug GitHub expects in review-request endpoints. */
  teamSlug?: string | null;
  /** Commit SHA the reviewer's latest review was submitted on, when available. */
  reviewedOid?: string | null;
  /** True when the reviewer is a GitHub App/bot account (`__typename === "Bot"`). */
  isBot?: boolean;
}

export type ReviewerCandidateGroup = "org" | "participant" | "github";

/** Someone who can be requested to review a pull request. */
export interface ReviewerCandidate {
  /** User login, or team slug when `isTeam` is true. */
  login: string;
  name: string | null;
  avatarUrl: string | null;
  isTeam?: boolean;
  /** True when GitHub suggests this reviewer specifically for this pull request. */
  suggested?: boolean;
  group: ReviewerCandidateGroup;
}

/** One pull request inside a native GitHub pull request stack. */
export interface PullStackEntry {
  /** 1-based position in the stack, where `1` is closest to `PullStack.baseRefName`. */
  position: number;
  number: number;
  title: string;
  state: PullState;
  isDraft: boolean;
  reviewDecision: ReviewDecision;
  checkState: CheckState;
  headRefName?: string;
  url: string;
}

/** A native GitHub stack of dependent pull requests that merge together into `baseRefName`. */
export interface PullStack {
  /** Repository-scoped stack number shown by GitHub. */
  number: number;
  /** Total number of pull requests in the stack. */
  size: number;
  /** 1-based position of the currently viewed pull request within the stack. */
  position: number;
  /** Branch that the entire stack ultimately targets (e.g. `main`). */
  baseRefName: string;
  /** Entries ordered bottom-to-top (`position` ascending, starting at `1`). */
  entries: PullStackEntry[];
}

export interface PullDetail extends PullSummary {
  additions: number;
  deletions: number;
  changedFiles: number;
  bodyHTML: string;
  reactions?: ReactionGroup[];
  viewerCanReact?: boolean;
  baseRefName: string;
  /** Tip of the base branch. The diff is against its merge base with the head. */
  baseRefOid: string;
  headRefName: string;
  headRefOid: string;
  /** `owner:branch` label for cross-repository pull requests. */
  headLabel: string;
  commitCount: number;
  /** Oldest first; only the latest 100 when there are more. */
  commits: PullCommit[];
  viewerDidAuthor: boolean;
  /** Node id of the viewer's unsubmitted review, if one exists. */
  pendingReviewId: string | null;
  /** Whether the viewer has submitted a review before, which a new one would update. */
  viewerHasReviewed: boolean;
  /** The verdict of the viewer's latest submitted review. */
  viewerLatestReview: ReviewState | null;
  /** The head commit when the viewer last submitted a review. Absent from pull requests kept by older versions. */
  viewerReviewedOid?: string | null;
  /** ISO timestamp when the viewer submitted that review. */
  viewerReviewedAt?: string | null;
  files: ChangedFile[];
  /** True when the pull request has more files than GitHub will list. */
  filesTruncated: boolean;
  threads: ReviewThread[];
  reviewers: ReviewerState[];
  /**
   * Oldest first, with the review threads' comments under the reviews that left them. Status reports are
   * summarized in `bots` instead; other automated posts are listed.
   */
  activity: ActivityEntry[];
  bots: BotSummary[];
  checks: CheckItem[];
  /** Empty when nothing is deployed, which hides the Preview tab. */
  previewPages: PreviewPage[];
  /** Native GitHub pull request stack membership, when this pull request belongs to a stack. */
  stack?: PullStack | null;
  /** True when hydrated synchronously from a synced `PullSummary` before full detail arrives from storage or GitHub. */
  isPartial?: boolean;
}

export interface FileContent {
  /** Null when the file is binary, too large, or absent at this commit. */
  text: string | null;
  reason: "binary" | "too-large" | "missing" | null;
}

export type ReviewEvent = "APPROVE" | "REQUEST_CHANGES" | "COMMENT";

/**
 * Whether GitHub would merge the pull request now, as its `mergeStateStatus` puts it. BLOCKED means something
 * required is missing, BEHIND that the branch must be brought up to date, DIRTY that it has conflicts,
 * HAS_HOOKS and UNSTABLE that it can merge with hooks to pass or optional checks failing.
 */
export type MergeStatus = "CLEAN" | "BLOCKED" | "BEHIND" | "DIRTY" | "DRAFT" | "HAS_HOOKS" | "UNKNOWN" | "UNSTABLE";

export type MergeMethod = "MERGE" | "SQUASH" | "REBASE";

/** A pull request set to merge on its own once the base branch's requirements are met. */
export interface AutoMerge {
  method: MergeMethod;
  enabledBy: string | null;
}

/** How the viewer may merge a pull request, looked up when they set out to. */
export interface MergeOptions {
  /** The methods both the repository and the base branch's rules allow, in GitHub's order. */
  methods: MergeMethod[];
  /** GitHub's choice for the viewer, which is the method they used last. */
  preferred: MergeMethod | null;
  status: MergeStatus | null;
  /** Whether the viewer may merge past the base branch's protections and rules. */
  canBypass: boolean;
  /** Set while auto-merge is turned on for this pull request. */
  autoMerge: AutoMerge | null;
  /** Whether the repository and GitHub allow the viewer to turn auto-merge on. */
  canEnableAutoMerge: boolean;
  /** Whether the viewer may turn auto-merge off. */
  canDisableAutoMerge: boolean;
  /** Whether this pull request belongs to a native GitHub stack (requiring async merge / stack auto-merge). */
  isStacked?: boolean;
  /** Whether the target branch (or stack target branch) has a `MERGE_QUEUE` rule. */
  usesMergeQueue?: boolean;
}

/** Mutations accepted by `POST /api/pulls/:owner/:repo/:number/actions`. */
export type PullAction =
  | {
      type: "add-thread";
      path: string;
      body: string;
      /** Omit `line` for a comment on the whole file. */
      line?: number;
      side?: DiffSide;
      startLine?: number;
      startSide?: DiffSide;
      /** Publish immediately instead of adding to the pending review. */
      publish: boolean;
    }
  | { type: "reply"; threadId: string; body: string; publish: boolean }
  /** A comment on the whole pull request, outside any review. */
  | { type: "comment"; body: string }
  | { type: "update-comment"; commentId: string; kind: CommentKind; body: string }
  /** Refused by GitHub if the head has moved on from `headOid`, which the viewer has not seen. */
  | {
      type: "merge";
      method: MergeMethod;
      headOid: string;
      bypass?: boolean;
      isStacked?: boolean;
      useMergeQueue?: boolean;
    }
  /** Turns auto-merge on; refused by GitHub if the head has moved on from `headOid`. */
  | { type: "enable-auto-merge"; method: MergeMethod; headOid: string; isStacked?: boolean }
  | { type: "disable-auto-merge"; isStacked?: boolean }
  | { type: "closed"; closed: boolean }
  | { type: "draft"; draft: boolean }
  | { type: "rename"; title: string }
  | { type: "delete-comment"; commentId: string; kind?: CommentKind }
  | { type: "resolve"; threadId: string; resolved: boolean }
  | { type: "viewed"; path: string; viewed: boolean }
  | { type: "react"; subjectId: string; content: ReactionContent; reacted: boolean }
  | { type: "submit-review"; event: ReviewEvent; body: string }
  | { type: "discard-review" }
  | { type: "request-reviewer"; login: string; isTeam?: boolean }
  | { type: "remove-reviewer"; login: string; isTeam?: boolean };

/**
 * GitHub's tags for a pull request, the check runs on its head and the statuses of its head. One that differs from
 * last time means something changed; null for one not asked after yet.
 */
export interface PullTags {
  pull: string | null;
  checks: string | null;
  status: string | null;
}

/** Closing or reopening a pull request, or changing whether it is a draft. */
export type PullStateAction = Extract<PullAction, { type: "closed" | "draft" }>;

export interface ApiError {
  error: string;
  status: number;
}
