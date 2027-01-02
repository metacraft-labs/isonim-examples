// `just editor-launch` starts the editor together with its agent API.
//
// Runs the real recipe: isonim's launcher, the real editor daemon and
// `tools/editor-server.mjs`, on an ephemeral port, with a home directory and
// a runtime directory of its own. Nothing is mocked. The agent backend is
// configured to a port nobody listens on: opening a session makes a local
// draft and contacts no agent, so the test needs no account and starts none.
//
// The claims:
//   1. The page is served on `PORT` and names its own origin as the agent API.
//   2. `POST /api/agent/sessions` through that origin reaches the daemon the
//      recipe started, and opens a session.
//   3. The same request from another origin is refused.
//   4. Ctrl-C ends all of it: neither the editor's port nor the daemon's
//      answers afterwards, and the daemon's token file is gone.
//
// Needs `build/editor/` (`just editor-build`). It uses the daemon that
// `ISONIM_REVIEW_BINARY` names; without it the launcher builds the one in
// ../isonim first, which takes minutes the first time.
//
// Run: node tools/test-editor-launch.mjs   (or `just test-editor-launch`)

import { strict as assert } from 'node:assert';
import { spawn } from 'node:child_process';
import { existsSync, mkdirSync, mkdtempSync, readdirSync, rmSync, writeFileSync } from 'node:fs';
import { createServer, request as httpRequest } from 'node:http';
import { connect } from 'node:net';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = join(dirname(fileURLToPath(import.meta.url)), '..');
const BINARY = process.env.ISONIM_REVIEW_BINARY || '';
const START_TIMEOUT_MS = BINARY ? 60_000 : 1_800_000;

function freePort() {
  return new Promise((resolve) => {
    const server = createServer();
    server.listen(0, '127.0.0.1', () => {
      const { port } = server.address();
      server.close(() => resolve(port));
    });
  });
}

function call(port, method, path, { origin, body } = {}) {
  return new Promise((resolve, reject) => {
    const headers = { 'content-type': 'application/json' };
    if (origin) headers.origin = origin;
    const req = httpRequest({ host: '127.0.0.1', port, method, path, headers }, (res) => {
      const chunks = [];
      res.on('data', (c) => chunks.push(c));
      res.on('end', () =>
        resolve({ status: res.statusCode, body: Buffer.concat(chunks).toString('utf8') }));
    });
    req.on('error', reject);
    req.end(body === undefined ? undefined : JSON.stringify(body));
  });
}

// `promise`, or null when it takes longer than `ms`.
function within(ms, promise) {
  let timer;
  return Promise.race([
    promise,
    new Promise((r) => { timer = setTimeout(() => r(null), ms); }),
  ]).finally(() => clearTimeout(timer));
}

function answers(port) {
  return new Promise((resolve) => {
    const socket = connect({ host: '127.0.0.1', port });
    socket.on('connect', () => { socket.destroy(); resolve(true); });
    socket.on('error', () => resolve(false));
  });
}

async function main() {
  assert.ok(existsSync(join(ROOT, 'build', 'editor', 'index.html')),
    'build/editor/index.html is missing: run `just editor-build` first');

  const home = mkdtempSync(join(tmpdir(), 'editor-launch-'));
  const temporary = join(home, 'tmp');
  const runtime = join(home, 'run');
  mkdirSync(temporary);
  mkdirSync(runtime, { mode: 0o700 });
  const nobody = await freePort();
  const config = join(home, 'config.toml');
  writeFileSync(config,
    `[agent]\nbackend="harbor"\nharbor_url="http://127.0.0.1:${nobody}"\nprimer_enabled=false\n`);

  const port = await freePort();
  const origin = `http://127.0.0.1:${port}`;
  const args = ['editor-launch', '--config', config];
  if (BINARY) args.push('--daemon-binary', BINARY);
  // A process group of its own, so that the test can press Ctrl-C on it.
  const child = spawn('just', args, {
    cwd: ROOT,
    detached: true,
    stdio: ['ignore', 'pipe', 'pipe'],
    env: {
      ...process.env,
      PORT: String(port),
      HOME: home,
      TMPDIR: temporary,
      XDG_RUNTIME_DIR: runtime,
      ISONIM_REVIEW_TOKEN_FILE: '',
      ISONIM_TUI_TERM_TOKEN_FILE: '',
      EDITOR_SERVER_HOST: '',
    },
  });
  let output = '';
  let ended = false;
  const exited = new Promise((resolve) => {
    child.on('exit', (code, signal) => { ended = true; resolve({ code, signal }); });
  });
  // An interrupted test takes the recipe's processes with it.
  for (const signal of ['SIGINT', 'SIGTERM', 'SIGHUP']) {
    process.once(signal, () => {
      if (!ended) process.kill(-child.pid, 'SIGTERM');
      process.exit(1);
    });
  }
  for (const stream of [child.stdout, child.stderr]) {
    stream.on('data', (chunk) => { output += chunk; });
  }

  try {
    const deadline = Date.now() + START_TIMEOUT_MS;
    while (!output.includes('[editor-server] serving')) {
      assert.ok(!ended, `the recipe ended before it served:\n${output}`);
      assert.ok(Date.now() < deadline, `not served in time:\n${output}`);
      await new Promise((r) => setTimeout(r, 50));
    }

    const page = await call(port, 'GET', '/');
    assert.equal(page.status, 200);
    assert.ok(page.body.includes(`<meta name="isonim-review-api" content="${origin}">`),
      'the page does not name its own origin as the agent API');

    const session = await call(port, 'POST', '/api/agent/sessions', { origin, body: {} });
    assert.equal(session.status, 200, `no session: ${session.status} ${session.body}\n${output}`);
    assert.match(JSON.parse(session.body).sessionId, /^draft-/);

    const foreign = await call(port, 'POST', '/api/agent/sessions',
      { origin: 'http://example.com', body: {} });
    assert.equal(foreign.status, 403);

    const ready = /^READY (\d+)/m.exec(output);
    assert.ok(ready, `the daemon did not say its port:\n${output}`);
    const daemonPort = Number(ready[1]);
    assert.equal(await answers(daemonPort), true, 'the daemon does not answer while serving');
    const tokens = () => readdirSync(temporary).filter((n) => n.startsWith('isonim-review-'));
    assert.equal(tokens().length, 1, 'expected one token directory while serving');

    process.kill(-child.pid, 'SIGINT');
    const end = await within(20_000, exited);
    assert.ok(end, `still running 20 s after Ctrl-C:\n${output}`);
    assert.equal(await answers(port), false, 'the editor still answers after Ctrl-C');
    assert.equal(await answers(daemonPort), false, 'the daemon still answers after Ctrl-C');
    assert.deepEqual(tokens(), [], 'the token file is left behind');

    console.log('OK: page, agent session, foreign origin 403, and a clean end.');
  } finally {
    if (!ended) {
      process.kill(-child.pid, 'SIGTERM');
      await within(10_000, exited);
    }
    rmSync(home, { recursive: true, force: true });
  }
}

main().catch((err) => {
  console.error('FAIL:', err);
  process.exit(1);
});
