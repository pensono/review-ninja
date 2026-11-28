import { GitHubError, graphql } from "./client";
import {
  ADD_COMMENT,
  ADD_REPLY,
  ADD_THREAD,
  CLOSE_PULL,
  CONVERT_TO_DRAFT,
  CREATE_REVIEW,
  DELETE_COMMENT,
  DELETE_REVIEW,
  DISABLE_AUTO_MERGE,
  ENABLE_AUTO_MERGE,
  MARK_READY,
  MARK_VIEWED,
  MERGE_PULL,
  REOPEN_PULL,
  RESOLVE_THREAD,
  REVIEW_CONTEXT_QUERY,
  SUBMIT_REVIEW,
  UNMARK_VIEWED,
  UNRESOLVE_THREAD,
} from "./queries";
import { MERGE_METHODS } from "./merge";
import type { MergeMethod, PullAction, PullRef } from "./types";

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
      const { pullId } = await reviewContext(token, ref);
      await graphql(token, MERGE_PULL, {
        input: { pullRequestId: pullId, mergeMethod: action.method, expectedHeadOid: action.headOid },
      });
      return;
    }

    case "enable-auto-merge": {
      const { pullId } = await reviewContext(token, ref);
      await graphql(token, ENABLE_AUTO_MERGE, {
        input: { pullRequestId: pullId, mergeMethod: action.method, expectedHeadOid: action.headOid },
      });
      return;
    }

    case "disable-auto-merge": {
      const { pullId } = await reviewContext(token, ref);
      await graphql(token, DISABLE_AUTO_MERGE, { input: { pullRequestId: pullId } });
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

    case "delete-comment":
      await graphql(token, DELETE_COMMENT, { input: { id: action.commentId } });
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
  }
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
    case "delete-comment":
      return isString(a.commentId) ? { type: "delete-comment", commentId: a.commentId } : null;
    case "resolve":
      return isString(a.threadId) && typeof a.resolved === "boolean"
        ? { type: "resolve", threadId: a.threadId, resolved: a.resolved }
        : null;
    case "viewed":
      return isString(a.path) && typeof a.viewed === "boolean"
        ? { type: "viewed", path: a.path, viewed: a.viewed }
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
    case "merge":
      return (MERGE_METHODS as readonly unknown[]).includes(a.method) && isString(a.headOid) && SHA.test(a.headOid)
        ? { type: "merge", method: a.method as MergeMethod, headOid: a.headOid }
        : null;
    case "enable-auto-merge":
      return (MERGE_METHODS as readonly unknown[]).includes(a.method) && isString(a.headOid) && SHA.test(a.headOid)
        ? { type: "enable-auto-merge", method: a.method as MergeMethod, headOid: a.headOid }
        : null;
    case "disable-auto-merge":
      return { type: "disable-auto-merge" };
    default:
      return null;
  }
}
