import { searchGitHubUsers } from "./actions";
import { graphql } from "./client";
import { ORG_MEMBERS_PAGE_QUERY } from "./queries";
import type { PullLabel, ReviewerCandidate } from "./types";

const REPOS_QUERY = `query {
  viewer {
    organizations(first: 100) {
      nodes { login }
    }
    repositories(
      first: 100
      affiliations: [OWNER, COLLABORATOR, ORGANIZATION_MEMBER]
      ownerAffiliations: [OWNER, COLLABORATOR, ORGANIZATION_MEMBER]
      orderBy: { field: PUSHED_AT, direction: DESC }
    ) {
      nodes {
        nameWithOwner
        isArchived
        owner { __typename login }
      }
    }
  }
}`;

/** The organizations (`"org/*"`) and repositories (`"owner/repo"`) the viewer can reach, most recently pushed first. */
export async function fetchRepoSuggestions(token: string): Promise<string[]> {
  const data = await graphql<{
    viewer: {
      organizations: { nodes: { login: string }[] };
      repositories: {
        nodes: { nameWithOwner: string; isArchived: boolean; owner?: { __typename: string; login: string } | null }[];
      };
    };
  }>(token, REPOS_QUERY);
  const activeRepos = data.viewer.repositories.nodes.filter((repo) => !repo.isArchived);
  const seenOrgs = new Set<string>();
  const orgs: string[] = [];
  for (const repo of activeRepos) {
    if (repo.owner?.__typename === "Organization") {
      const key = repo.owner.login.toLowerCase();
      if (!seenOrgs.has(key)) {
        seenOrgs.add(key);
        orgs.push(`${repo.owner.login}/*`);
      }
    }
  }
  for (const org of data.viewer.organizations.nodes) {
    const key = org.login.toLowerCase();
    if (!seenOrgs.has(key)) {
      seenOrgs.add(key);
      orgs.push(`${org.login}/*`);
    }
  }
  return [...orgs, ...activeRepos.map((repo) => repo.nameWithOwner)];
}

/** Variables and declarations for looking up each `owner/name` under an alias of its own. */
function repoAliases(repos: readonly string[]) {
  const variables: Record<string, string> = {};
  const declarations: string[] = [];
  repos.forEach((repo, index) => {
    const [owner, name] = repo.split("/");
    variables[`o${index}`] = owner;
    variables[`n${index}`] = name;
    declarations.push(`$o${index}: String!, $n${index}: String!`);
  });
  return { variables, declarations };
}

/**
 * People associated with `repos` (when `query` is empty: assignable collaborators, organization members, and
 * repo participants), or global GitHub user search when `query` is non-empty — unified on `ReviewerCandidate`.
 */
export async function fetchPeopleSuggestions(
  token: string,
  query: string,
  repos: readonly string[],
): Promise<ReviewerCandidate[]> {
  const trimmed = query.trim();
  if (trimmed) {
    return searchGitHubUsers(token, trimmed, { includeBots: true });
  }
  if (repos.length === 0) return [];

  const { variables, declarations } = repoAliases(repos);
  type UserNode = { login?: string; name?: string | null; avatarUrl?: string | null };
  type PageInfo = { hasNextPage: boolean; endCursor: string | null };
  type PagedUsers = { pageInfo: PageInfo; nodes: UserNode[] };
  type OrgMembersPage = { organization: { membersWithRole?: PagedUsers } | null };
  type RepoShape = {
    owner: { __typename: string; login?: string } | null;
    assignableUsers: { nodes: UserNode[] };
    mentionableUsers: { nodes: UserNode[] };
  };

  const lookups = repos.map(
    (_, index) =>
      `r${index}: repository(owner: $o${index}, name: $n${index}) {
        owner { __typename ... on Organization { login } }
        assignableUsers(first: 100) { nodes { login name avatarUrl(size: 64) } }
        mentionableUsers(first: 100) { nodes { login name avatarUrl(size: 64) } }
      }`,
  );
  const data = await graphql<Partial<Record<`r${number}`, RepoShape | null>>>(
    token,
    `query(${declarations.join(", ")}) {
      ${lookups.join("\n")}
    }`,
    variables,
    { allowMissing: true },
  );

  const orgLogins: string[] = [];
  const seenOrgs = new Set<string>();
  const assignable: UserNode[] = [];
  const participants: UserNode[] = [];
  for (let index = 0; index < repos.length; index++) {
    const repo = data[`r${index}`];
    if (!repo) continue;
    if (repo.owner?.__typename === "Organization" && repo.owner.login) {
      const key = repo.owner.login.toLowerCase();
      if (!seenOrgs.has(key)) {
        seenOrgs.add(key);
        orgLogins.push(repo.owner.login);
      }
    }
    assignable.push(...repo.assignableUsers.nodes);
    participants.push(...repo.mentionableUsers.nodes);
  }

  // Best-effort org member pagination so everyone on the team appears even without a recent PR.
  const orgMembers = (
    await Promise.all(
      orgLogins.map(async (org) => {
        const members: UserNode[] = [];
        let cursor: string | null = null;
        for (let page = 0; page < 3; page++) {
          const res: OrgMembersPage | null = await graphql<OrgMembersPage>(token, ORG_MEMBERS_PAGE_QUERY, {
            login: org,
            ...(cursor ? { after: cursor } : {}),
          }).catch(() => null);
          const conn: PagedUsers | undefined = res?.organization?.membersWithRole;
          if (!conn) break;
          members.push(...conn.nodes);
          if (!conn.pageInfo.hasNextPage || !conn.pageInfo.endCursor) break;
          cursor = conn.pageInfo.endCursor;
        }
        return members;
      }),
    )
  ).flat();

  const seen = new Set<string>();
  const out: ReviewerCandidate[] = [];
  const append = (node: UserNode, group: ReviewerCandidate["group"]) => {
    if (!node.login) return;
    const key = node.login.toLowerCase();
    if (seen.has(key)) return;
    seen.add(key);
    out.push({
      login: node.login,
      name: node.name?.trim() || null,
      avatarUrl: node.avatarUrl ?? null,
      group,
    });
  };
  for (const user of assignable) append(user, "org");
  for (const user of orgMembers) append(user, "org");
  for (const user of participants) append(user, "participant");
  return out;
}

/** The labels defined in `repos` (with their GitHub hex colors), leaving out any repository GitHub cannot find. */
export async function fetchLabelSuggestions(token: string, repos: readonly string[]): Promise<PullLabel[]> {
  if (repos.length === 0) return [];
  const { variables, declarations } = repoAliases(repos);
  const lookups = repos.map(
    (_, index) =>
      `r${index}: repository(owner: $o${index}, name: $n${index}) { labels(first: 100) { nodes { name color } } }`,
  );
  const data = await graphql<
    Partial<Record<`r${number}`, { labels: { nodes: { name: string; color: string | null }[] } } | null>>
  >(
    token,
    `query(${declarations.join(", ")}) {
      ${lookups.join("\n")}
    }`,
    variables,
    { allowMissing: true },
  );
  const seen = new Set<string>();
  const out: PullLabel[] = [];
  for (let index = 0; index < repos.length; index++) {
    for (const label of data[`r${index}`]?.labels.nodes ?? []) {
      const key = label.name.toLowerCase();
      if (seen.has(key)) continue;
      seen.add(key);
      out.push({ name: label.name, color: label.color });
    }
  }
  return out;
}
