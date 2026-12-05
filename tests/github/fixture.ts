import type { SeedConfig } from 'emulate';

export const EMULATE_VIEWER_TOKEN = 'emulate_test_token';
export const EMULATE_AUTHOR_TOKEN = 'emulate_bob_token';

export const FIXTURE_OWNER = 'acme';
export const FIXTURE_REPO = 'widgets';
export const FIXTURE_PULL_NUMBER = 1;
export const FIXTURE_PULL_PATH = `/${FIXTURE_OWNER}/${FIXTURE_REPO}/pull/${FIXTURE_PULL_NUMBER}`;
export const FIXTURE_PULL_REF = `${FIXTURE_OWNER}/${FIXTURE_REPO}#${FIXTURE_PULL_NUMBER}`;

export const WIDGET_CONTAINER_BASE = [
  "import { StoreGroup } from '../utils/WidgetUtils';",
  '',
  '/**',
  ' * Container wrapper for stateful widget components.',
  ' * A container subscribes to stores returned by getStores.',
  ' */',
  'function enforceInterface(Base) {',
  '  if (!Base.calculateState) {',
  "    throw new Error('WidgetContainer requires static calculateState');",
  '  }',
  '}',
  '',
  '// Build the container class.',
  'export function create(Base, options = {}) {',
  '  enforceInterface(Base);',
  '',
  '  if (typeof Base.getStores !== \'function\') {',
  "    throw new Error('WidgetContainer requires static getStores');",
  '  }',
  '',
  '  const getStores = (props, context) => Base.getStores(props, context);',
  '',
  '  return class WidgetContainer extends Base {',
  '    constructor(props, context) {',
  '      super(props, context);',
  '      this._subscriptions = new StoreGroup();',
  '      this._subscriptions.setStores(getStores(props));',
  '      this.state = Base.calculateState(null, props, context);',
  '    }',
  '',
  '    componentDidUpdate(prevProps) {',
  '      if (options.withProps && prevProps !== this.props) {',
  '        this._subscriptions.setStores(getStores(this.props, this.context));',
  '      }',
  '    }',
  '',
  '    componentWillUnmount() {',
  '      this._subscriptions.release();',
  '    }',
  '  };',
  '}',
  '',
].join('\n');

export const WIDGET_CONTAINER_HEAD = WIDGET_CONTAINER_BASE.replace(
  '      this._subscriptions.setStores(getStores(props));',
  '      this._subscriptions.setStores(getStores(props, context));',
);

export const WIDGET_UTILS = [
  '/**',
  ' * Shared helpers for WidgetContainer store subscriptions.',
  ' */',
  'export class StoreGroup {',
  '  constructor() {',
  '    this._stores = [];',
  '  }',
  '',
  '  setStores(stores) {',
  '    this._stores = Array.isArray(stores) ? stores : [];',
  '  }',
  '',
  '  getStores() {',
  '    return this._stores;',
  '  }',
  '',
  '  release() {',
  '    this._stores = [];',
  '  }',
  '}',
  '',
  'export function collectStores(container, props, context) {',
  '  return container.getStores(props, context);',
  '}',
  '',
  'export function hasStores(container, props, context) {',
  '  return container.getStores(props, context).length > 0;',
  '}',
  '',
  'export function countStores(container, props, context) {',
  '  return container.getStores(props, context).length;',
  '}',
  '',
].join('\n');

export const WIDGET_UTILS_DOCS = [
  '# Widget Utils',
  '',
  'Use `WidgetContainer` to subscribe a component to one or more stores.',
  '',
  '## Implementing `getStores`',
  '',
  'Every container class must implement a static store selector.',
  'Pass both `props` and `context` so scoped providers work reliably.',
  '',
  '```js',
  'class ProfileContainer extends Component {',
  '  static getStores(props, context) {',
  '    return [context.userStore];',
  '  }',
  '}',
  '```',
  '',
].join('\n');

export const WIDGET_CONTAINER_TEST = [
  "import { create } from './WidgetContainer';",
  '',
  'export function testPassesContext() {',
  '  const received = [];',
  '  class Sample {',
  '    static getStores(props, context) {',
  '      received.push({ props, context });',
  '      return [];',
  '    }',
  '    static calculateState() {',
  '      return {};',
  '    }',
  '  }',
  '  const Wrapped = create(Sample);',
  '  new Wrapped({ id: 1 }, { scope: "demo" });',
  '  return received;',
  '}',
  '',
].join('\n');

export const GITHUB_SEED: SeedConfig = {
  tokens: {
    [EMULATE_VIEWER_TOKEN]: { login: 'alice', scopes: ['repo', 'read:org'] },
    [EMULATE_AUTHOR_TOKEN]: { login: 'bob', scopes: ['repo', 'read:org'] },
  },
  github: {
    users: [
      { login: 'alice', name: 'Alice Reviewer', email: 'alice@acme.test' },
      { login: 'bob', name: 'Bob Author', email: 'bob@acme.test' },
    ],
    orgs: [
      {
        login: FIXTURE_OWNER,
        name: 'Acme Widgets',
        members: [
          { login: 'alice', role: 'admin' },
          { login: 'bob', role: 'admin' },
        ],
      },
    ],
    repos: [
      {
        owner: FIXTURE_OWNER,
        name: FIXTURE_REPO,
        description: 'Widget container and store utilities',
        default_branch: 'main',
        private: false,
      },
    ],
  },
};

async function restJson<T>(baseUrl: string, token: string, path: string, init: RequestInit = {}): Promise<T> {
  const res = await fetch(`${baseUrl}${path}`, {
    ...init,
    headers: {
      Authorization: `Bearer ${token}`,
      Accept: 'application/vnd.github+json',
      ...(init.body ? { 'Content-Type': 'application/json' } : {}),
      ...(init.headers ?? {}),
    },
  });
  if (!res.ok) {
    throw new Error(`Seed request ${init.method ?? 'GET'} ${path} failed (${res.status}): ${await res.text()}`);
  }
  return (await res.json()) as T;
}

/**
 * Populates the running emulate GitHub instance with commits, branches, PR #1,
 * a reviewer request, and a passing check run.
 */
export async function populateFixture(emulateUrl: string): Promise<{ baseSha: string; headSha: string }> {
  const repo = `/repos/${FIXTURE_OWNER}/${FIXTURE_REPO}`;

  const putFile = async (
    token: string,
    branch: string,
    filePath: string,
    content: string,
    message: string,
    sha?: string,
  ) =>
    restJson<{ content: { sha: string }; commit: { sha: string } }>(
      emulateUrl,
      token,
      `${repo}/contents/${filePath}`,
      {
        method: 'PUT',
        body: JSON.stringify({
          message,
          content: Buffer.from(content, 'utf8').toString('base64'),
          branch,
          ...(sha ? { sha } : {}),
        }),
      },
    );

  // Base commits on main.
  await putFile(EMULATE_VIEWER_TOKEN, 'main', 'src/utils/WidgetUtils.js', WIDGET_UTILS, 'Add WidgetUtils');
  await putFile(EMULATE_VIEWER_TOKEN, 'main', 'docs/Widget-Utils.md', WIDGET_UTILS_DOCS, 'Document WidgetUtils');
  const containerOnMain = await putFile(
    EMULATE_VIEWER_TOKEN,
    'main',
    'src/container/WidgetContainer.js',
    WIDGET_CONTAINER_BASE,
    'Add WidgetContainer',
  );
  const baseSha = containerOnMain.commit.sha;

  // Feature branch + commits authored by bob.
  await restJson(emulateUrl, EMULATE_AUTHOR_TOKEN, `${repo}/git/refs`, {
    method: 'POST',
    body: JSON.stringify({ ref: 'refs/heads/feat/pass-context', sha: baseSha }),
  });

  await putFile(
    EMULATE_AUTHOR_TOKEN,
    'feat/pass-context',
    'src/container/WidgetContainer.js',
    WIDGET_CONTAINER_HEAD,
    'Pass context to getStores in constructor',
    containerOnMain.content.sha,
  );
  const testCommit = await putFile(
    EMULATE_AUTHOR_TOKEN,
    'feat/pass-context',
    'src/container/WidgetContainer.test.js',
    WIDGET_CONTAINER_TEST,
    'Add unit test for context forwarding',
  );
  const headSha = testCommit.commit.sha;

  // Open PR #1 as bob and request review from alice.
  await restJson(emulateUrl, EMULATE_AUTHOR_TOKEN, `${repo}/pulls`, {
    method: 'POST',
    body: JSON.stringify({
      title: 'Pass context into getStores',
      head: 'feat/pass-context',
      base: 'main',
      body: 'Passes React context through to `getStores(props, context)` during initial subscription.',
    }),
  });

  await restJson(emulateUrl, EMULATE_AUTHOR_TOKEN, `${repo}/pulls/${FIXTURE_PULL_NUMBER}/requested_reviewers`, {
    method: 'POST',
    body: JSON.stringify({ reviewers: ['alice'] }),
  });

  await restJson(emulateUrl, EMULATE_VIEWER_TOKEN, `${repo}/check-runs`, {
    method: 'POST',
    body: JSON.stringify({
      name: 'CI / test',
      head_sha: headSha,
      status: 'completed',
      conclusion: 'success',
    }),
  });

  return { baseSha, headSha };
}
