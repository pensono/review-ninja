/** What puts a pull request in the High Priority section. Any one rule is enough. */
export interface PriorityRules {
  /** Your review was requested by name, not through a team. */
  requestedByName: boolean;
  /** Logins whose open pull requests all count, drafts included. */
  people: string[];
  /** `owner/repo` names whose pull requests waiting for your review count. */
  repos: string[];
  /** Labels that make a pull request waiting for your review count. */
  labels: string[];
  /** Any GitHub search, for whatever the rules above cannot say. */
  query: string;
}

export const DEFAULT_PRIORITY: PriorityRules = {
  requestedByName: false,
  people: [],
  repos: [],
  labels: [],
  query: "",
};

const BASE = "is:pr is:open archived:false";
const WAITING = `${BASE} review-requested:@me`;
const SORT = "sort:updated-desc";

export function hasPriorityRules(rules: PriorityRules): boolean {
  return (
    rules.requestedByName ||
    rules.people.length > 0 ||
    rules.repos.length > 0 ||
    rules.labels.length > 0 ||
    rules.query.trim() !== ""
  );
}

/**
 * One GitHub search per rule; a pull request matching any of them is high priority.
 * Each person gets a search of their own, as repeated `author:` qualifiers do not
 * reliably mean "any of".
 */
export function priorityQueries(rules: PriorityRules): string[] {
  const queries: string[] = [];
  if (rules.requestedByName) queries.push(`${BASE} user-review-requested:@me ${SORT}`);
  for (const person of rules.people) queries.push(`${BASE} author:${person} ${SORT}`);
  if (rules.repos.length > 0) {
    queries.push(`${WAITING} ${rules.repos.map((repo) => `repo:${repo}`).join(" ")} ${SORT}`);
  }
  if (rules.labels.length > 0) {
    queries.push(`${WAITING} label:${rules.labels.map((label) => `"${label}"`).join(",")} ${SORT}`);
  }
  const query = rules.query.trim();
  if (query) queries.push(`${BASE} ${query}${/\bsort:/.test(query) ? "" : ` ${SORT}`}`);
  return queries;
}

/** Logins from text such as "@alice, bob". */
export function parsePeople(text: string): string[] {
  return unique(
    text
      .split(/[\s,]+/)
      .map((word) => word.replace(/^@/, ""))
      .filter((word) => /^[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?(?:\[bot\])?$/.test(word)),
  );
}

/** `owner/repo` names from text, ignoring anything else. */
export function parseRepos(text: string): string[] {
  return unique(text.split(/[\s,]+/).filter((word) => /^[\w.-]+\/[\w.-]+$/.test(word)));
}

/** Labels from comma-separated text; a label may contain spaces but not quotes. */
export function parseLabels(text: string): string[] {
  return unique(
    text
      .split(",")
      .map((label) => label.replace(/"/g, "").trim())
      .filter(Boolean),
  );
}

function unique(values: string[]): string[] {
  return [...new Set(values)];
}

/**
 * Several searches' results as one list: each pull request once, the most recently
 * updated first. The total is a lower bound when a search had more than it returned.
 */
export function mergeSearches<T extends { id: string; updatedAt: string }>(
  results: readonly { total: number; pulls: readonly T[] }[],
  limit: number,
): { total: number; pulls: T[] } {
  const byId = new Map<string, T>();
  for (const result of results) for (const pull of result.pulls) byId.set(pull.id, pull);
  const pulls = [...byId.values()].sort((a, b) => b.updatedAt.localeCompare(a.updatedAt));
  const total = Math.max(pulls.length, ...results.map((result) => result.total));
  return { total, pulls: pulls.slice(0, limit) };
}

/** The rules as URL parameters, for the inbox route. */
export function priorityParams(rules: PriorityRules): URLSearchParams {
  const params = new URLSearchParams();
  if (rules.requestedByName) params.set("byName", "1");
  for (const person of rules.people) params.append("person", person);
  for (const repo of rules.repos) params.append("repo", repo);
  for (const label of rules.labels) params.append("label", label);
  if (rules.query.trim()) params.set("q", rules.query.trim());
  return params;
}

export function priorityFromParams(params: URLSearchParams): PriorityRules {
  return {
    requestedByName: params.get("byName") === "1",
    people: parsePeople(params.getAll("person").join(",")),
    repos: parseRepos(params.getAll("repo").join(",")),
    labels: parseLabels(params.getAll("label").join(",")),
    query: params.get("q") ?? "",
  };
}
