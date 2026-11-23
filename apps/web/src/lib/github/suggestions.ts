import { graphql } from "./client";

const REPOS_QUERY = `query {
  viewer {
    repositories(
      first: 100
      affiliations: [OWNER, COLLABORATOR, ORGANIZATION_MEMBER]
      ownerAffiliations: [OWNER, COLLABORATOR, ORGANIZATION_MEMBER]
      orderBy: { field: PUSHED_AT, direction: DESC }
    ) {
      nodes { nameWithOwner isArchived }
    }
  }
}`;

/** The repositories the viewer can reach, most recently pushed first. */
export async function fetchRepoSuggestions(token: string): Promise<string[]> {
  const data = await graphql<{
    viewer: { repositories: { nodes: { nameWithOwner: string; isArchived: boolean }[] } };
  }>(token, REPOS_QUERY);
  return data.viewer.repositories.nodes.filter((repo) => !repo.isArchived).map((repo) => repo.nameWithOwner);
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
 * People whose login matches `query`: those who can be assigned in `repos` first, as they are the likely
 * authors there, then anyone on GitHub.
 */
export async function fetchPeopleSuggestions(token: string, query: string, repos: readonly string[]) {
  if (!query) return [];
  const { variables, declarations } = repoAliases(repos);
  const lookups = repos.map(
    (_, index) =>
      `r${index}: repository(owner: $o${index}, name: $n${index}) { assignableUsers(first: 8, query: $q) { nodes { login } } }`,
  );
  const data = await graphql<
    { search: { nodes: { login?: string }[] } } & Partial<
      Record<`r${number}`, { assignableUsers: { nodes: { login: string }[] } } | null>
    >
  >(
    token,
    `query($q: String!, $search: String!${declarations.map((d) => `, ${d}`).join("")}) {
      ${lookups.join("\n")}
      search(type: USER, query: $search, first: 8) { nodes { ... on User { login } } }
    }`,
    { ...variables, q: query, search: `${query} in:login` },
    { allowMissing: true },
  );
  const assignable = repos.flatMap((_, index) => data[`r${index}`]?.assignableUsers.nodes ?? []);
  return [...assignable, ...data.search.nodes].flatMap((user) => (user.login ? [user.login] : []));
}

/** The labels defined in `repos`, leaving out any repository GitHub cannot find. */
export async function fetchLabelSuggestions(token: string, repos: readonly string[]): Promise<string[]> {
  if (repos.length === 0) return [];
  const { variables, declarations } = repoAliases(repos);
  const lookups = repos.map(
    (_, index) =>
      `r${index}: repository(owner: $o${index}, name: $n${index}) { labels(first: 100) { nodes { name } } }`,
  );
  const data = await graphql<Partial<Record<`r${number}`, { labels: { nodes: { name: string }[] } } | null>>>(
    token,
    `query(${declarations.join(", ")}) {
      ${lookups.join("\n")}
    }`,
    variables,
    { allowMissing: true },
  );
  return repos.flatMap((_, index) => data[`r${index}`]?.labels.nodes.map((label) => label.name) ?? []);
}
