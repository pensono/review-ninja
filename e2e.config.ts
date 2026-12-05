import { existsSync } from 'node:fs';

import type { E2EConfig } from 'e2e';
import { desktop } from '@e2e-dev/desktop';
import { web } from '@e2e-dev/web';
import { gateway } from 'ai';

import { EMULATE_VIEWER_TOKEN, FIXTURE_PULL_REF } from './tests/github/fixture.ts';

// The runner loads no .env file itself. `.env.local` is ignored by git and
// holds the model's credential: AI_GATEWAY_API_KEY, or the VERCEL_OIDC_TOKEN
// that `vercel env pull` writes for a linked project.
if (existsSync('.env.local')) process.loadEnvFile('.env.local');

// e2e reads CI the same way: unset, '', '0', and 'false' mean a local run.
const ci = !['', '0', 'false'].includes(process.env.CI?.trim().toLowerCase() ?? '');

const macGitHubPort = process.env.EMULATE_GITHUB_PORT ?? '4001';
const macGitHubUrl = `http://127.0.0.1:${macGitHubPort}`;

export default {
  // The Vercel AI Gateway serves the model id and reads AI_GATEWAY_API_KEY, or the OIDC token of a linked Vercel project.
  agents: {
    default: {
      model: gateway('openai/gpt-6-luna-fast'),
      system: 'You are a thorough QA agent. Verify every outcome.',
    },
  },
  targets: [
    {
      name: 'web',
      engine: web({ viewport: { width: 1440, height: 900 } }),
      app: {
        // Port 0 picks a free loopback port so tests never collide with a local `pnpm dev` pointed at real GitHub.
        url: 'http://127.0.0.1:0',
        identity: 'review-ninja-web',
        // CI serves the production build: run `pnpm build` before `e2e run`.
        // The launcher starts an isolated `emulate` GitHub API server alongside Next.js.
        command: {
          executable: 'node',
          args: ['tests/github/web-server.ts', '--port', '{port}', '--mode', ci ? 'start' : 'dev'],
          log: '.e2e/logs/web.log',
        },
      },
    },
    {
      name: 'mac',
      engine: desktop(),
      app: {
        // Built by `pnpm mac:build`.
        appPath: 'apps/mac/dist/Review Ninja.app',
        command: {
          executable: 'node',
          args: ['tests/github/server.ts', '--port', macGitHubPort],
          log: '.e2e/logs/github.log',
        },
        readyUrl: `${macGitHubUrl}/health`,
        // macOS reads `-key value` arguments as preferences that win over the
        // saved ones, so every launch points at the local emulated GitHub API,
        // starts signed in, and opens the seeded pull request in the same layout.
        launchArguments: [
          '-githubAPIURL', macGitHubUrl,
          '-githubToken', EMULATE_VIEWER_TOKEN,
          '-lastPull', FIXTURE_PULL_REF,
          '-viewMode', 'unified',
          '-collapseUnchanged', 'NO',
        ],
      },
    },
  ],
} satisfies E2EConfig;
