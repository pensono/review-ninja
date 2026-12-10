import type {
  MergeMethod,
  MergeOptions,
  MergeStatus,
  PullDetail,
  PullStateAction,
  PullSummary,
  ReviewDecision,
} from "./types";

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
 * submitted one before), showing the viewer's approval, merging their own open pull request, or saying it has
 * merged. Each but merging opens the review.
 */
export type HeaderAction =
  | { type: "review"; update: boolean }
  | { type: "approved" }
  | { type: "merge" }
  | { type: "merged" };

/** An unsubmitted review comes first, so its comments are never stranded behind another action. */
export function headerAction(pull: PullDetail): HeaderAction {
  const review = { type: "review", update: pull.viewerHasReviewed } as const;
  if (pull.pendingReviewId) return review;
  if (pull.state === "MERGED") return { type: "merged" };
  if (pull.viewerDidAuthor && pull.state === "OPEN") return { type: "merge" };
  if (pull.viewerLatestReview === "APPROVED") return { type: "approved" };
  return review;
}

/**
 * Whether the top-right popover should offer merge / auto-merge controls:
 * always for the author's open PR, and also for open PRs that are already approved
 * when no pending review is waiting to be submitted.
 */
export function showsMergeInPopover(pull: PullDetail): boolean {
  if (pull.state !== "OPEN") return false;
  const action = headerAction(pull);
  if (action.type === "merge" || action.type === "approved") return true;
  return pull.pendingReviewId === null && pull.reviewDecision === "APPROVED";
}

/**
 * What the viewer can turn the pull request into: a draft or not, and closed or not. Null where they can't,
 * because they may not change it or because it has merged.
 */
export function stateChanges(pull: PullSummary): { draft: boolean | null; closed: boolean | null } {
  if (!pull.viewerCanUpdate || pull.state === "MERGED") return { draft: null, closed: null };
  if (pull.state === "CLOSED") return { draft: null, closed: false };
  return { draft: !pull.isDraft, closed: true };
}

/** The state changes the viewer can make, named for a menu. */
export function stateActions(pull: PullSummary): { label: string; action: PullStateAction }[] {
  const { draft, closed } = stateChanges(pull);
  const actions: { label: string; action: PullStateAction }[] = [];
  if (draft !== null) {
    actions.push({ label: draft ? "Convert to draft" : "Mark ready for review", action: { type: "draft", draft } });
  }
  if (closed !== null) {
    actions.push({ label: closed ? "Close pull request" : "Reopen pull request", action: { type: "closed", closed } });
  }
  return actions;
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
  if (options.autoMerge && options.methods.includes(options.autoMerge.method)) {
    return options.autoMerge.method;
  }
  return options.preferred && options.methods.includes(options.preferred)
    ? options.preferred
    : (options.methods[0] ?? null);
}

/**
 * Whether turning auto-merge on makes sense now: blocked on requirements (not ready, conflicted, draft, or still
 * being worked out), not already on, and allowed by GitHub.
 */
export function canOfferAutoMerge(options: MergeOptions, isDraft: boolean): boolean {
  return (
    options.autoMerge === null &&
    options.canEnableAutoMerge &&
    options.methods.length > 0 &&
    !isDraft &&
    (options.status === "BLOCKED" || options.status === "BEHIND")
  );
}

/** What the header's merge button says and looks like for the viewer's own open pull request. */
export type MergeButton =
  | { type: "ready" }
  | { type: "draft" }
  | { type: "merge" }
  | { type: "enable-auto-merge" }
  | { type: "auto-merging"; method: MergeMethod }
  | { type: "conflicts" };

export function mergeButton(options: MergeOptions | undefined, isDraft: boolean): MergeButton {
  if (options?.status === "DIRTY") return { type: "conflicts" };
  if (isDraft) return { type: "draft" };
  if (!options) return { type: "merge" };
  if (options.autoMerge) return { type: "auto-merging", method: options.autoMerge.method };
  if (canOfferAutoMerge(options, isDraft)) return { type: "enable-auto-merge" };
  if (
    options.methods.length > 0 &&
    (options.status === "CLEAN" || options.status === "HAS_HOOKS" || options.status === "UNSTABLE")
  ) {
    return { type: "ready" };
  }
  return { type: "merge" };
}
