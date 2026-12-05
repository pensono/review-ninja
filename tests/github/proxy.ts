import { createServer, type IncomingMessage, type Server, type ServerResponse } from 'node:http';

import { createEmulator, type Emulator, type SeedConfig } from 'emulate';

import { GITHUB_SEED, populateFixture } from './fixture.ts';
import { createTarGz, type TarFileEntry } from './tar.ts';

export interface EmulatedGitHubServer {
  url: string;
  emulateUrl: string;
  close(): Promise<void>;
}

interface RestUser {
  id: number;
  login: string;
  name?: string | null;
  avatar_url: string;
  type?: string;
}

interface RestRepo {
  id: number;
  node_id: string;
  name: string;
  full_name: string;
  archived?: boolean;
  allow_merge_commit?: boolean;
  allow_squash_merge?: boolean;
  allow_rebase_merge?: boolean;
  allow_auto_merge?: boolean;
  owner: RestUser;
}

interface RestPull {
  id: number;
  node_id: string;
  number: number;
  title: string;
  body: string | null;
  state: 'open' | 'closed';
  draft?: boolean;
  merged?: boolean;
  merged_at?: string | null;
  html_url: string;
  created_at: string;
  updated_at: string;
  user: RestUser | null;
  requested_reviewers?: RestUser[];
  requested_teams?: { name: string; slug: string; avatar_url?: string | null }[];
  base: { ref: string; sha: string; repo?: RestRepo };
  head: { ref: string; sha: string; repo?: RestRepo; user?: RestUser };
}

interface RestCompareFile {
  sha: string;
  filename: string;
  previous_filename?: string;
  status: string;
  additions: number;
  deletions: number;
  changes: number;
  patch?: string;
}

interface RestCompare {
  merge_base_commit: { sha: string };
  files?: RestCompareFile[];
}

interface RestCommit {
  sha: string;
  html_url: string;
  commit: {
    message: string;
    author?: { name?: string; date?: string };
    committer?: { name?: string; date?: string };
  };
  author?: RestUser | null;
  parents?: { sha: string }[];
}

interface RestReview {
  id: number;
  node_id?: string;
  state: string;
  body: string | null;
  commit_id?: string | null;
  submitted_at?: string | null;
  html_url?: string;
  user: RestUser | null;
}

interface RestIssueComment {
  id: number;
  node_id?: string;
  body: string;
  created_at: string;
  updated_at: string;
  html_url: string;
  user: RestUser | null;
}

interface RestCheckRun {
  name: string;
  status: string;
  conclusion: string | null;
  details_url?: string | null;
  html_url?: string | null;
}

interface LocalComment {
  id: string;
  body: string;
  bodyHTML: string;
  createdAt: string;
  state: 'PENDING' | 'SUBMITTED';
  url: string;
  author: { login: string; avatarUrl: string };
  reviewId: string;
}

interface LocalThread {
  id: string;
  pullNodeId: string;
  path: string;
  line: number | null;
  startLine: number | null;
  diffSide: 'LEFT' | 'RIGHT';
  startDiffSide: 'LEFT' | 'RIGHT' | null;
  subjectType: 'LINE' | 'FILE';
  isResolved: boolean;
  commitOid: string;
  comments: LocalComment[];
}

interface PendingReview {
  id: string;
  pullNodeId: string;
  owner: string;
  repo: string;
  number: number;
  authorLogin: string;
  commitOid: string;
}

function isoDate(value: string | null | undefined): string {
  return (value ?? new Date().toISOString()).replace(/\.\d+Z$/, 'Z');
}

function escapeHtml(text: string): string {
  return text
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;');
}

function toBodyHtml(markdown: string | null | undefined): string {
  const trimmed = (markdown ?? '').trim();
  if (!trimmed) return '';
  return `<p>${escapeHtml(trimmed).replace(/\n+/g, '<br/>')}</p>`;
}

function encodePath(filePath: string): string {
  return filePath.split('/').map(encodeURIComponent).join('/');
}

function isBinary(bytes: Uint8Array): boolean {
  const limit = Math.min(bytes.byteLength, 8000);
  for (let i = 0; i < limit; i++) {
    if (bytes[i] === 0) return true;
  }
  return false;
}

async function readBody(req: IncomingMessage): Promise<Buffer> {
  const chunks: Buffer[] = [];
  for await (const chunk of req) {
    chunks.push(typeof chunk === 'string' ? Buffer.from(chunk) : chunk);
  }
  return Buffer.concat(chunks);
}

function sendJson(res: ServerResponse, status: number, body: unknown, extraHeaders: Record<string, string> = {}): void {
  const payload = JSON.stringify(body);
  res.writeHead(status, {
    'Content-Type': 'application/json; charset=utf-8',
    'Content-Length': String(Buffer.byteLength(payload)),
    ...extraHeaders,
  });
  res.end(payload);
}

function extractOperationName(query: string): string | null {
  const match = query.match(/\b(?:query|mutation)\s+([A-Za-z_][A-Za-z0-9_]*)/);
  return match?.[1] ?? null;
}

function mapPullState(pr: RestPull): 'OPEN' | 'CLOSED' | 'MERGED' {
  if (pr.merged || pr.merged_at) return 'MERGED';
  return pr.state === 'open' ? 'OPEN' : 'CLOSED';
}

function mapCheckRollupState(runs: readonly RestCheckRun[]): string | null {
  if (runs.length === 0) return null;
  let pending = false;
  for (const run of runs) {
    const status = (run.status ?? '').toUpperCase();
    const conclusion = run.conclusion ? run.conclusion.toUpperCase() : null;
    if (status !== 'COMPLETED' || !conclusion) {
      pending = true;
      continue;
    }
    if (!['SUCCESS', 'NEUTRAL', 'SKIPPED'].includes(conclusion)) {
      return 'FAILURE';
    }
  }
  return pending ? 'PENDING' : 'SUCCESS';
}

export async function startEmulatedGitHub(options: {
  port?: number;
  hostname?: string;
  seed?: SeedConfig;
  populate?: (emulateUrl: string) => Promise<unknown>;
} = {}): Promise<EmulatedGitHubServer> {
  const hostname = options.hostname ?? '127.0.0.1';
  const port = options.port ?? 0;

  const emulator: Emulator = await createEmulator({
    service: 'github',
    hostname: '127.0.0.1',
    port: 0,
    seed: options.seed ?? GITHUB_SEED,
  });

  if (options.populate) {
    await options.populate(emulator.url);
  } else {
    await populateFixture(emulator.url);
  }

  let proxyUrl = '';
  let nextLocalId = 1;
  const viewedFiles = new Map<string, Map<string, 'VIEWED' | 'UNVIEWED'>>();
  const pendingReviews = new Map<string, PendingReview>();
  const threads = new Map<string, LocalThread>();
  const autoMerge = new Map<string, { mergeMethod: string; enabledBy: string }>();
  const pullRefByNodeId = new Map<string, { owner: string; repo: string; number: number }>();

  const rewriteUrl = (url: string | null | undefined): string => {
    if (!url) return `${proxyUrl}/avatars/u/ghost`;
    return url.startsWith(emulator.url) ? `${proxyUrl}${url.slice(emulator.url.length)}` : url;
  };

  const toActor = (user: RestUser | null | undefined) =>
    user ? { login: user.login, avatarUrl: rewriteUrl(user.avatar_url) } : null;

  const toAuthor = (user: RestUser | null | undefined) =>
    user
      ? {
          __typename: user.type === 'Bot' ? 'Bot' : 'User',
          login: user.login,
          avatarUrl: rewriteUrl(user.avatar_url),
        }
      : null;

  const emulateFetch = async (
    authHeader: string | undefined,
    path: string,
    init: RequestInit = {},
  ): Promise<Response> => {
    const headers: Record<string, string> = {
      Accept: 'application/vnd.github+json',
      ...(authHeader ? { Authorization: authHeader } : {}),
      ...(init.headers as Record<string, string> | undefined),
    };
    return fetch(`${emulator.url}${path}`, { ...init, headers });
  };

  const emulateJson = async <T>(
    authHeader: string | undefined,
    path: string,
    init: RequestInit = {},
  ): Promise<{ ok: true; status: number; data: T } | { ok: false; status: number; message: string }> => {
    const res = await emulateFetch(authHeader, path, init);
    if (!res.ok) {
      let message = res.statusText || `HTTP ${res.status}`;
      try {
        const err = (await res.json()) as { message?: string };
        if (err.message) message = err.message;
      } catch {
        // Ignore non-JSON error bodies.
      }
      return { ok: false, status: res.status, message };
    }
    if (res.status === 204) return { ok: true, status: 204, data: undefined as T };
    return { ok: true, status: res.status, data: (await res.json()) as T };
  };

  async function listAccessibleRepos(authHeader: string | undefined): Promise<RestRepo[]> {
    const seen = new Map<string, RestRepo>();
    const own = await emulateJson<RestRepo[]>(authHeader, '/user/repos?per_page=100');
    if (own.ok) {
      for (const r of own.data) seen.set(r.full_name, r);
    }
    const orgs = await emulateJson<{ login: string }[]>(authHeader, '/user/orgs?per_page=100');
    if (orgs.ok) {
      for (const org of orgs.data) {
        const orgRepos = await emulateJson<{ items: RestRepo[] }>(
          authHeader,
          `/search/repositories?q=${encodeURIComponent(`org:${org.login}`)}&per_page=100`,
        );
        if (orgRepos.ok) {
          for (const r of orgRepos.data.items) seen.set(r.full_name, r);
        }
      }
    }
    return [...seen.values()];
  }

  async function buildPullSummary(
    authHeader: string | undefined,
    owner: string,
    repoName: string,
    pr: RestPull,
  ) {
    pullRefByNodeId.set(pr.node_id, { owner, repo: repoName, number: pr.number });
    const [commitsRes, reviewsRes, checksRes] = await Promise.all([
      emulateJson<RestCommit[]>(authHeader, `/repos/${owner}/${repoName}/pulls/${pr.number}/commits?per_page=100`),
      emulateJson<RestReview[]>(authHeader, `/repos/${owner}/${repoName}/pulls/${pr.number}/reviews?per_page=100`),
      emulateJson<{ check_runs: RestCheckRun[] }>(
        authHeader,
        `/repos/${owner}/${repoName}/commits/${pr.head.sha}/check-runs?per_page=100`,
      ),
    ]);
    const commits = commitsRes.ok ? commitsRes.data : [];
    const reviews = reviewsRes.ok ? reviewsRes.data : [];
    const checkRuns = checksRes.ok ? checksRes.data.check_runs : [];

    const latestByAuthor = new Map<string, string>();
    for (const r of reviews) {
      if (r.user?.login && (r.state === 'APPROVED' || r.state === 'CHANGES_REQUESTED')) {
        latestByAuthor.set(r.user.login, r.state);
      }
    }
    const reviewDecision = [...latestByAuthor.values()].includes('CHANGES_REQUESTED')
      ? 'CHANGES_REQUESTED'
      : [...latestByAuthor.values()].includes('APPROVED')
        ? 'APPROVED'
        : null;

    const rollupState = mapCheckRollupState(checkRuns);
    const prThreads = [...threads.values()].filter((t) => t.pullNodeId === pr.node_id);

    return {
      id: pr.node_id,
      number: pr.number,
      title: pr.title,
      url: rewriteUrl(pr.html_url),
      state: mapPullState(pr),
      isDraft: Boolean(pr.draft),
      viewerCanUpdate: true,
      createdAt: isoDate(pr.created_at),
      updatedAt: isoDate(pr.updated_at),
      headRefName: pr.head.ref,
      reviewDecision,
      author: toActor(pr.user),
      repository: { name: repoName, owner: { login: owner } },
      commits: {
        totalCount: commits.length,
        nodes: [
          {
            commit: {
              statusCheckRollup: rollupState ? { state: rollupState } : null,
            },
          },
        ],
      },
      summaryThreads: {
        nodes: prThreads.map((t) => ({ isResolved: t.isResolved })),
      },
      _commits: commits,
      _reviews: reviews,
      _checkRuns: checkRuns,
    };
  }

  function formatThreadForGraphQL(t: LocalThread, viewerLogin: string) {
    const first = t.comments[0];
    return {
      id: t.id,
      path: t.path,
      line: t.line,
      startLine: t.startLine,
      originalLine: t.line,
      originalStartLine: t.startLine,
      diffSide: t.diffSide,
      startDiffSide: t.startDiffSide,
      subjectType: t.subjectType,
      isResolved: t.isResolved,
      isOutdated: false,
      viewerCanReply: true,
      viewerCanResolve: !t.isResolved,
      viewerCanUnresolve: t.isResolved,
      first: {
        nodes: first
          ? [
              {
                diffHunk: '',
                originalCommit: { oid: t.commitOid },
                pullRequestReview: { submittedAt: first.createdAt, commit: { oid: t.commitOid } },
              },
            ]
          : [],
      },
      comments: {
        nodes: t.comments.map((c) => ({
          id: c.id,
          body: c.body,
          bodyHTML: c.bodyHTML,
          createdAt: c.createdAt,
          state: c.state,
          url: c.url,
          viewerCanDelete: c.author.login === viewerLogin,
          author: c.author,
        })),
      },
    };
  }

  async function handlePullFiles(
    authHeader: string | undefined,
    owner: string,
    repo: string,
    number: number,
    searchParams: URLSearchParams,
    res: ServerResponse,
  ): Promise<void> {
    const prRes = await emulateJson<RestPull>(authHeader, `/repos/${owner}/${repo}/pulls/${number}`);
    if (!prRes.ok) {
      sendJson(res, prRes.status, { message: prRes.message });
      return;
    }
    const pr = prRes.data;
    const compareRes = await emulateJson<RestCompare>(
      authHeader,
      `/repos/${owner}/${repo}/compare/${pr.base.sha}...${pr.head.sha}`,
    );
    const allFiles = compareRes.ok ? (compareRes.data.files ?? []) : [];
    const page = Math.max(1, Number(searchParams.get('page') ?? '1') || 1);
    const perPage = Math.max(1, Math.min(100, Number(searchParams.get('per_page') ?? '30') || 30));
    const start = (page - 1) * perPage;
    sendJson(res, 200, allFiles.slice(start, start + perPage));
  }

  async function handleTarball(
    authHeader: string | undefined,
    owner: string,
    repo: string,
    ref: string,
    res: ServerResponse,
  ): Promise<void> {
    const treeRes = await emulateJson<{
      sha: string;
      tree: { path: string; type: string; sha: string }[];
    }>(authHeader, `/repos/${owner}/${repo}/git/trees/${encodeURIComponent(ref)}?recursive=1`);
    if (!treeRes.ok) {
      sendJson(res, treeRes.status, { message: treeRes.message });
      return;
    }
    const blobs = treeRes.data.tree.filter((item) => item.type === 'blob');
    const entries: TarFileEntry[] = [];
    for (const item of blobs) {
      const blobRes = await emulateJson<{ content: string; encoding: string }>(
        authHeader,
        `/repos/${owner}/${repo}/git/blobs/${item.sha}`,
      );
      if (!blobRes.ok) continue;
      const data =
        blobRes.data.encoding === 'base64'
          ? Buffer.from(blobRes.data.content.replace(/\s+/g, ''), 'base64')
          : Buffer.from(blobRes.data.content, 'utf8');
      entries.push({ path: item.path, data });
    }
    const archive = createTarGz(`${owner}-${repo}-${ref.slice(0, 7)}`, entries);
    res.writeHead(200, {
      'Content-Type': 'application/gzip',
      'Content-Length': String(archive.byteLength),
    });
    res.end(archive);
  }

  async function handleGraphQL(
    authHeader: string | undefined,
    rawBody: Buffer,
    res: ServerResponse,
  ): Promise<void> {
    // Verify token against emulate's /user first.
    const viewerRes = await emulateJson<RestUser>(authHeader, '/user');
    if (!viewerRes.ok) {
      sendJson(res, viewerRes.status, { message: viewerRes.message });
      return;
    }
    const viewer = viewerRes.data;

    let payload: { query?: string; variables?: Record<string, unknown> };
    try {
      payload = JSON.parse(rawBody.toString('utf8')) as { query?: string; variables?: Record<string, unknown> };
    } catch {
      sendJson(res, 400, { message: 'Invalid GraphQL JSON payload' });
      return;
    }

    const query = payload.query ?? '';
    const variables = payload.variables ?? {};
    const op = extractOperationName(query);

    const gqlOk = (data: unknown) => sendJson(res, 200, { data });
    const gqlErr = (message: string, type = 'UNPROCESSABLE') =>
      sendJson(res, 200, { errors: [{ message, type }] });

    // Viewer
    if (op === 'Viewer') {
      gqlOk({
        viewer: {
          login: viewer.login,
          name: viewer.name ?? null,
          avatarUrl: rewriteUrl(viewer.avatar_url),
        },
      });
      return;
    }

    // Pull detail
    if (op === 'Pull') {
      const owner = String(variables.owner ?? '');
      const repoName = String(variables.repo ?? '');
      const number = Number(variables.number ?? 0);
      const prRes = await emulateJson<RestPull>(authHeader, `/repos/${owner}/${repoName}/pulls/${number}`);
      if (!prRes.ok) {
        if (prRes.status === 404) {
          gqlOk({ repository: { pullRequest: null } });
        } else {
          gqlErr(prRes.message, prRes.status === 403 ? 'FORBIDDEN' : 'NOT_FOUND');
        }
        return;
      }
      const pr = prRes.data;
      const [summary, compareRes, issueCommentsRes] = await Promise.all([
        buildPullSummary(authHeader, owner, repoName, pr),
        emulateJson<RestCompare>(authHeader, `/repos/${owner}/${repoName}/compare/${pr.base.sha}...${pr.head.sha}`),
        emulateJson<RestIssueComment[]>(
          authHeader,
          `/repos/${owner}/${repoName}/issues/${number}/comments?per_page=100`,
        ),
      ]);

      const files = compareRes.ok ? (compareRes.data.files ?? []) : [];
      const additions = files.reduce((sum, f) => sum + (f.additions ?? 0), 0);
      const deletions = files.reduce((sum, f) => sum + (f.deletions ?? 0), 0);
      const prViewed = viewedFiles.get(pr.node_id) ?? new Map<string, 'VIEWED' | 'UNVIEWED'>();

      const prThreads = [...threads.values()].filter((t) => t.pullNodeId === pr.node_id);
      const prPending = [...pendingReviews.values()].filter((r) => r.pullNodeId === pr.node_id);
      const submittedReviews = summary._reviews.filter((r) => r.state !== 'PENDING');

      const latestByReviewer = new Map<string, RestReview>();
      for (const r of submittedReviews) {
        if (r.user?.login) latestByReviewer.set(r.user.login, r);
      }
      const viewerLatest = latestByReviewer.get(viewer.login);

      const timelineNodes = summary._commits.map((c) => ({
        __typename: 'PullRequestCommit',
        id: `PRC_${c.sha}`,
        url: c.html_url,
        commit: {
          oid: c.sha,
          abbreviatedOid: c.sha.slice(0, 7),
          messageHeadline: (c.commit.message ?? '').split('\n')[0] ?? '',
          committedDate: isoDate(c.commit.committer?.date ?? c.commit.author?.date ?? pr.created_at),
          parents: { nodes: (c.parents ?? []).slice(0, 1).map((p) => ({ oid: p.sha })) },
          author: {
            name: c.commit.author?.name ?? c.author?.login ?? null,
            user: toActor(c.author),
          },
        },
      }));

      const checkContexts = summary._checkRuns.map((run) => ({
        __typename: 'CheckRun',
        name: run.name,
        status: (run.status ?? 'QUEUED').toUpperCase(),
        conclusion: run.conclusion ? run.conclusion.toUpperCase() : null,
        detailsUrl: rewriteUrl(run.details_url ?? run.html_url ?? null),
      }));

      const reviewRequests = [
        ...(pr.requested_reviewers ?? []).map((u) => ({
          requestedReviewer: toAuthor(u),
        })),
        ...(pr.requested_teams ?? []).map((t) => ({
          requestedReviewer: {
            __typename: 'Team',
            name: t.name,
            slug: t.slug,
            avatarUrl: t.avatar_url ? rewriteUrl(t.avatar_url) : null,
          },
        })),
      ];

      const { _commits, _reviews, _checkRuns, ...summaryFields } = summary;
      void _commits;
      void _reviews;
      void _checkRuns;

      gqlOk({
        repository: {
          pullRequest: {
            ...summaryFields,
            additions,
            deletions,
            changedFiles: files.length,
            body: pr.body ?? '',
            bodyHTML: toBodyHtml(pr.body),
            baseRefName: pr.base.ref,
            baseRefOid: pr.base.sha,
            headRefName: pr.head.ref,
            headRefOid: pr.head.sha,
            isCrossRepository: false,
            headRepositoryOwner: { login: owner },
            viewerDidAuthor: pr.user?.login === viewer.login,
            pendingReviews: {
              nodes: prPending.map((r) => ({
                id: r.id,
                viewerDidAuthor: r.authorLogin === viewer.login,
              })),
            },
            viewerLatestReview: viewerLatest ? { state: viewerLatest.state.toUpperCase() } : null,
            files: {
              pageInfo: { hasNextPage: false, endCursor: null },
              nodes: files.map((f) => ({
                path: f.filename,
                viewerViewedState: prViewed.get(f.filename) ?? 'UNVIEWED',
              })),
            },
            reviewThreads: {
              pageInfo: { hasNextPage: false, endCursor: null },
              nodes: prThreads.map((t) => formatThreadForGraphQL(t, viewer.login)),
            },
            reviews: {
              nodes: submittedReviews.map((r) => ({
                id: r.node_id ?? `PRR_${r.id}`,
                state: r.state.toUpperCase(),
                viewerDidAuthor: r.user?.login === viewer.login,
                commit: r.commit_id ? { oid: r.commit_id } : { oid: pr.head.sha },
                body: r.body ?? '',
                bodyHTML: toBodyHtml(r.body),
                submittedAt: isoDate(r.submitted_at ?? pr.updated_at),
                url: r.html_url ?? pr.html_url,
                isMinimized: false,
                minimizedReason: null,
                comments: { totalCount: 0, nodes: [] },
                author: toAuthor(r.user),
              })),
            },
            latestReviews: {
              nodes: [...latestByReviewer.values()].map((r) => ({
                state: r.state.toUpperCase(),
                commit: r.commit_id ? { oid: r.commit_id } : { oid: pr.head.sha },
                author: toAuthor(r.user),
              })),
            },
            reviewRequests: { nodes: reviewRequests },
            comments: {
              nodes: (issueCommentsRes.ok ? issueCommentsRes.data : []).map((c) => ({
                id: c.node_id ?? `IC_${c.id}`,
                body: c.body,
                bodyHTML: toBodyHtml(c.body),
                createdAt: isoDate(c.created_at),
                updatedAt: isoDate(c.updated_at),
                url: c.html_url,
                isMinimized: false,
                minimizedReason: null,
                author: toAuthor(c.user),
              })),
            },
            timelineItems: {
              pageInfo: { hasNextPage: false, endCursor: null },
              nodes: timelineNodes,
            },
            checkCommit: {
              nodes: [
                {
                  commit: {
                    statusCheckRollup: checkContexts.length > 0 ? { contexts: { nodes: checkContexts } } : null,
                  },
                },
              ],
            },
          },
        },
      });
      return;
    }

    // Batch file blobs
    if (op === 'BatchBlobs') {
      const owner = String(variables.owner ?? '');
      const repoName = String(variables.repo ?? '');
      const repoResult: Record<string, { text: string | null; byteSize: number; isBinary: boolean } | null> = {};

      for (const [key, value] of Object.entries(variables)) {
        const match = /^e(\d+)$/.exec(key);
        if (!match || typeof value !== 'string') continue;
        const alias = `f${match[1]}`;
        const colon = value.indexOf(':');
        if (colon < 0) {
          repoResult[alias] = null;
          continue;
        }
        const sha = value.slice(0, colon);
        const filePath = value.slice(colon + 1);
        const contentRes = await emulateFetch(
          authHeader,
          `/repos/${owner}/${repoName}/contents/${encodePath(filePath)}?ref=${encodeURIComponent(sha)}`,
          { headers: { Accept: 'application/vnd.github.raw+json' } },
        );
        if (!contentRes.ok || contentRes.headers.get('content-type')?.includes('application/json')) {
          repoResult[alias] = null;
          continue;
        }
        const bytes = new Uint8Array(await contentRes.arrayBuffer());
        const binary = isBinary(bytes);
        repoResult[alias] = {
          text: binary ? null : new TextDecoder('utf-8').decode(bytes),
          byteSize: bytes.byteLength,
          isBinary: binary,
        };
      }
      gqlOk({ repository: repoResult });
      return;
    }

    // Directory entries
    if (op === 'DirectoryEntries') {
      const owner = String(variables.owner ?? '');
      const repoName = String(variables.repo ?? '');
      const expr = String(variables.expr ?? '');
      const colon = expr.indexOf(':');
      const sha = colon >= 0 ? expr.slice(0, colon) : expr;
      const dir = (colon >= 0 ? expr.slice(colon + 1) : '').replace(/^\/+|\/+$/g, '');
      const treeRes = await emulateJson<{ tree: { path: string; type: string }[] }>(
        authHeader,
        `/repos/${owner}/${repoName}/git/trees/${encodeURIComponent(sha)}?recursive=1`,
      );
      if (!treeRes.ok) {
        gqlOk({ repository: { object: null } });
        return;
      }
      const prefix = dir ? `${dir}/` : '';
      const entries = treeRes.data.tree
        .filter((item) => {
          if (prefix && !item.path.startsWith(prefix)) return false;
          const rest = item.path.slice(prefix.length);
          return rest.length > 0 && !rest.includes('/');
        })
        .map((item) => ({
          name: item.path.slice(prefix.length),
          type: item.type === 'tree' ? 'tree' : 'blob',
        }));
      gqlOk({ repository: { object: { entries } } });
      return;
    }

    // Inbox search
    if (op === 'InboxSection') {
      const q = String(variables.query ?? '');
      const tokens = q.split(/\s+/).filter(Boolean);
      const repos = await listAccessibleRepos(authHeader);
      const matched: Record<string, unknown>[] = [];

      for (const repo of repos) {
        const repoFilter = tokens.find((t) => t.startsWith('repo:'))?.slice(5);
        if (repoFilter && repo.full_name.toLowerCase() !== repoFilter.toLowerCase()) continue;

        const prsRes = await emulateJson<RestPull[]>(
          authHeader,
          `/repos/${repo.owner.login}/${repo.name}/pulls?state=all&per_page=100`,
        );
        if (!prsRes.ok) continue;

        for (const pr of prsRes.data) {
          const state = mapPullState(pr);
          if (tokens.includes('is:open') && state !== 'OPEN') continue;
          if (tokens.includes('is:closed') && state === 'OPEN') continue;
          if (tokens.includes('is:merged') && state !== 'MERGED') continue;
          if (tokens.includes('is:draft') && !pr.draft) continue;
          if (tokens.includes('-is:draft') && pr.draft) continue;

          const authorLogin = pr.user?.login ?? '';
          if (tokens.includes('author:@me') && authorLogin !== viewer.login) continue;
          if (tokens.includes('-author:@me') && authorLogin === viewer.login) continue;

          const requested = (pr.requested_reviewers ?? []).map((u) => u.login);
          if (tokens.includes('review-requested:@me') && !requested.includes(viewer.login)) continue;

          const summary = await buildPullSummary(authHeader, repo.owner.login, repo.name, pr);
          if (tokens.includes('reviewed-by:@me')) {
            const reviewed = summary._reviews.some((r) => r.user?.login === viewer.login);
            if (!reviewed) continue;
          }

          const freeTerms = tokens.filter((t) => !t.includes(':') && !t.startsWith('-'));
          if (freeTerms.length > 0) {
            const haystack = `${pr.title} #${pr.number} ${repo.full_name}`.toLowerCase();
            if (!freeTerms.every((term) => haystack.includes(term.toLowerCase()))) continue;
          }

          const { _commits, _reviews, _checkRuns, ...fields } = summary;
          void _commits;
          void _reviews;
          void _checkRuns;
          matched.push(fields);
        }
      }

      gqlOk({ search: { issueCount: matched.length, nodes: matched } });
      return;
    }

    // Pull summaries by node IDs
    if (op === 'PullSummaries') {
      const ids = Array.isArray(variables.ids) ? (variables.ids as string[]) : [];
      const nodes: (Record<string, unknown> | null)[] = [];
      for (const id of ids) {
        const ref = pullRefByNodeId.get(id);
        if (!ref) {
          nodes.push(null);
          continue;
        }
        const prRes = await emulateJson<RestPull>(authHeader, `/repos/${ref.owner}/${ref.repo}/pulls/${ref.number}`);
        if (!prRes.ok) {
          nodes.push(null);
          continue;
        }
        const { _commits, _reviews, _checkRuns, ...fields } = await buildPullSummary(
          authHeader,
          ref.owner,
          ref.repo,
          prRes.data,
        );
        void _commits;
        void _reviews;
        void _checkRuns;
        nodes.push(fields);
      }
      gqlOk({ nodes });
      return;
    }

    // ReviewContext
    if (op === 'ReviewContext') {
      const owner = String(variables.owner ?? '');
      const repoName = String(variables.repo ?? '');
      const number = Number(variables.number ?? 0);
      const prRes = await emulateJson<RestPull>(authHeader, `/repos/${owner}/${repoName}/pulls/${number}`);
      if (!prRes.ok) {
        gqlOk({ repository: { pullRequest: null } });
        return;
      }
      const pr = prRes.data;
      pullRefByNodeId.set(pr.node_id, { owner, repo: repoName, number });
      const prPending = [...pendingReviews.values()].filter((r) => r.pullNodeId === pr.node_id);
      gqlOk({
        repository: {
          pullRequest: {
            id: pr.node_id,
            pendingReviews: {
              nodes: prPending.map((r) => ({ id: r.id, viewerDidAuthor: r.authorLogin === viewer.login })),
            },
          },
        },
      });
      return;
    }

    // MergeOptions
    if (op === 'MergeOptions') {
      const owner = String(variables.owner ?? '');
      const repoName = String(variables.repo ?? '');
      const number = Number(variables.number ?? 0);
      const [repoRes, prRes] = await Promise.all([
        emulateJson<RestRepo>(authHeader, `/repos/${owner}/${repoName}`),
        emulateJson<RestPull>(authHeader, `/repos/${owner}/${repoName}/pulls/${number}`),
      ]);
      if (!repoRes.ok || !prRes.ok) {
        gqlOk({ repository: null });
        return;
      }
      const auto = autoMerge.get(prRes.data.node_id) ?? null;
      gqlOk({
        repository: {
          mergeCommitAllowed: repoRes.data.allow_merge_commit ?? true,
          squashMergeAllowed: repoRes.data.allow_squash_merge ?? true,
          rebaseMergeAllowed: repoRes.data.allow_rebase_merge ?? true,
          autoMergeAllowed: repoRes.data.allow_auto_merge ?? false,
          viewerDefaultMergeMethod: 'SQUASH',
          pullRequest: {
            mergeStateStatus: 'CLEAN',
            viewerCanMergeAsAdmin: true,
            viewerCanEnableAutoMerge: false,
            viewerCanDisableAutoMerge: Boolean(auto),
            autoMergeRequest: auto ? { mergeMethod: auto.mergeMethod, enabledBy: { login: auto.enabledBy } } : null,
            baseRef: { rules: { nodes: [] } },
          },
        },
      });
      return;
    }

    // Reviewer candidates & user search
    if (op === 'ReviewerCandidates') {
      const owner = String(variables.owner ?? '');
      const membersRes = await emulateJson<RestUser[]>(authHeader, `/orgs/${encodeURIComponent(owner)}/members?per_page=100`);
      const members = (membersRes.ok ? membersRes.data : [viewer]).map((u) => ({
        login: u.login,
        name: u.name ?? null,
        avatarUrl: rewriteUrl(u.avatar_url),
      }));
      gqlOk({
        repository: {
          owner: membersRes.ok ? { __typename: 'Organization', login: owner } : { __typename: 'User' },
          pullRequest: { suggestedReviewers: [] },
          assignableUsers: { pageInfo: { hasNextPage: false, endCursor: null }, nodes: members },
          mentionableUsers: { pageInfo: { hasNextPage: false, endCursor: null }, nodes: members },
        },
      });
      return;
    }

    if (op === 'RepoOrgTeams') {
      gqlOk({ repository: { owner: { __typename: 'Organization', teams: { nodes: [] } } } });
      return;
    }

    if (op === 'OrgMembersPage') {
      gqlOk({ organization: { membersWithRole: { pageInfo: { hasNextPage: false, endCursor: null }, nodes: [] } } });
      return;
    }

    if (op === 'SearchGitHubUsers') {
      const search = String(variables.search ?? '').replace(/\btype:user\b/g, '').trim().toLowerCase();
      const users = [viewer]
        .filter((u) => !search || u.login.toLowerCase().includes(search))
        .map((u) => ({ login: u.login, name: u.name ?? null, avatarUrl: rewriteUrl(u.avatar_url) }));
      gqlOk({ search: { nodes: users } });
      return;
    }

    // Mutations
    const input = (variables.input ?? {}) as Record<string, unknown>;

    if (op === 'MarkViewed' || op === 'UnmarkViewed') {
      const pullId = String(input.pullRequestId ?? '');
      const filePath = String(input.path ?? '');
      let map = viewedFiles.get(pullId);
      if (!map) {
        map = new Map();
        viewedFiles.set(pullId, map);
      }
      map.set(filePath, op === 'MarkViewed' ? 'VIEWED' : 'UNVIEWED');
      gqlOk({ [op === 'MarkViewed' ? 'markFileAsViewed' : 'unmarkFileAsViewed']: { clientMutationId: null } });
      return;
    }

    if (op === 'ResolveThread' || op === 'UnresolveThread') {
      const threadId = String(input.threadId ?? '');
      const thread = threads.get(threadId);
      if (thread) thread.isResolved = op === 'ResolveThread';
      gqlOk({ [op === 'ResolveThread' ? 'resolveReviewThread' : 'unresolveReviewThread']: { thread: { id: threadId } } });
      return;
    }

    if (op === 'AddComment') {
      const subjectId = String(input.subjectId ?? '');
      const body = String(input.body ?? '');
      const ref = pullRefByNodeId.get(subjectId);
      if (ref) {
        await emulateJson(authHeader, `/repos/${ref.owner}/${ref.repo}/issues/${ref.number}/comments`, {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ body }),
        });
      }
      gqlOk({ addComment: { clientMutationId: null } });
      return;
    }

    if (op === 'CreateReview') {
      const pullId = String(input.pullRequestId ?? '');
      const event = typeof input.event === 'string' ? input.event : null;
      const body = typeof input.body === 'string' ? input.body : '';
      const ref = pullRefByNodeId.get(pullId);
      if (event && ref) {
        const resReview = await emulateJson<RestReview>(
          authHeader,
          `/repos/${ref.owner}/${ref.repo}/pulls/${ref.number}/reviews`,
          {
            method: 'POST',
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify({ event, body }),
          },
        );
        const id = resReview.ok ? (resReview.data.node_id ?? `PRR_${resReview.data.id}`) : `PRR_local_${nextLocalId++}`;
        gqlOk({ addPullRequestReview: { pullRequestReview: { id } } });
        return;
      }
      const id = `PRR_pending_${nextLocalId++}`;
      if (ref) {
        const prRes = await emulateJson<RestPull>(authHeader, `/repos/${ref.owner}/${ref.repo}/pulls/${ref.number}`);
        pendingReviews.set(id, {
          id,
          pullNodeId: pullId,
          owner: ref.owner,
          repo: ref.repo,
          number: ref.number,
          authorLogin: viewer.login,
          commitOid: prRes.ok ? prRes.data.head.sha : '',
        });
      }
      gqlOk({ addPullRequestReview: { pullRequestReview: { id } } });
      return;
    }

    if (op === 'AddThread') {
      const reviewId = String(input.pullRequestReviewId ?? '');
      const pending = pendingReviews.get(reviewId);
      const threadId = `PRRT_${nextLocalId++}`;
      const commentId = `PRRC_${nextLocalId++}`;
      const now = isoDate(new Date().toISOString());
      if (pending) {
        threads.set(threadId, {
          id: threadId,
          pullNodeId: pending.pullNodeId,
          path: String(input.path ?? ''),
          line: typeof input.line === 'number' ? input.line : null,
          startLine: typeof input.startLine === 'number' ? input.startLine : null,
          diffSide: input.side === 'LEFT' ? 'LEFT' : 'RIGHT',
          startDiffSide: input.startSide === 'LEFT' ? 'LEFT' : input.startSide === 'RIGHT' ? 'RIGHT' : null,
          subjectType: input.subjectType === 'FILE' ? 'FILE' : 'LINE',
          isResolved: false,
          commitOid: pending.commitOid,
          comments: [
            {
              id: commentId,
              body: String(input.body ?? ''),
              bodyHTML: toBodyHtml(String(input.body ?? '')),
              createdAt: now,
              state: 'PENDING',
              url: `${proxyUrl}/${pending.owner}/${pending.repo}/pull/${pending.number}#discussion_r${nextLocalId}`,
              author: { login: viewer.login, avatarUrl: rewriteUrl(viewer.avatar_url) },
              reviewId,
            },
          ],
        });
      }
      gqlOk({ addPullRequestReviewThread: { thread: { id: threadId } } });
      return;
    }

    if (op === 'AddReply') {
      const threadId = String(input.pullRequestReviewThreadId ?? '');
      const reviewId = String(input.pullRequestReviewId ?? '');
      const thread = threads.get(threadId);
      const commentId = `PRRC_${nextLocalId++}`;
      if (thread) {
        thread.comments.push({
          id: commentId,
          body: String(input.body ?? ''),
          bodyHTML: toBodyHtml(String(input.body ?? '')),
          createdAt: isoDate(new Date().toISOString()),
          state: pendingReviews.has(reviewId) ? 'PENDING' : 'SUBMITTED',
          url: `${proxyUrl}/#discussion_r${nextLocalId}`,
          author: { login: viewer.login, avatarUrl: rewriteUrl(viewer.avatar_url) },
          reviewId,
        });
      }
      gqlOk({ addPullRequestReviewThreadReply: { comment: { id: commentId } } });
      return;
    }

    if (op === 'SubmitReview') {
      const reviewId = String(input.pullRequestReviewId ?? '');
      const event = String(input.event ?? 'COMMENT');
      const body = typeof input.body === 'string' ? input.body : '';
      const pending = pendingReviews.get(reviewId);
      if (pending) {
        pendingReviews.delete(reviewId);
        for (const thread of threads.values()) {
          for (const comment of thread.comments) {
            if (comment.reviewId === reviewId) comment.state = 'SUBMITTED';
          }
        }
        await emulateJson(authHeader, `/repos/${pending.owner}/${pending.repo}/pulls/${pending.number}/reviews`, {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ event, body }),
        });
      }
      gqlOk({ submitPullRequestReview: { pullRequestReview: { id: reviewId } } });
      return;
    }

    if (op === 'DeleteReview') {
      const reviewId = String(input.pullRequestReviewId ?? '');
      pendingReviews.delete(reviewId);
      for (const [id, thread] of threads) {
        thread.comments = thread.comments.filter((c) => c.reviewId !== reviewId);
        if (thread.comments.length === 0) threads.delete(id);
      }
      gqlOk({ deletePullRequestReview: { pullRequestReview: { id: reviewId } } });
      return;
    }

    if (op === 'DeleteComment') {
      const commentId = String(input.id ?? '');
      for (const [id, thread] of threads) {
        thread.comments = thread.comments.filter((c) => c.id !== commentId);
        if (thread.comments.length === 0) threads.delete(id);
      }
      gqlOk({ deletePullRequestReviewComment: { pullRequestReview: { id: '' } } });
      return;
    }

    if (op === 'ClosePull' || op === 'ReopenPull') {
      const pullId = String(input.pullRequestId ?? '');
      const ref = pullRefByNodeId.get(pullId);
      if (ref) {
        await emulateJson(authHeader, `/repos/${ref.owner}/${ref.repo}/pulls/${ref.number}`, {
          method: 'PATCH',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ state: op === 'ClosePull' ? 'closed' : 'open' }),
        });
      }
      gqlOk({ [op === 'ClosePull' ? 'closePullRequest' : 'reopenPullRequest']: { clientMutationId: null } });
      return;
    }

    if (op === 'ConvertToDraft' || op === 'MarkReady') {
      const pullId = String(input.pullRequestId ?? '');
      const ref = pullRefByNodeId.get(pullId);
      if (ref) {
        await emulateJson(authHeader, `/repos/${ref.owner}/${ref.repo}/pulls/${ref.number}`, {
          method: 'PATCH',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ draft: op === 'ConvertToDraft' }),
        });
      }
      gqlOk({
        [op === 'ConvertToDraft' ? 'convertPullRequestToDraft' : 'markPullRequestReadyForReview']: {
          clientMutationId: null,
        },
      });
      return;
    }

    if (op === 'MergePull') {
      const pullId = String(input.pullRequestId ?? '');
      const ref = pullRefByNodeId.get(pullId);
      if (ref) {
        const method = String(input.mergeMethod ?? 'MERGE').toLowerCase();
        await emulateJson(authHeader, `/repos/${ref.owner}/${ref.repo}/pulls/${ref.number}/merge`, {
          method: 'PUT',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ merge_method: method }),
        });
      }
      gqlOk({ mergePullRequest: { clientMutationId: null } });
      return;
    }

    if (op === 'EnableAutoMerge') {
      const pullId = String(input.pullRequestId ?? '');
      autoMerge.set(pullId, { mergeMethod: String(input.mergeMethod ?? 'SQUASH'), enabledBy: viewer.login });
      gqlOk({ enablePullRequestAutoMerge: { clientMutationId: null } });
      return;
    }

    if (op === 'DisableAutoMerge') {
      const pullId = String(input.pullRequestId ?? '');
      autoMerge.delete(pullId);
      gqlOk({ disablePullRequestAutoMerge: { clientMutationId: null } });
      return;
    }

    // Anonymous suggestion queries (viewer repositories, people, labels)
    if (query.includes('repositories(') && query.includes('nameWithOwner')) {
      const repos = await listAccessibleRepos(authHeader);
      gqlOk({
        viewer: {
          repositories: {
            nodes: repos.map((r) => ({ nameWithOwner: r.full_name, isArchived: Boolean(r.archived) })),
          },
        },
      });
      return;
    }

    if (query.includes('assignableUsers') && query.includes('search(type: USER')) {
      const data: Record<string, unknown> = { search: { nodes: [{ login: viewer.login }] } };
      for (const key of Object.keys(variables)) {
        const m = /^o(\d+)$/.exec(key);
        if (m) data[`r${m[1]}`] = { assignableUsers: { nodes: [{ login: viewer.login }] } };
      }
      gqlOk(data);
      return;
    }

    if (query.includes('labels(first: 100)')) {
      const data: Record<string, unknown> = {};
      for (const key of Object.keys(variables)) {
        const m = /^o(\d+)$/.exec(key);
        if (m) data[`r${m[1]}`] = { labels: { nodes: [] } };
      }
      gqlOk(data);
      return;
    }

    gqlErr(`Unsupported GraphQL operation: ${op ?? 'anonymous'}`);
  }

  async function forwardToEmulate(req: IncomingMessage, res: ServerResponse, body: Buffer): Promise<void> {
    const target = `${emulator.url}${req.url ?? '/'}`;
    const headers: Record<string, string> = {};
    for (const [k, v] of Object.entries(req.headers)) {
      if (v === undefined || k.toLowerCase() === 'host' || k.toLowerCase() === 'content-length') continue;
      headers[k] = Array.isArray(v) ? v.join(', ') : v;
    }
    const upstream = await fetch(target, {
      method: req.method,
      headers,
      body: req.method === 'GET' || req.method === 'HEAD' ? undefined : body,
    });
    const responseBody = Buffer.from(await upstream.arrayBuffer());
    const outHeaders: Record<string, string> = {};
    upstream.headers.forEach((value, key) => {
      if (key.toLowerCase() === 'transfer-encoding' || key.toLowerCase() === 'content-encoding') return;
      outHeaders[key] = value;
    });
    outHeaders['content-length'] = String(responseBody.byteLength);
    res.writeHead(upstream.status, outHeaders);
    res.end(responseBody);
  }

  const server: Server = createServer(async (req, res) => {
    try {
      const parsed = new URL(req.url ?? '/', 'http://127.0.0.1');
      const method = req.method ?? 'GET';
      const authHeader = req.headers.authorization;

      if (method === 'GET' && parsed.pathname === '/health') {
        sendJson(res, 200, { ok: true, emulateUrl: emulator.url });
        return;
      }

      if (method === 'POST' && parsed.pathname === '/graphql') {
        const body = await readBody(req);
        await handleGraphQL(authHeader, body, res);
        return;
      }

      const tarballMatch = /^\/repos\/([^/]+)\/([^/]+)\/tarball\/(.+)$/.exec(parsed.pathname);
      if (method === 'GET' && tarballMatch) {
        await handleTarball(
          authHeader,
          decodeURIComponent(tarballMatch[1]),
          decodeURIComponent(tarballMatch[2]),
          decodeURIComponent(tarballMatch[3]),
          res,
        );
        return;
      }

      const prFilesMatch = /^\/repos\/([^/]+)\/([^/]+)\/pulls\/(\d+)\/files$/.exec(parsed.pathname);
      if (method === 'GET' && prFilesMatch) {
        await handlePullFiles(
          authHeader,
          decodeURIComponent(prFilesMatch[1]),
          decodeURIComponent(prFilesMatch[2]),
          Number(prFilesMatch[3]),
          parsed.searchParams,
          res,
        );
        return;
      }

      if (method === 'GET' && parsed.pathname === '/notifications') {
        const etag = '"emulate-notifications-0"';
        if (req.headers['if-none-match'] === etag) {
          res.writeHead(304, { ETag: etag, 'X-Poll-Interval': '60' });
          res.end();
          return;
        }
        sendJson(res, 200, [], { ETag: etag, 'X-Poll-Interval': '60' });
        return;
      }

      const statusMatch = /^\/repos\/([^/]+)\/([^/]+)\/commits\/([^/]+)\/status$/.exec(parsed.pathname);
      if (method === 'GET' && statusMatch) {
        const sha = decodeURIComponent(statusMatch[3]);
        const etag = `"emulate-status-${sha}"`;
        if (req.headers['if-none-match'] === etag) {
          res.writeHead(304, { ETag: etag });
          res.end();
          return;
        }
        sendJson(res, 200, { state: 'pending', statuses: [], sha, total_count: 0 }, { ETag: etag });
        return;
      }

      const body = method === 'GET' || method === 'HEAD' ? Buffer.alloc(0) : await readBody(req);
      await forwardToEmulate(req, res, body);
    } catch (error) {
      const message = error instanceof Error ? error.message : String(error);
      sendJson(res, 500, { message });
    }
  });

  await new Promise<void>((resolve, reject) => {
    server.once('error', reject);
    server.listen(port, hostname, () => {
      server.off('error', reject);
      resolve();
    });
  });

  const address = server.address();
  const listeningPort = address && typeof address === 'object' ? address.port : port;
  proxyUrl = `http://${hostname}:${listeningPort}`;

  let closing: Promise<void> | undefined;
  return {
    url: proxyUrl,
    emulateUrl: emulator.url,
    close() {
      return (closing ??= (async () => {
        await new Promise<void>((resolve) => server.close(() => resolve()));
        await emulator.close();
      })());
    },
  };
}
