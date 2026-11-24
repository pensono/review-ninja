import type { MergeMethod, MergeOptions, MergeStatus, PullDetail, ReviewDecision } from "./types";

export const MERGE_METHODS: readonly MergeMethod[] = ["MERGE", "SQUASH", "REBASE"];

export const MERGE_METHOD_NAME: Record<MergeMethod, string> = {
  MERGE: "Merge commit",
  SQUASH: "Squash",
  REBASE: "Rebase",
};

/** What the merge button says. */
export const MERGE_METHOD_ACTION: Record<MergeMethod, string> = {
  MERGE: "Merge",
  SQUASH: "Squash and Merge",
  REBASE: "Rebase and Merge",
};

/**
 * What the button at the end of the header does: finishing a review (an update when the viewer has
 * submitted one before), showing the viewer's approval, or merging their own open pull request.
 */
export type HeaderAction = { type: "review"; update: boolean } | { type: "approved" } | { type: "merge" };

/** An unsubmitted review comes first, so its comments are never stranded behind another action. */
export function headerAction(pull: PullDetail): HeaderAction {
  const review = { type: "review", update: pull.viewerHasReviewed } as const;
  if (pull.pendingReviewId) return review;
  if (pull.viewerDidAuthor && pull.state === "OPEN") return { type: "merge" };
  if (pull.viewerLatestReview === "APPROVED") return { type: "approved" };
  return review;
}

export type MergeReadiness =
  /** `note` mentions anything worth knowing that does not stop the merge. */
  | { type: "ready"; note: string | null }
  /** Only someone allowed to bypass the base branch's rules can merge it now. */
  | { type: "needs-bypass"; reason: string }
  | { type: "blocked"; reason: string };

export function mergeReadiness(
  status: MergeStatus | null,
  isDraft: boolean,
  decision: ReviewDecision,
  canBypass = false,
): MergeReadiness {
  if (status === "DIRTY") return { type: "blocked", reason: "This branch has conflicts to resolve first." };
  if (isDraft || status === "DRAFT") {
    return { type: "blocked", reason: "Drafts can't be merged. Mark it ready for review first." };
  }
  switch (status) {
    case "CLEAN":
    case "HAS_HOOKS":
      return { type: "ready", note: null };
    case "UNSTABLE":
      return { type: "ready", note: "Some checks that aren't required have failed." };
    case "UNKNOWN":
    case null:
      return { type: "blocked", reason: "GitHub is still working out whether this can merge." };
    case "BLOCKED":
    case "BEHIND": {
      let reason = "Required checks haven't passed.";
      if (status === "BEHIND") reason = "The branch is behind its base and has to be brought up to date.";
      else if (decision === "REVIEW_REQUIRED") reason = "It needs an approving review.";
      else if (decision === "CHANGES_REQUESTED") reason = "A reviewer requested changes.";
      return canBypass ? { type: "needs-bypass", reason } : { type: "blocked", reason };
    }
  }
}

/** Rules that hold a merge back until they are met. Others, such as blocking force pushes, don't. */
export const MERGE_BLOCKING_RULES = new Set([
  "PULL_REQUEST",
  "REQUIRED_STATUS_CHECKS",
  "REQUIRED_DEPLOYMENTS",
  "MERGE_QUEUE",
  "CODE_SCANNING",
  "REQUIRED_LINEAR_HISTORY",
  "REQUIRED_SIGNATURES",
]);

/** The methods allowed by both the repository's settings and every rule on the base branch that limits them. */
export function allowedMergeMethods(
  repository: ReadonlySet<MergeMethod>,
  rules: { allowedMergeMethods: string[] | null }[],
): MergeMethod[] {
  const limits = rules.flatMap((rule) => (rule.allowedMergeMethods?.length ? [rule.allowedMergeMethods] : []));
  return MERGE_METHODS.filter((method) => repository.has(method) && limits.every((limit) => limit.includes(method)));
}

/** The method to start with. */
export function initialMergeMethod(options: MergeOptions): MergeMethod | null {
  return options.preferred && options.methods.includes(options.preferred)
    ? options.preferred
    : (options.methods[0] ?? null);
}
