import { ASYNC_MERGE_API_VERSION, GitHubError, graphql, rest, restRaw } from "./client";
import {
  ADD_COMMENT,
  ADD_REACTION,
  ADD_REPLY,
  ADD_THREAD,
  ASSIGNABLE_USERS_PAGE_QUERY,
  CLOSE_PULL,
  CONVERT_TO_DRAFT,
  CREATE_REVIEW,
  DELETE_COMMENT,
  DELETE_ISSUE_COMMENT,
  DELETE_REVIEW,
  DISABLE_AUTO_MERGE,
  ENABLE_AUTO_MERGE,
  MARK_READY,
  MARK_VIEWED,
  MENTIONABLE_USERS_PAGE_QUERY,
  MERGE_PULL,
  ORG_MEMBERS_PAGE_QUERY,
  REMOVE_REACTION,
  REOPEN_PULL,
  REPO_ORG_TEAMS_QUERY,
  RESOLVE_THREAD,
  REVIEW_CONTEXT_QUERY,
  REVIEWER_CANDIDATES_QUERY,
  SEARCH_GITHUB_USERS_QUERY,
  SUBMIT_REVIEW,
  UNMARK_VIEWED,
  UNRESOLVE_THREAD,
  UPDATE_ISSUE_COMMENT,
  UPDATE_PULL_TITLE,
  UPDATE_REVIEW,
  UPDATE_REVIEW_COMMENT,
} from "./queries";
import { MERGE_METHODS } from "./merge";
import {
  REACTION_CONTENTS,
  type CommentKind,
  type MergeMethod,
  type PullAction,
  type PullRef,
  type ReactionContent,
  type ReviewerCandidate,
} from "./types";

const SHA = /^[0-9a-f]{40}$/;

interface ReviewContext {
  pullId: string;
  pendingReviewId: string | null;
}

/**
 * Reads the pull request's node id and the viewer's unsubmitted review. This is
 * looked up at action time rather than trusted from the client, whose copy can
 * be stale if a review was started elsewhere.
 */
async function reviewContext(token: string, ref: PullRef): Promise<ReviewContext> {
  const data = await graphql<{
    repository: {
      pullRequest: {
        id: string;
        pendingReviews: { nodes: { id: string; viewerDidAuthor: boolean }[] };
      } | null;
    } | null;
  }>(token, REVIEW_CONTEXT_QUERY, { ...ref });
  const pull = data.repository?.pullRequest;
  if (!pull) throw new GitHubError("Pull request not found", 404);
  return {
    pullId: pull.id,
    pendingReviewId: pull.pendingReviews.nodes.find((r) => r.viewerDidAuthor)?.id ?? null,
  };
}

async function createPendingReview(token: string, pullId: string): Promise<string> {
  const data = await graphql<{ addPullRequestReview: { pullRequestReview: { id: string } } }>(
    token,
    CREATE_REVIEW,
    { input: { pullRequestId: pullId } },
  );
  return data.addPullRequestReview.pullRequestReview.id;
}

async function submitReview(token: string, reviewId: string, event: string, body?: string) {
  await graphql(token, SUBMIT_REVIEW, {
    input: { pullRequestReviewId: reviewId, event, ...(body ? { body } : {}) },
  });
}

/**
 * Runs `add` against a review. When the review had to be created for this
 * call and `add` fails, the empty review is removed so it does not linger as
 * a pending review the user never asked for.
 */
async function withReview(
  token: string,
  ctx: ReviewContext,
  add: (reviewId: string) => Promise<void>,
): Promise<{ reviewId: string; created: boolean }> {
  if (ctx.pendingReviewId) {
    await add(ctx.pendingReviewId);
    return { reviewId: ctx.pendingReviewId, created: false };
  }
  const reviewId = await createPendingReview(token, ctx.pullId);
  try {
    await add(reviewId);
  } catch (error) {
    await graphql(token, DELETE_REVIEW, { input: { pullRequestReviewId: reviewId } }).catch(
      () => {},
    );
    throw error;
  }
  return { reviewId, created: true };
}

const PENDING_REVIEW_CONFLICT =
  "You have a pending review on this pull request. Add the comment to it, or submit or discard the review first.";

interface AsyncMergeResponse {
  status: string;
  details?: { uuid?: string; message?: string; sha?: string };
  message?: string;
}

function isStackedMergeError(error: unknown): boolean {
  if (!(error instanceof GitHubError)) return false;
  const msg = error.message.toLowerCase();
  return msg.includes("part of a stack") || msg.includes("asynchronous merge") || msg.includes("merge-async");
}

function isStackedAutoMergeError(error: unknown): boolean {
  if (!(error instanceof GitHubError)) return false;
  const msg = error.message.toLowerCase();
  return msg.includes("stacked pull request") || msg.includes("includestack");
}

function resolveAsyncMergeState(response: AsyncMergeResponse, statusCode: number): string | null {
  switch (response.status.toLowerCase()) {
    case "merged":
    case "enqueued":
      return null;
    case "failed":
      throw new GitHubError(response.details?.message ?? response.message ?? "Merge failed.", 422);
    case "pending": {
      const uuid = response.details?.uuid;
      if (!uuid) {
        throw new GitHubError(
          response.details?.message ?? response.message ?? "Merge request did not return a tracking ID.",
          statusCode === 409 ? 409 : 502,
        );
      }
      return uuid;
    }
    default:
      throw new GitHubError(
        response.details?.message ?? response.message ?? `Unexpected merge status: ${response.status}`,
        502,
      );
  }
}

export async function mergeAsync(
  token: string,
  ref: PullRef,
  options: {
    method: MergeMethod;
    headOid: string;
    bypass?: boolean;
    useMergeQueue?: boolean;
    pollIntervalMs?: number;
    timeoutMs?: number;
  },
): Promise<void> {
  const basePath = `/repos/${encodeURIComponent(ref.owner)}/${encodeURIComponent(ref.repo)}/pulls/${ref.number}/merge-async`;
  const body: Record<string, unknown> = { sha: options.headOid };
  if (options.useMergeQueue && !options.bypass) {
    body.merge_action = "merge_queue";
  } else {
    body.merge_method = options.method.toLowerCase();
    if (options.bypass) {
      body.merge_action = "direct_merge";
      body.bypass_rules = true;
    }
  }

  const initialRes = await restRaw(token, basePath, {
    method: "PUT",
    body,
    apiVersion: ASYNC_MERGE_API_VERSION,
    allowStatuses: [409],
  });
  const initial = (await initialRes.json()) as AsyncMergeResponse;
  const uuid = resolveAsyncMergeState(initial, initialRes.status);
  if (!uuid) return;

  const pollPath = `${basePath}/${encodeURIComponent(uuid)}`;
  const deadline = Date.now() + (options.timeoutMs ?? 55_000);
  let attempt = 0;
  while (true) {
    const wait =
      options.pollIntervalMs ??
      (attempt === 0 ? 750 : attempt === 1 ? 1250 : 2000);
    attempt += 1;
    if (Date.now() >= deadline) {
      throw new GitHubError("Merge is still running on GitHub. Refresh shortly to check its status.", 504);
    }
    await new Promise((resolve) => setTimeout(resolve, wait));
    const pollRes = await restRaw(token, pollPath, {
      apiVersion: ASYNC_MERGE_API_VERSION,
    });
    const state = (await pollRes.json()) as AsyncMergeResponse;
    if (resolveAsyncMergeState(state, pollRes.status) === null) return;
  }
}

export async function performAction(
  token: string,
  ref: PullRef,
  action: PullAction,
): Promise<void> {
  switch (action.type) {
    case "add-thread": {
      const ctx = await reviewContext(token, ref);
      if (action.publish && ctx.pendingReviewId) {
        throw new GitHubError(PENDING_REVIEW_CONFLICT, 409);
      }
      const position =
        action.line === undefined
          ? { subjectType: "FILE" }
          : {
              line: action.line,
              side: action.side ?? "RIGHT",
              ...(action.startLine !== undefined && action.startLine !== action.line
                ? { startLine: action.startLine, startSide: action.startSide ?? action.side ?? "RIGHT" }
                : {}),
            };
      const { reviewId } = await withReview(token, ctx, async (id) => {
        await graphql(token, ADD_THREAD, {
          input: { pullRequestReviewId: id, path: action.path, body: action.body, ...position },
        });
      });
      if (action.publish) await submitReview(token, reviewId, "COMMENT");
      return;
    }

    case "reply": {
      const ctx = await reviewContext(token, ref);
      if (action.publish && ctx.pendingReviewId) {
        throw new GitHubError(PENDING_REVIEW_CONFLICT, 409);
      }
      const { reviewId } = await withReview(token, ctx, async (id) => {
        await graphql(token, ADD_REPLY, {
          input: {
            pullRequestReviewThreadId: action.threadId,
            pullRequestReviewId: id,
            body: action.body,
          },
        });
      });
      if (action.publish) await submitReview(token, reviewId, "COMMENT");
      return;
    }

    case "comment": {
      const { pullId } = await reviewContext(token, ref);
      await graphql(token, ADD_COMMENT, { input: { subjectId: pullId, body: action.body } });
      return;
    }

    case "merge": {
      if (action.isStacked) {
        await mergeAsync(token, ref, {
          method: action.method,
          headOid: action.headOid,
          bypass: action.bypass,
          useMergeQueue: action.useMergeQueue,
        });
        return;
      }
      const { pullId } = await reviewContext(token, ref);
      try {
        await graphql(token, MERGE_PULL, {
          input: { pullRequestId: pullId, mergeMethod: action.method, expectedHeadOid: action.headOid },
        });
      } catch (error) {
        if (isStackedMergeError(error)) {
          await mergeAsync(token, ref, {
            method: action.method,
            headOid: action.headOid,
            bypass: action.bypass,
            useMergeQueue: action.useMergeQueue,
          });
          return;
        }
        throw error;
      }
      return;
    }

    case "enable-auto-merge": {
      const { pullId } = await reviewContext(token, ref);
      const run = async (includeStack: boolean) => {
        await graphql(token, ENABLE_AUTO_MERGE, {
          input: {
            pullRequestId: pullId,
            mergeMethod: action.method,
            expectedHeadOid: action.headOid,
            ...(includeStack ? { includeStack: true } : {}),
          },
        });
      };
      try {
        await run(Boolean(action.isStacked));
      } catch (error) {
        if (!action.isStacked && isStackedAutoMergeError(error)) {
          await run(true);
          return;
        }
        if (
          action.isStacked &&
          error instanceof GitHubError &&
          error.message.toLowerCase().includes("already mergeable")
        ) {
          await mergeAsync(token, ref, { method: action.method, headOid: action.headOid });
          return;
        }
        throw error;
      }
      return;
    }

    case "disable-auto-merge": {
      const { pullId } = await reviewContext(token, ref);
      const run = async (includeStack: boolean) => {
        await graphql(token, DISABLE_AUTO_MERGE, {
          input: {
            pullRequestId: pullId,
            ...(includeStack ? { includeStack: true } : {}),
          },
        });
      };
      try {
        await run(Boolean(action.isStacked));
      } catch (error) {
        if (
          !action.isStacked &&
          error instanceof GitHubError &&
          (isStackedAutoMergeError(error) || error.message.toLowerCase().includes("not enabled"))
        ) {
          await run(true);
          return;
        }
        throw error;
      }
      return;
    }

    case "closed": {
      const { pullId } = await reviewContext(token, ref);
      await graphql(token, action.closed ? CLOSE_PULL : REOPEN_PULL, { input: { pullRequestId: pullId } });
      return;
    }

    case "draft": {
      const { pullId } = await reviewContext(token, ref);
      await graphql(token, action.draft ? CONVERT_TO_DRAFT : MARK_READY, { input: { pullRequestId: pullId } });
      return;
    }

    case "rename": {
      const title = action.title.trim();
      if (!title) throw new GitHubError("Pull request title cannot be empty.", 400);
      const { pullId } = await reviewContext(token, ref);
      await graphql(token, UPDATE_PULL_TITLE, { input: { pullRequestId: pullId, title } });
      return;
    }

    case "delete-comment":
      if (action.kind === "issue-comment") {
        await graphql(token, DELETE_ISSUE_COMMENT, { input: { id: action.commentId } });
      } else if (action.kind === "review") {
        await graphql(token, DELETE_REVIEW, { input: { pullRequestReviewId: action.commentId } });
      } else {
        await graphql(token, DELETE_COMMENT, { input: { id: action.commentId } });
      }
      return;

    case "update-comment":
      if (action.kind === "review-comment") {
        await graphql(token, UPDATE_REVIEW_COMMENT, {
          input: { pullRequestReviewCommentId: action.commentId, body: action.body },
        });
      } else if (action.kind === "issue-comment") {
        await graphql(token, UPDATE_ISSUE_COMMENT, {
          input: { id: action.commentId, body: action.body },
        });
      } else {
        await graphql(token, UPDATE_REVIEW, {
          input: { pullRequestReviewId: action.commentId, body: action.body },
        });
      }
      return;

    case "resolve":
      await graphql(token, action.resolved ? RESOLVE_THREAD : UNRESOLVE_THREAD, {
        input: { threadId: action.threadId },
      });
      return;

    case "viewed": {
      const { pullId } = await reviewContext(token, ref);
      await graphql(token, action.viewed ? MARK_VIEWED : UNMARK_VIEWED, {
        input: { pullRequestId: pullId, path: action.path },
      });
      return;
    }

    case "react":
      await graphql(token, action.reacted ? ADD_REACTION : REMOVE_REACTION, {
        input: { subjectId: action.subjectId, content: action.content },
      });
      return;

    case "submit-review": {
      const ctx = await reviewContext(token, ref);
      if (ctx.pendingReviewId) {
        await submitReview(token, ctx.pendingReviewId, action.event, action.body);
      } else {
        await graphql(token, CREATE_REVIEW, {
          input: {
            pullRequestId: ctx.pullId,
            event: action.event,
            ...(action.body ? { body: action.body } : {}),
          },
        });
      }
      return;
    }

    case "discard-review": {
      const ctx = await reviewContext(token, ref);
      if (ctx.pendingReviewId) {
        await graphql(token, DELETE_REVIEW, { input: { pullRequestReviewId: ctx.pendingReviewId } });
      }
      return;
    }

    case "request-reviewer": {
      const path = `/repos/${encodeURIComponent(ref.owner)}/${encodeURIComponent(ref.repo)}/pulls/${ref.number}/requested_reviewers`;
      const body = action.isTeam ? { team_reviewers: [action.login] } : { reviewers: [action.login] };
      await rest(token, path, { method: "POST", body });
      return;
    }

    case "remove-reviewer": {
      const path = `/repos/${encodeURIComponent(ref.owner)}/${encodeURIComponent(ref.repo)}/pulls/${ref.number}/requested_reviewers`;
      const body = action.isTeam ? { team_reviewers: [action.login] } : { reviewers: [action.login] };
      await rest(token, path, { method: "DELETE", body });
      return;
    }
  }
}

/**
 * People and teams who can be requested to review `ref`: GitHub's suggestions for this pull request,
 * assignable collaborators, paginated members and teams of the pull request's organization,
 * and repository participants below them.
 */
export async function fetchReviewerCandidates(token: string, ref: PullRef): Promise<ReviewerCandidate[]> {
  type UserNode = { login: string; name: string | null; avatarUrl: string | null };
  type TeamNode = { name: string; slug: string; avatarUrl: string | null };
  type PageInfo = { hasNextPage: boolean; endCursor: string | null };
  type PagedUsers = { pageInfo: PageInfo; nodes: UserNode[] };

  const [data, teams] = await Promise.all([
    graphql<{
      repository: {
        owner: { __typename: string; login?: string } | null;
        pullRequest: { suggestedReviewers: { reviewer: UserNode }[] } | null;
        assignableUsers: PagedUsers;
        mentionableUsers: PagedUsers;
      } | null;
    }>(token, REVIEWER_CANDIDATES_QUERY, { ...ref }),
    // Team queries are best-effort so tokens without `read:org` or SSO access still work.
    graphql<{
      repository: { owner: { teams?: { nodes: TeamNode[] } } | null } | null;
    }>(token, REPO_ORG_TEAMS_QUERY, { owner: ref.owner, repo: ref.repo }).catch(() => null),
  ]);

  const owner = data.repository?.owner;
  const orgLogin = owner?.__typename === "Organization" && owner.login ? owner.login : null;

  type OrgMembersPage = { organization: { membersWithRole?: PagedUsers } | null };
  type AssignablePage = { repository: { assignableUsers: PagedUsers } | null };
  type MentionablePage = { repository: { mentionableUsers: PagedUsers } | null };

  const [orgMembers, extraAssignable, extraParticipants] = await Promise.all([
    // Paginate members of the pull request's organization (capped at 10 pages = 1,000 members).
    (async (): Promise<UserNode[]> => {
      if (!orgLogin) return [];
      const members: UserNode[] = [];
      let cursor: string | null = null;
      for (let page = 0; page < 10; page++) {
        const res: OrgMembersPage | null = await graphql<OrgMembersPage>(token, ORG_MEMBERS_PAGE_QUERY, {
          login: orgLogin,
          ...(cursor ? { after: cursor } : {}),
        }).catch(() => null);
        const conn: PagedUsers | undefined = res?.organization?.membersWithRole;
        if (!conn) break;
        members.push(...conn.nodes);
        if (!conn.pageInfo.hasNextPage || !conn.pageInfo.endCursor) break;
        cursor = conn.pageInfo.endCursor;
      }
      return members;
    })(),
    // Fetch up to 4 additional pages of assignable collaborators (500 total) when the repo has more.
    (async (): Promise<UserNode[]> => {
      const extra: UserNode[] = [];
      let pageInfo: PageInfo | null = data.repository?.assignableUsers.pageInfo ?? null;
      for (let page = 0; page < 4; page++) {
        if (!pageInfo?.hasNextPage || !pageInfo.endCursor) break;
        const after: string = pageInfo.endCursor;
        const res: AssignablePage | null = await graphql<AssignablePage>(token, ASSIGNABLE_USERS_PAGE_QUERY, {
          owner: ref.owner,
          repo: ref.repo,
          after,
        }).catch(() => null);
        const conn: PagedUsers | undefined = res?.repository?.assignableUsers;
        if (!conn) break;
        extra.push(...conn.nodes);
        pageInfo = conn.pageInfo;
      }
      return extra;
    })(),
    // Fetch up to 2 additional pages of repo participants (300 total) when the repo has more.
    (async (): Promise<UserNode[]> => {
      const extra: UserNode[] = [];
      let pageInfo: PageInfo | null = data.repository?.mentionableUsers.pageInfo ?? null;
      for (let page = 0; page < 2; page++) {
        if (!pageInfo?.hasNextPage || !pageInfo.endCursor) break;
        const after: string = pageInfo.endCursor;
        const res: MentionablePage | null = await graphql<MentionablePage>(token, MENTIONABLE_USERS_PAGE_QUERY, {
          owner: ref.owner,
          repo: ref.repo,
          after,
        }).catch(() => null);
        const conn: PagedUsers | undefined = res?.repository?.mentionableUsers;
        if (!conn) break;
        extra.push(...conn.nodes);
        pageInfo = conn.pageInfo;
      }
      return extra;
    })(),
  ]);

  const assignable = [...(data.repository?.assignableUsers.nodes ?? []), ...extraAssignable];
  const participants = [...(data.repository?.mentionableUsers.nodes ?? []), ...extraParticipants];

  const seenUsers = new Set<string>();
  const seenTeams = new Set<string>();
  const out: ReviewerCandidate[] = [];

  const addUser = (user: UserNode, group: ReviewerCandidate["group"], suggested = false) => {
    const key = user.login.toLowerCase();
    if (seenUsers.has(key)) return;
    seenUsers.add(key);
    out.push({
      login: user.login,
      name: user.name,
      avatarUrl: user.avatarUrl,
      ...(suggested ? { suggested: true } : {}),
      group,
    });
  };

  for (const item of data.repository?.pullRequest?.suggestedReviewers ?? []) {
    addUser(item.reviewer, "org", true);
  }
  for (const user of assignable) {
    addUser(user, "org");
  }
  for (const user of orgMembers) {
    addUser(user, "org");
  }
  for (const team of teams?.repository?.owner?.teams?.nodes ?? []) {
    const key = team.slug.toLowerCase();
    if (seenTeams.has(key)) continue;
    seenTeams.add(key);
    out.push({ login: team.slug, name: team.name, avatarUrl: team.avatarUrl, isTeam: true, group: "org" });
  }
  for (const user of participants) {
    addUser(user, "participant");
  }
  return out;
}

/**
 * Searches all of GitHub for user accounts matching `query`.
 * When `includeBots` is true, also checks for a matching GitHub App bot (`<slug>[bot]`) via REST,
 * since GraphQL `search(type: USER)` never returns GitHub App bot accounts.
 */
export async function searchGitHubUsers(
  token: string,
  query: string,
  options?: { includeBots?: boolean },
): Promise<ReviewerCandidate[]> {
  const trimmed = query.trim();
  if (!trimmed) return [];

  const botSlug = (() => {
    if (!options?.includeBots) return null;
    const candidate = trimmed.toLowerCase().endsWith("[bot]") ? trimmed.slice(0, -5) : trimmed;
    return /^[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?$/.test(candidate) ? candidate : null;
  })();

  const [data, bot] = await Promise.all([
    graphql<{
      search: { nodes: { login?: string; name?: string | null; avatarUrl?: string | null }[] };
    }>(token, SEARCH_GITHUB_USERS_QUERY, { search: `${trimmed} type:user` }),
    botSlug
      ? rest<{ login?: string; type?: string; avatar_url?: string | null }>(
          token,
          `/users/${botSlug}%5Bbot%5D`,
        ).catch(() => null)
      : Promise.resolve(null),
  ]);

  const seen = new Set<string>();
  const out: ReviewerCandidate[] = [];
  if (bot?.type === "Bot" && bot.login) {
    seen.add(bot.login.toLowerCase());
    out.push({
      login: bot.login,
      name: null,
      avatarUrl: bot.avatar_url ?? null,
      group: "github",
    });
  }
  for (const node of data.search.nodes) {
    if (!node.login) continue;
    const key = node.login.toLowerCase();
    if (seen.has(key)) continue;
    seen.add(key);
    out.push({
      login: node.login,
      name: node.name ?? null,
      avatarUrl: node.avatarUrl ?? null,
      group: "github",
    });
  }
  return out;
}

function isString(v: unknown): v is string {
  return typeof v === "string";
}
function isLine(v: unknown): v is number {
  return typeof v === "number" && Number.isInteger(v) && v > 0;
}
function isSide(v: unknown): v is "LEFT" | "RIGHT" {
  return v === "LEFT" || v === "RIGHT";
}

/** Validates an untrusted request body. Returns null when it is not a well-formed action. */
export function parseAction(input: unknown): PullAction | null {
  if (typeof input !== "object" || input === null) return null;
  const a = input as Record<string, unknown>;
  const optional = <T>(v: unknown, check: (v: unknown) => v is T) => v === undefined || check(v);

  switch (a.type) {
    case "add-thread":
      if (
        isString(a.path) &&
        isString(a.body) &&
        a.body.trim() !== "" &&
        typeof a.publish === "boolean" &&
        optional(a.line, isLine) &&
        optional(a.side, isSide) &&
        optional(a.startLine, isLine) &&
        optional(a.startSide, isSide)
      ) {
        return {
          type: "add-thread",
          path: a.path,
          body: a.body,
          publish: a.publish,
          line: a.line as number | undefined,
          side: a.side as "LEFT" | "RIGHT" | undefined,
          startLine: a.startLine as number | undefined,
          startSide: a.startSide as "LEFT" | "RIGHT" | undefined,
        };
      }
      return null;
    case "reply":
      return isString(a.threadId) &&
        isString(a.body) &&
        a.body.trim() !== "" &&
        typeof a.publish === "boolean"
        ? { type: "reply", threadId: a.threadId, body: a.body, publish: a.publish }
        : null;
    case "comment":
      return isString(a.body) && a.body.trim() !== "" ? { type: "comment", body: a.body } : null;
    case "update-comment":
      return isString(a.commentId) &&
        a.commentId.trim() !== "" &&
        (a.kind === "review-comment" || a.kind === "issue-comment" || a.kind === "review") &&
        isString(a.body) &&
        a.body.trim() !== ""
        ? { type: "update-comment", commentId: a.commentId, kind: a.kind as CommentKind, body: a.body }
        : null;
    case "delete-comment":
      return isString(a.commentId) &&
        a.commentId.trim() !== "" &&
        (a.kind === undefined || a.kind === "review-comment" || a.kind === "issue-comment" || a.kind === "review")
        ? { type: "delete-comment", commentId: a.commentId, ...(a.kind ? { kind: a.kind as CommentKind } : {}) }
        : null;
    case "resolve":
      return isString(a.threadId) && typeof a.resolved === "boolean"
        ? { type: "resolve", threadId: a.threadId, resolved: a.resolved }
        : null;
    case "viewed":
      return isString(a.path) && typeof a.viewed === "boolean"
        ? { type: "viewed", path: a.path, viewed: a.viewed }
        : null;
    case "react":
      return isString(a.subjectId) &&
        a.subjectId.trim() !== "" &&
        (REACTION_CONTENTS as readonly unknown[]).includes(a.content) &&
        typeof a.reacted === "boolean"
        ? { type: "react", subjectId: a.subjectId, content: a.content as ReactionContent, reacted: a.reacted }
        : null;
    case "submit-review":
      return (a.event === "APPROVE" || a.event === "REQUEST_CHANGES" || a.event === "COMMENT") &&
        isString(a.body)
        ? { type: "submit-review", event: a.event, body: a.body }
        : null;
    case "discard-review":
      return { type: "discard-review" };
    case "closed":
      return typeof a.closed === "boolean" ? { type: "closed", closed: a.closed } : null;
    case "draft":
      return typeof a.draft === "boolean" ? { type: "draft", draft: a.draft } : null;
    case "rename":
      return isString(a.title) && a.title.trim() !== "" ? { type: "rename", title: a.title.trim() } : null;
    case "merge":
      return (MERGE_METHODS as readonly unknown[]).includes(a.method) &&
        isString(a.headOid) &&
        SHA.test(a.headOid) &&
        (a.bypass === undefined || typeof a.bypass === "boolean") &&
        (a.isStacked === undefined || typeof a.isStacked === "boolean") &&
        (a.useMergeQueue === undefined || typeof a.useMergeQueue === "boolean")
        ? {
            type: "merge",
            method: a.method as MergeMethod,
            headOid: a.headOid,
            ...(a.bypass ? { bypass: true } : {}),
            ...(a.isStacked ? { isStacked: true } : {}),
            ...(a.useMergeQueue ? { useMergeQueue: true } : {}),
          }
        : null;
    case "enable-auto-merge":
      return (MERGE_METHODS as readonly unknown[]).includes(a.method) &&
        isString(a.headOid) &&
        SHA.test(a.headOid) &&
        (a.isStacked === undefined || typeof a.isStacked === "boolean")
        ? {
            type: "enable-auto-merge",
            method: a.method as MergeMethod,
            headOid: a.headOid,
            ...(a.isStacked ? { isStacked: true } : {}),
          }
        : null;
    case "disable-auto-merge":
      return a.isStacked === undefined || typeof a.isStacked === "boolean"
        ? { type: "disable-auto-merge", ...(a.isStacked ? { isStacked: true } : {}) }
        : null;
    case "request-reviewer":
      return isString(a.login) && a.login.trim() !== "" && (a.isTeam === undefined || typeof a.isTeam === "boolean")
        ? { type: "request-reviewer", login: a.login.trim(), ...(a.isTeam ? { isTeam: true } : {}) }
        : null;
    case "remove-reviewer":
      return isString(a.login) && a.login.trim() !== "" && (a.isTeam === undefined || typeof a.isTeam === "boolean")
        ? { type: "remove-reviewer", login: a.login.trim(), ...(a.isTeam ? { isTeam: true } : {}) }
        : null;
    default:
      return null;
  }
}
