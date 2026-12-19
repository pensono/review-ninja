import type {
  ApiError,
  CompareResult,
  FileContent,
  InboxSection,
  InboxSectionId,
  MergeOptions,
  PreviewPage,
  PullAction,
  PullDetail,
  PullLabel,
  PullRef,
  PullSummary,
  PullTags,
  ReviewerCandidate,
  Viewer,
} from "@/lib/github/types";
import type { DefinitionResult, SymbolToken } from "@/lib/definition";
import type { FxAnswer, McpInspection, McpOAuthStartResult, McpRequest, McpServer } from "@/lib/mcp-preview";
import type { SearchQuery, SearchResults } from "@/lib/search";
import {
  fileSideParam,
  shownParams,
  type CursorSession,
  type FileSide,
  type SessionChanges,
  type SessionShown,
  type StageRequest,
} from "@/lib/sessions";
import type { SuggestionKind } from "@/lib/suggestions";
import type { DirectoryEntry } from "@/lib/tree";

/** A failed call to this app's own API. `status` mirrors the HTTP status. */
export class ApiFailure extends Error {
  constructor(
    message: string,
    readonly status: number,
  ) {
    super(message);
    this.name = "ApiFailure";
  }
}

async function request<T>(path: string, init?: RequestInit): Promise<T> {
  let res: Response;
  try {
    res = await fetch(path, init);
  } catch {
    throw new ApiFailure("Could not reach the server", 0);
  }
  if (!res.ok) {
    const body = (await res.json().catch(() => null)) as ApiError | null;
    throw new ApiFailure(body?.error ?? `Request failed (${res.status})`, res.status);
  }
  return (await res.json()) as T;
}

function json(method: string, body: unknown): RequestInit {
  return { method, headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) };
}

/** A change already shows as made; one that won't arrive should be taken back soon, not when the browser gives up. */
function change(body: unknown): RequestInit {
  return { ...json("POST", body), signal: AbortSignal.timeout(20_000) };
}

function pullPath(ref: PullRef): string {
  return `/api/pulls/${ref.owner}/${ref.repo}/${ref.number}`;
}

export type GitHubLoginMethod = "auto" | "cli" | "token" | "env";

export interface DetectedGitHubLogins {
  hasEnvToken: boolean;
  cliInstalled: boolean;
  cliAuthenticated: boolean;
  hasCookieToken: boolean;
  autoMethod: Exclude<GitHubLoginMethod, "auto"> | null;
  autoLabel: string;
}

export interface Session {
  viewer: Viewer;
  /** `env` or `cli` means the server resolved the token automatically; `cookie` is a pasted PAT. */
  source: "cookie" | "env" | "cli";
  method?: GitHubLoginMethod;
  detected?: DetectedGitHubLogins;
}

export const api = {
  mcpServers: (sessionId: string | null, signal: AbortSignal) =>
    request<McpServer[]>("/api/preview/mcp", { ...json("POST", { sessionId, action: "list" }), signal }),
  mcpPreview: (sessionId: string | null, action: Exclude<McpRequest, { action: "list" }>, signal: AbortSignal) =>
    request<McpInspection | FxAnswer | McpOAuthStartResult | { ok: true }>("/api/preview/mcp", {
      ...json("POST", { sessionId, ...action }),
      signal,
    }),
  session: (refresh = false) => request<Session>(refresh ? "/api/session?refresh=1" : "/api/session"),
  signIn: (token: string, method?: GitHubLoginMethod) =>
    request<Session>("/api/session", json("POST", method ? { token, method } : { token })),
  setGitHubLoginMethod: (method: GitHubLoginMethod) => request<Session>("/api/session", json("PATCH", { method })),
  signOut: () => request<{ signedOut: boolean }>("/api/session", { method: "DELETE" }),
  /** `params` carries a custom section's rules. */
  inboxSection: (search: InboxSectionId | "custom", params: string) =>
    request<InboxSection>(`/api/inbox/${search}${params ? `?${params}` : ""}`),
  /** Runs one triage list query against GitHub. */
  triageList: (params: string) => request<InboxSection>(`/api/triage${params ? `?${params}` : ""}`),
  /** Pull requests by node id, leaving out any GitHub cannot find. */
  summaries: (ids: string[]) =>
    request<PullSummary[]>(`/api/pulls?${new URLSearchParams(ids.map((id) => ["id", id]))}`),
  pull: (ref: PullRef) => request<PullDetail>(pullPath(ref)),
  /** The tags for a pull request with `head` now, asking only whether each of `tags` changed. */
  pullTags: (ref: PullRef, head: string, tags: PullTags) => {
    const params = new URLSearchParams({ head });
    for (const [name, tag] of Object.entries(tags)) if (tag) params.set(name, tag);
    return request<PullTags>(`${pullPath(ref)}/tags?${params}`);
  },
  /** A tag that changes with each new notification, and the fewest seconds to wait before asking again. */
  notificationsTag: (etag: string | null) =>
    request<{ etag: string | null; pollInterval: number | null }>(
      `/api/notifications${etag ? `?${new URLSearchParams({ etag })}` : ""}`,
    ),
  /** File text at `sha`, or before the pull request when `base` is given. */
  file: (ref: PullRef, path: string, sha: string, base?: string) => {
    const query = new URLSearchParams({ path, sha });
    if (base) query.set("base", base);
    return request<FileContent>(`${pullPath(ref)}/file?${query}`);
  },
  /** The files changed by the commits after `base` up to and including `head`. */
  compare: (ref: PullRef, base: string, head: string) =>
    request<CompareResult>(`${pullPath(ref)}/compare?${new URLSearchParams({ base, head })}`),
  filesBatch: (ref: PullRef, sha: string, paths: string[]) =>
    request<Record<string, FileContent>>(`${pullPath(ref)}/file`, change({ sha, paths })),
  directoryEntries: (ref: PullRef, path: string, sha: string) =>
    request<DirectoryEntry[]>(`${pullPath(ref)}/tree?${new URLSearchParams({ path, sha })}`),
  act: (ref: PullRef, action: PullAction) =>
    request<{ ok: true }>(`${pullPath(ref)}/actions`, change(action)),
  uploadAttachment: (ref: PullRef, file: File) => {
    const body = new FormData();
    body.append("file", file, file.name || "screenshot.png");
    return request<{ url: string }>(`${pullPath(ref)}/attachments`, {
      method: "POST",
      body,
      signal: AbortSignal.timeout(60_000),
    });
  },
  reviewerCandidates: (ref: PullRef) => request<ReviewerCandidate[]>(`${pullPath(ref)}/reviewers`),
  searchGitHubUsers: (ref: PullRef, query: string) =>
    request<ReviewerCandidate[]>(`${pullPath(ref)}/reviewers?${new URLSearchParams({ global: "1", q: query })}`),
  mergeOptions: (ref: PullRef) => request<MergeOptions>(`${pullPath(ref)}/merge-options`),
  /** Searches the whole repository at `sha`. */
  search: (ref: PullRef, sha: string, query: SearchQuery, context: number) => {
    const params = new URLSearchParams({ sha, q: query.text, context: String(context) });
    if (query.matchCase) params.set("case", "1");
    if (query.wholeWord) params.set("word", "1");
    if (query.regex) params.set("regex", "1");
    return request<SearchResults>(`${pullPath(ref)}/search?${params}`);
  },
  /** Resolves Go-to-Definition candidates at `sha`. */
  definition: (
    ref: PullRef,
    sha: string,
    token: SymbolToken,
    currentPath: string,
    currentLine: number | null,
    signal?: AbortSignal,
  ) => {
    const params = new URLSearchParams({ sha, symbol: token.name, path: currentPath });
    if (currentLine !== null) params.set("line", String(currentLine));
    if (token.qualifier) params.set("qualifier", token.qualifier);
    if (token.isMemberAccess) params.set("member", "1");
    if (token.isImportPath) params.set("import", "1");
    return request<DefinitionResult>(`${pullPath(ref)}/definition?${params}`, { signal });
  },
  /** Candidates for a custom section's rule; `query` narrows people, `repos` scopes people and labels. */
  suggestions: (kind: "repos", query: string, repos: readonly string[]) =>
    request<string[]>(`/api/suggestions/${kind}?${new URLSearchParams({ q: query, repos: repos.join(",") })}`),
  /** Label candidates (with GitHub hex colors) defined in `repos`. */
  labelSuggestions: (repos: readonly string[]) =>
    request<PullLabel[]>(`/api/suggestions/labels?${new URLSearchParams({ repos: repos.join(",") })}`),
  /** People candidates (team/org members, repo participants, or GitHub user search) unified on `ReviewerCandidate`. */
  peopleSuggestions: (query: string, repos: readonly string[]) =>
    request<ReviewerCandidate[]>(
      `/api/suggestions/people?${new URLSearchParams({ q: query, repos: repos.join(",") })}`,
    ),
  /** Pull requests matching a number or a few words in `repos`, those in `current` first. */
  goto: (text: string, repos: readonly string[], current: string | null) => {
    const params = new URLSearchParams([["q", text], ...repos.map((repo) => ["repo", repo])]);
    if (current) params.set("current", current);
    return request<PullSummary[]>(`/api/goto?${params}`);
  },
  /** Live `portless` dev servers running locally for a branch or checkout folder. */
  portlessPages: (query: {
    folder?: string | null;
    repo?: string | null;
    repos?: readonly string[];
    branch?: string | null;
  }) => {
    const params = new URLSearchParams();
    if (query.folder) params.set("folder", query.folder);
    const allRepos = [...(query.repos ?? []), ...(query.repo ? [query.repo] : [])];
    for (const r of new Set(allRepos.filter(Boolean))) params.append("repo", r);
    if (query.branch) params.set("branch", query.branch);
    return request<{ pages: PreviewPage[] }>(`/api/portless?${params}`);
  },
  /** The sessions pinned in Cursor on this computer. */
  sessions: () => request<CursorSession[]>("/api/sessions"),
  /** The pinned session working on a branch, in a checkout with a remote for one of `repos`. */
  sessionForPull: (branch: string, repos: string[]) =>
    request<{ id: string | null }>(`/api/sessions/for-pull?${new URLSearchParams({ branch, repos: repos.join(",") })}`),
  sessionChanges: (id: string, shown: SessionShown, pushedHead?: string) =>
    request<SessionChanges>(`/api/sessions/${id}/changes?${new URLSearchParams(shownParams(shown, pushedHead))}`),
  sessionFile: (id: string, path: string, side: FileSide) => {
    const query = new URLSearchParams({ path, side: fileSideParam(side) });
    return request<FileContent>(`/api/sessions/${id}/file?${query}`);
  },
  sessionDirectoryEntries: (id: string, path: string, side: FileSide) => {
    const query = new URLSearchParams({ path, side: fileSideParam(side) });
    return request<DirectoryEntry[]>(`/api/sessions/${id}/tree?${query}`);
  },
  /** Searches tracked and untracked non-ignored files in a pinned local session's checkout. */
  sessionSearch: (id: string, query: SearchQuery, context: number, signal?: AbortSignal) => {
    const params = new URLSearchParams({ q: query.text, context: String(context) });
    if (query.matchCase) params.set("case", "1");
    if (query.wholeWord) params.set("word", "1");
    if (query.regex) params.set("regex", "1");
    return request<SearchResults>(`/api/sessions/${id}/search?${params}`, { signal });
  },
  /** Resolves Go-to-Definition candidates in a pinned local session's checkout. */
  sessionDefinition: (
    id: string,
    token: SymbolToken,
    currentPath: string,
    currentLine: number | null,
    signal?: AbortSignal,
  ) => {
    const params = new URLSearchParams({ symbol: token.name, path: currentPath });
    if (currentLine !== null) params.set("line", String(currentLine));
    if (token.qualifier) params.set("qualifier", token.qualifier);
    if (token.isMemberAccess) params.set("member", "1");
    if (token.isImportPath) params.set("import", "1");
    return request<DefinitionResult>(`/api/sessions/${id}/definition?${params}`, { signal });
  },
  stage: (id: string, body: StageRequest) => request<{ ok: true }>(`/api/sessions/${id}/stage`, change(body)),
};

export const keys = {
  session: ["session"] as const,
  /** Prefix shared by every inbox section, for invalidating them together. */
  inbox: ["inbox"] as const,
  inboxSection: (id: string, params: string) => ["inbox", id, params] as const,
  triage: ["triage"] as const,
  triageList: (params: string) => ["triage", params] as const,
  savedPulls: (ids: string[]) => ["inbox", "saved", ids] as const,
  pull: (ref: PullRef) => ["pull", ref.owner, ref.repo, ref.number] as const,
  pullTags: (ref: PullRef) => ["pull-tags", ref.owner, ref.repo, ref.number] as const,
  notifications: ["notifications"] as const,
  file: (ref: PullRef, path: string, sha: string, base?: string) =>
    ["file", ref.owner, ref.repo, sha, base ?? "", path] as const,
  directory: (ref: PullRef, path: string, sha: string) =>
    ["directory", ref.owner, ref.repo, sha, path] as const,
  compare: (ref: PullRef, base: string, head: string) => ["compare", ref.owner, ref.repo, base, head] as const,
  mergeOptions: (ref: PullRef) => ["merge-options", ref.owner, ref.repo, ref.number] as const,
  search: (ref: PullRef, sha: string, query: SearchQuery, context: number) =>
    ["search", ref.owner, ref.repo, sha, query, context] as const,
  suggestions: (kind: SuggestionKind, query: string, repos: readonly string[]) =>
    ["suggestions", kind, query, repos] as const,
  goto: (text: string, repos: readonly string[], current: string | null) => ["goto", text, repos, current] as const,
  sessions: ["sessions"] as const,
  sessionForPull: (branch: string, repos: string[]) => ["sessions", "for-pull", branch, ...repos] as const,
  /** Prefix shared by everything shown of a session's changes, for updating them together. */
  sessionChanges: (id: string) => ["sessions", id, "changes"] as const,
  sessionChangesIn: (id: string, shown: SessionShown, pushedHead?: string) =>
    ["sessions", id, "changes", shownParams(shown, pushedHead)] as const,
  sessionFile: (id: string, path: string, side: string, version: string) =>
    ["sessions", id, "file", side, path, version] as const,
  sessionDirectory: (id: string, path: string, side: string) =>
    ["sessions", id, "directory", side, path] as const,
  sessionSearch: (id: string, query: SearchQuery, context: number) =>
    ["sessions", id, "search", query, context] as const,
};
