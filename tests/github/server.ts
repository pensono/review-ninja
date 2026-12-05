import { EMULATE_VIEWER_TOKEN, FIXTURE_PULL_REF } from './fixture.ts';
import { startEmulatedGitHub } from './proxy.ts';

function readArg(flag: string): string | undefined {
  const idx = process.argv.indexOf(flag);
  return idx >= 0 ? process.argv[idx + 1] : undefined;
}

const port = Number(readArg('--port') ?? process.env.EMULATE_GITHUB_PORT ?? '4001');
const hostname = readArg('--host') ?? '127.0.0.1';

const server = await startEmulatedGitHub({ port, hostname });
console.log(
  `[github-emulate] listening on ${server.url} (upstream emulate ${server.emulateUrl}, token=${EMULATE_VIEWER_TOKEN}, fixture=${FIXTURE_PULL_REF})`,
);

let shuttingDown = false;
async function shutdown(signal: string): Promise<void> {
  if (shuttingDown) return;
  shuttingDown = true;
  console.log(`[github-emulate] received ${signal}, shutting down`);
  await server.close();
  process.exit(0);
}

process.on('SIGINT', () => void shutdown('SIGINT'));
process.on('SIGTERM', () => void shutdown('SIGTERM'));
