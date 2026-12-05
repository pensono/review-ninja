import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { after, before, describe, it } from 'node:test';

import { EMULATE_VIEWER_TOKEN, FIXTURE_OWNER, FIXTURE_PULL_NUMBER, FIXTURE_REPO } from './fixture.ts';
import { startEmulatedGitHub, type EmulatedGitHubServer } from './proxy.ts';

describe('emulated GitHub API proxy', () => {
  let server: EmulatedGitHubServer;

  before(async () => {
    server = await startEmulatedGitHub({ port: 0 });
  });

  after(async () => {
    await server.close();
  });

  async function gql<T>(query: string, variables: Record<string, unknown> = {}, token = EMULATE_VIEWER_TOKEN) {
    const res = await fetch(`${server.url}/graphql`, {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${token}`,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({ query, variables }),
    });
    return { status: res.status, body: (await res.json()) as { data?: T; errors?: { message: string }[] } };
  }

  it('rejects unauthenticated requests with 401', async () => {
    const res = await fetch(`${server.url}/graphql`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ query: 'query Viewer { viewer { login } }' }),
    });
    assert.equal(res.status, 401);
  });

  it('serves Viewer and InboxSection via GraphQL backed by emulate', async () => {
    const viewer = await gql<{ viewer: { login: string; name: string } }>('query Viewer { viewer { login name } }');
    assert.equal(viewer.status, 200);
    assert.equal(viewer.body.data?.viewer.login, 'alice');
    assert.equal(viewer.body.data?.viewer.name, 'Alice Reviewer');

    const inbox = await gql<{ search: { issueCount: number; nodes: { number: number; title: string }[] } }>(
      'query InboxSection($query: String!) { search(query: $query, type: ISSUE, first: 50) { issueCount nodes { number title } } }',
      { query: 'is:pr is:open archived:false review-requested:@me sort:updated-desc' },
    );
    assert.equal(inbox.body.data?.search.issueCount, 1);
    assert.equal(inbox.body.data?.search.nodes[0]?.number, FIXTURE_PULL_NUMBER);
  });

  it('serves Pull detail, real PR file diffs, BatchBlobs, DirectoryEntries, and tarball', async () => {
    const pull = await gql<{
      repository: {
        pullRequest: {
          id: string;
          headRefOid: string;
          changedFiles: number;
          files: { nodes: { path: string; viewerViewedState: string }[] };
        };
      };
    }>(
      'query Pull($owner: String!, $repo: String!, $number: Int!) { repository(owner: $owner, name: $repo) { pullRequest(number: $number) { id headRefOid changedFiles files { nodes { path viewerViewedState } } } } }',
      { owner: FIXTURE_OWNER, repo: FIXTURE_REPO, number: FIXTURE_PULL_NUMBER },
    );
    const pr = pull.body.data!.repository.pullRequest;
    assert.equal(pr.changedFiles, 2);
    assert.equal(pr.files.nodes[0]?.viewerViewedState, 'UNVIEWED');

    // REST /pulls/:number/files returns real unified diff patches via emulate's compare engine.
    const filesRes = await fetch(
      `${server.url}/repos/${FIXTURE_OWNER}/${FIXTURE_REPO}/pulls/${FIXTURE_PULL_NUMBER}/files`,
      { headers: { Authorization: `Bearer ${EMULATE_VIEWER_TOKEN}` } },
    );
    assert.equal(filesRes.status, 200);
    const files = (await filesRes.json()) as { filename: string; patch?: string }[];
    const container = files.find((f) => f.filename === 'src/container/WidgetContainer.js');
    assert.ok(container?.patch?.includes('+      this._subscriptions.setStores(getStores(props, context));'));

    // BatchBlobs + DirectoryEntries
    const blobs = await gql<{ repository: { f0: { text: string; isBinary: boolean } } }>(
      'query BatchBlobs($owner: String!, $repo: String!, $e0: String!) { repository(owner: $owner, name: $repo) { f0: object(expression: $e0) { ... on Blob { text isBinary } } } }',
      { owner: FIXTURE_OWNER, repo: FIXTURE_REPO, e0: `${pr.headRefOid}:src/container/WidgetContainer.js` },
    );
    assert.equal(blobs.body.data?.repository.f0.isBinary, false);
    assert.ok(blobs.body.data?.repository.f0.text.includes('// Build the container class.'));

    const dir = await gql<{ repository: { object: { entries: { name: string; type: string }[] } } }>(
      'query DirectoryEntries($owner: String!, $repo: String!, $expr: String!) { repository(owner: $owner, name: $repo) { object(expression: $expr) { ... on Tree { entries { name type } } } } }',
      { owner: FIXTURE_OWNER, repo: FIXTURE_REPO, expr: `${pr.headRefOid}:src/container` },
    );
    assert.deepEqual(
      dir.body.data?.repository.object.entries.map((e) => e.name).sort(),
      ['WidgetContainer.js', 'WidgetContainer.test.js'],
    );

    // Tarball endpoint packs a valid gzipped ustar archive accepted by bsdtar.
    const tarRes = await fetch(
      `${server.url}/repos/${FIXTURE_OWNER}/${FIXTURE_REPO}/tarball/${pr.headRefOid}`,
      { headers: { Authorization: `Bearer ${EMULATE_VIEWER_TOKEN}` } },
    );
    assert.equal(tarRes.status, 200);
    const tmp = mkdtempSync(path.join(tmpdir(), 'emulate-tar-test-'));
    try {
      const archive = path.join(tmp, 'repo.tar.gz');
      writeFileSync(archive, Buffer.from(await tarRes.arrayBuffer()));
      const entries = execFileSync('/usr/bin/tar', ['-tzf', archive], { encoding: 'utf8' }).trim().split('\n');
      assert.ok(entries.some((e) => e.endsWith('/src/container/WidgetContainer.js')));
      assert.ok(entries.some((e) => e.endsWith('/docs/Widget-Utils.md')));
    } finally {
      rmSync(tmp, { recursive: true, force: true });
    }

    // Mutations persist state on subsequent Pull queries.
    await gql(
      'mutation MarkViewed($input: MarkFileAsViewedInput!) { markFileAsViewed(input: $input) { clientMutationId } }',
      { input: { pullRequestId: pr.id, path: 'src/container/WidgetContainer.js' } },
    );
    const afterViewed = await gql<{
      repository: { pullRequest: { files: { nodes: { path: string; viewerViewedState: string }[] } } };
    }>(
      'query Pull($owner: String!, $repo: String!, $number: Int!) { repository(owner: $owner, name: $repo) { pullRequest(number: $number) { files { nodes { path viewerViewedState } } } } }',
      { owner: FIXTURE_OWNER, repo: FIXTURE_REPO, number: FIXTURE_PULL_NUMBER },
    );
    const viewedEntry = afterViewed.body.data?.repository.pullRequest.files.nodes.find(
      (f) => f.path === 'src/container/WidgetContainer.js',
    );
    assert.equal(viewedEntry?.viewerViewedState, 'VIEWED');
  });
});
