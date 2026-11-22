import { existsSync } from 'node:fs';

import type { E2EConfig } from 'e2e';
import { desktop } from '@e2e-dev/desktop';
import { web } from '@e2e-dev/web';
import { gateway } from 'ai';

// The runner loads no .env file itself. `.env.local` is ignored by git and
// holds the model's credential: AI_GATEWAY_API_KEY, or the VERCEL_OIDC_TOKEN
// that `vercel env pull` writes for a linked project.
if (existsSync('.env.local')) process.loadEnvFile('.env.local');

// e2e reads CI the same way: unset, '', '0', and 'false' mean a local run.
const ci = !['', '0', 'false'].includes(process.env.CI?.trim().toLowerCase() ?? '');

// Both apps read GitHub. The web server takes GITHUB_TOKEN from the run's
// environment; without it every page is the sign-in form. The Mac app gets
// no environment from the runner, so it signs in with the GitHub CLI.
const webServer = {
  executable: 'pnpm',
  inheritEnv: ['GITHUB_TOKEN'],
  log: '.e2e/logs/web.log',
};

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
        url: 'http://127.0.0.1:3000',
        // CI serves the production build: run `pnpm build` before `e2e run`.
        command: ci
          ? { ...webServer, args: ['--filter', '@review-ninja/web', 'start'] }
          : { ...webServer, args: ['--filter', '@review-ninja/web', 'dev'], reuseExisting: true },
      },
    },
    {
      name: 'mac',
      engine: desktop(),
      app: {
        // Built by `pnpm mac:build`.
        appPath: 'apps/mac/dist/Review Ninja.app',
        // macOS reads `-key value` arguments as preferences that win over the
        // saved ones, so every launch starts signed in, on the same pull
        // request, in the same layout.
        launchArguments: [
          '-tokenSource', 'cli',
          '-lastPull', 'facebookarchive/flux#451',
          '-viewMode', 'unified',
          '-collapseUnchanged', 'NO',
        ],
      },
    },
  ],
} satisfies E2EConfig;
