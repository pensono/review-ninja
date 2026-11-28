import { GitHubError, graphql, rest } from "./client";
import { allowedMergeMethods, MERGE_BLOCKING_RULES } from "./merge";
import { MERGE_OPTIONS } from "./queries";
import type { MergeMethod, MergeOptions, MergeStatus, PullRef } from "./types";

interface GqlRule {
  type: string;
  parameters: { allowedMergeMethods?: string[] } | null;
  repositoryRuleset: { databaseId: number | null } | null;
}

interface GqlMergeOptions {
  repository: {
    mergeCommitAllowed: boolean;
    squashMergeAllowed: boolean;
    rebaseMergeAllowed: boolean;
    autoMergeAllowed: boolean;
    viewerDefaultMergeMethod: MergeMethod | null;
    pullRequest: {
      mergeStateStatus: MergeStatus | null;
      viewerCanMergeAsAdmin: boolean;
      viewerCanEnableAutoMerge: boolean;
      viewerCanDisableAutoMerge: boolean;
      autoMergeRequest: {
        mergeMethod: MergeMethod;
        enabledBy: { login: string } | null;
      } | null;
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
  const rules = pull.baseRef?.rules?.nodes ?? [];
  return {
    methods: allowedMergeMethods(
      settings,
      rules.map((rule) => ({ allowedMergeMethods: rule.parameters?.allowedMergeMethods ?? null })),
    ),
    preferred: repository.viewerDefaultMergeMethod,
    status: pull.mergeStateStatus,
    canBypass: pull.viewerCanMergeAsAdmin || (await canBypassRulesets(token, ref, rules)),
    autoMerge: pull.autoMergeRequest
      ? { method: pull.autoMergeRequest.mergeMethod, enabledBy: pull.autoMergeRequest.enabledBy?.login ?? null }
      : null,
    canEnableAutoMerge: repository.autoMergeAllowed && pull.viewerCanEnableAutoMerge,
    canDisableAutoMerge: pull.viewerCanDisableAutoMerge,
  };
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
