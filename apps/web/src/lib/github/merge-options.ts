import { GitHubError, graphql, rest } from "./client";
import { allowedMergeMethods, MERGE_BLOCKING_RULES } from "./merge";
import { MERGE_OPTIONS, REF_RULES_QUERY } from "./queries";
import type { MergeMethod, MergeOptions, MergeStatus, PullRef } from "./types";

interface GqlRule {
  type: string;
  parameters: { allowedMergeMethods?: string[] } | null;
  repositoryRuleset: { databaseId: number | null } | null;
}

interface GqlAutoMergeRequest {
  mergeMethod: MergeMethod;
  enabledBy: { login: string } | null;
}

interface GqlMergeOptions {
  repository: {
    mergeCommitAllowed: boolean;
    squashMergeAllowed: boolean;
    rebaseMergeAllowed: boolean;
    autoMergeAllowed: boolean;
    viewerDefaultMergeMethod: MergeMethod | null;
    pullRequest: {
      baseRefName?: string | null;
      mergeStateStatus: MergeStatus | null;
      viewerCanMergeAsAdmin: boolean;
      viewerCanEnableAutoMerge: boolean;
      viewerCanEnableStackAutoMerge?: boolean | null;
      viewerCanDisableAutoMerge: boolean;
      viewerCanDisableStackAutoMerge?: boolean | null;
      autoMergeRequest: GqlAutoMergeRequest | null;
      stackAutoMergeRequest?: GqlAutoMergeRequest | null;
      stack?: { number: number; size: number; baseRefName: string } | null;
      baseRef: { rules: { nodes: GqlRule[] } | null } | null;
    } | null;
  } | null;
}

export async function fetchMergeOptions(token: string, ref: PullRef): Promise<MergeOptions> {
  const data = await graphql<GqlMergeOptions>(token, MERGE_OPTIONS, {
    owner: ref.owner,
    repo: ref.repo,
    number: ref.number,
  });
  const repository = data.repository;
  const pull = repository?.pullRequest;
  if (!repository || !pull) throw new GitHubError("Pull request not found", 404);

  const settings = new Set<MergeMethod>();
  if (repository.mergeCommitAllowed) settings.add("MERGE");
  if (repository.squashMergeAllowed) settings.add("SQUASH");
  if (repository.rebaseMergeAllowed) settings.add("REBASE");

  const isStacked = pull.stack != null;
  let rules = pull.baseRef?.rules?.nodes ?? [];
  if (pull.stack && pull.stack.baseRefName !== pull.baseRefName) {
    const stackRules = await fetchRefRules(token, ref, pull.stack.baseRefName);
    if (stackRules) rules = stackRules;
  }
  const usesMergeQueue = rules.some((rule) => rule.type === "MERGE_QUEUE");
  const activeAutoMerge = isStacked
    ? (pull.stackAutoMergeRequest ?? pull.autoMergeRequest)
    : pull.autoMergeRequest;
  const canEnableAuto = isStacked
    ? (pull.viewerCanEnableStackAutoMerge ?? pull.viewerCanEnableAutoMerge)
    : pull.viewerCanEnableAutoMerge;
  const canDisableAuto = isStacked
    ? (pull.viewerCanDisableStackAutoMerge ?? pull.viewerCanDisableAutoMerge)
    : pull.viewerCanDisableAutoMerge;

  return {
    methods: allowedMergeMethods(
      settings,
      rules.map((rule) => ({ allowedMergeMethods: rule.parameters?.allowedMergeMethods ?? null })),
    ),
    preferred: repository.viewerDefaultMergeMethod,
    status: pull.mergeStateStatus,
    canBypass: pull.viewerCanMergeAsAdmin || (await canBypassRulesets(token, ref, rules)),
    autoMerge: activeAutoMerge
      ? { method: activeAutoMerge.mergeMethod, enabledBy: activeAutoMerge.enabledBy?.login ?? null }
      : null,
    canEnableAutoMerge: repository.autoMergeAllowed && canEnableAuto,
    canDisableAutoMerge: canDisableAuto,
    isStacked,
    usesMergeQueue,
  };
}

/**
 * Reads repository rules targeting `branch` (used when a stacked PR targets a parent PR's branch rather than
 * the stack's ultimate target branch).
 */
async function fetchRefRules(token: string, ref: PullRef, branch: string): Promise<GqlRule[] | null> {
  const qualifiedName = branch.startsWith("refs/") ? branch : `refs/heads/${branch}`;
  try {
    const data = await graphql<{
      repository: { ref: { rules: { nodes: GqlRule[] } | null } | null } | null;
    }>(token, REF_RULES_QUERY, { owner: ref.owner, repo: ref.repo, qualifiedName });
    return data.repository?.ref?.rules?.nodes ?? null;
  } catch {
    return null;
  }
}

/**
 * Whether the viewer may bypass every ruleset that holds the merge back. GraphQL's `viewerCanMergeAsAdmin`
 * only knows about branch protection, so the rulesets are asked one by one.
 */
async function canBypassRulesets(token: string, ref: PullRef, rules: GqlRule[]): Promise<boolean> {
  const ids = new Set(
    rules.flatMap((rule) =>
      MERGE_BLOCKING_RULES.has(rule.type) && rule.repositoryRuleset?.databaseId != null
        ? [rule.repositoryRuleset.databaseId]
        : [],
    ),
  );
  if (ids.size === 0) return false;
  const modes = await Promise.all(
    [...ids].map((id) =>
      rest<{ current_user_can_bypass?: string }>(token, `/repos/${ref.owner}/${ref.repo}/rulesets/${id}`).then(
        (ruleset) => ruleset.current_user_can_bypass,
        () => undefined,
      ),
    ),
  );
  return modes.every((mode) => mode === "always" || mode === "pull_requests_only");
}
