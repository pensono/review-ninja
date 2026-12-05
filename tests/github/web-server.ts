import { spawn, type ChildProcess } from 'node:child_process';

import { EMULATE_VIEWER_TOKEN } from './fixture.ts';
import { startEmulatedGitHub } from './proxy.ts';

function readArg(flag: string): string | undefined {
  const idx = process.argv.indexOf(flag);
  return idx >= 0 ? process.argv[idx + 1] : undefined;
}

const webPort = readArg('--port') ?? '3000';
const mode = readArg('--mode') === 'start' ? 'start' : 'dev';

const github = await startEmulatedGitHub({ port: 0, hostname: '127.0.0.1' });
console.log(`[web-e2e] emulated GitHub listening on ${github.url}`);

const child: ChildProcess = spawn(
  'pnpm',
  ['--filter', '@review-ninja/web', 'exec', 'next', mode, '--hostname', '127.0.0.1', '--port', webPort],
  {
    stdio: 'inherit',
    env: {
      ...process.env,
      GITHUB_API_URL: github.url,
      GITHUB_TOKEN: EMULATE_VIEWER_TOKEN,
    },
  },
);

let stopping = false;
async function stop(code: number): Promise<void> {
  if (stopping) return;
  stopping = true;
  if (child.exitCode === null && child.signalCode === null) {
    child.kill('SIGTERM');
    await new Promise<void>((resolve) => {
      const timer = setTimeout(() => {
        if (child.exitCode === null) child.kill('SIGKILL');
        resolve();
      }, 5000);
      child.once('exit', () => {
        clearTimeout(timer);
        resolve();
      });
    });
  }
  await github.close();
  process.exit(code);
}

child.on('exit', (code, signal) => {
  if (stopping) return;
  void stop(signal ? 1 : (code ?? 0));
});

process.on('SIGINT', () => void stop(0));
process.on('SIGTERM', () => void stop(0));
