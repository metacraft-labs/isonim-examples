// Who may use the editor server's proxy, and the tui-term launch token.
//
// `tools/editor-server.mjs` relays the daemon API and the loopback-only
// launchers, and adds the tui-term launcher's launch token to the upgrades
// it forwards. The claims:
//
//   1. It listens on 127.0.0.1 only: the serving line names the address read
//      back from the socket, a non-loopback address of this host (when it
//      has one) is not served, and `EDITOR_SERVER_HOST` naming anything but
//      127.0.0.1 stops it before it listens.
//   2. A WebSocket upgrade is forwarded only when its `Origin` is exactly
//      this server's own (`http://127.0.0.1:<port>` or
//      `http://localhost:<port>`): a foreign origin, a missing one, another
//      port, a different case or a trailing slash is a 403, and nothing
//      reaches the launcher. An `/api/` request with a foreign `Origin` is a
//      403 too, and the daemon sees nothing.
//   3. On `/tui-bridge` the token is added to the forwarded upgrade as the
//      subprotocol `isonim-tui-serve.token.<token>`, after whatever the
//      browser offered, and a token entry of the browser's own is dropped.
//      The token file is read at each upgrade: a rewritten file is picked up,
//      and a missing or malformed one is a 502 that forwards nothing. Other
//      bridges get no token.
//   4. The token never appears in the server's output or in a reply to the
//      browser, the error replies included.
//   5. Every request and every upgrade whose `Host` is not exactly one of
//      the server's own (`127.0.0.1:<port>`, `localhost:<port>`, any letter
//      case), or that has no `Host` or two, is a 421 before anything else:
//      `GET /`, an `/api/` request and an upgrade, with or without an own
//      `Origin`; nothing reaches the daemon or a launcher, and no page is
//      served.
//   6. A request with a method other than GET and HEAD that carries a
//      foreign `Origin` is a 403 on every path, not only `/api/`.
//   7. The index page's `isonim-review-api` meta tag names the server's own
//      origin, the one the page was asked for, and never a `Host` value.
//   8. A token file that is a symlink or is not mode 0600 is a 502 that
//      forwards nothing, as a malformed one is.
//   9. An `/api/` request reaches the daemon without the browser's
//      `Origin`: the proxy has checked it, and the daemon refuses any
//      origin it was not told to allow.
//  10. Every `/api/` request reaches the daemon with the daemon's launch
//      token (`X-IsoNim-Review-Token`) from its token file, read at each
//      request, in place of any value the client sent.
//      `ISONIM_REVIEW_TOKEN_FILE` names the file, else the daemon's default
//      (`$XDG_RUNTIME_DIR/isonim-review/token-<daemon port>`). A token file
//      that is missing, a symlink, not mode 0600 or holds anything but a
//      token is a 502 that forwards nothing. Claim 4 covers this token too.
//  11. An `ISONIM_DAEMON_HOST` that is not `localhost` or a loopback IP
//      address as written gets no token: every `/api/` request is a 502 and
//      nothing is forwarded. The test writes 127.0.0.1 as one number
//      (`2130706433`) and as `127.1`, which reach the capture daemon, so a
//      proxy that sent the token there would show.
//  12. An `ISONIM_DAEMON_HOST` of `localhost` is 127.0.0.1, where the daemon
//      listens: with the daemon on 127.0.0.1 and another listener on `::1`
//      at the same port, every `/api/` request reaches the daemon, with the
//      token, and the other listener gets nothing. (Skipped, saying so,
//      where `::1` cannot be listened on.) It shows the mistake only on a
//      host whose first answer for `localhost` is `::1`.
//  13. An `ISONIM_DAEMON_HOST` of `::1`, in any spelling, is reached there,
//      under the name `[::1]:<port>`, which such a daemon answers to; it refuses
//      the address without brackets.
//
// Real subprocesses and real TCP; the "launchers" and the "daemon" are
// capture servers that record what reaches them.
//
// Run: node tools/test-editor-server-origin-and-token.mjs

import { strict as assert } from 'node:assert';
import { spawn } from 'node:child_process';
import { createServer } from 'node:http';
import { connect as netConnect } from 'node:net';
import { networkInterfaces, tmpdir } from 'node:os';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';
import { chmodSync, mkdirSync, mkdtempSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { randomBytes } from 'node:crypto';

const SERVER = join(dirname(fileURLToPath(import.meta.url)), 'editor-server.mjs');
const START_TIMEOUT_MS = 5000;
const PREFIX = 'isonim-tui-serve.token.';

const newToken = () => randomBytes(32).toString('hex');

// A launcher stand-in: answers every upgrade with a stub 101 and records the
// request's path, Origin and subprotocols.
function startCaptureLauncher() {
  return new Promise((resolve) => {
    const captured = [];
    const server = createServer();
    server.on('upgrade', (req, socket) => {
      captured.push({
        url: req.url,
        origin: req.headers.origin,
        protocols: req.headers['sec-websocket-protocol'],
      });
      socket.end(
        'HTTP/1.1 101 Switching Protocols\r\n' +
          'Upgrade: websocket\r\nConnection: Upgrade\r\n\r\n',
      );
    });
    server.listen(0, '127.0.0.1', () =>
      resolve({ server, port: server.address().port, captured }),
    );
  });
}

// A daemon stand-in: records every request and answers 200.
function startCaptureDaemon() {
  return new Promise((resolve) => {
    const seen = [];
    const server = createServer((req, res) => {
      seen.push({
        url: req.url,
        origin: req.headers.origin,
        token: req.headers['x-isonim-review-token'],
      });
      res.writeHead(200, { 'content-type': 'text/plain' });
      res.end('daemon');
    });
    server.listen(0, '127.0.0.1', () =>
      resolve({ server, port: server.address().port, seen }),
    );
  });
}

function freePort() {
  return new Promise((resolve) => {
    const s = createServer();
    s.listen(0, '127.0.0.1', () => {
      const p = s.address().port;
      s.close(() => resolve(p));
    });
  });
}

// Spawns the editor server with `env` added, the host stated explicitly.
// Resolves once it is serving, or once it has exited (`exitCode` set).
async function startEditorServer(env) {
  const staticRoot = mkdtempSync(join(tmpdir(), 'editor-server-static-'));
  writeFileSync(join(staticRoot, 'index.html'), '<head></head>ok\n', 'utf8');
  const port = await freePort();
  const proc = spawn(process.execPath, [SERVER], {
    env: {
      ...process.env,
      ISONIM_BRIDGE_PORTS: '',
      ISONIM_BRIDGE_PORT_OFFSET: '',
      ISONIM_TUI_TERM_TOKEN_FILE: '',
      EDITOR_SERVER_HOST: '127.0.0.1',
      ...env,
      PORT: String(port),
      EDITOR_STATIC_ROOT: staticRoot,
    },
    stdio: ['ignore', 'pipe', 'pipe'],
  });
  const result = { proc, port, stdout: '', stderr: '', exitCode: null };
  proc.stdout.on('data', (c) => (result.stdout += c.toString()));
  proc.stderr.on('data', (c) => (result.stderr += c.toString()));
  await new Promise((resolve, reject) => {
    const timer = setTimeout(
      () => reject(new Error(`editor-server did not start within ${START_TIMEOUT_MS} ms`)),
      START_TIMEOUT_MS,
    );
    const poll = setInterval(() => {
      if (/\/bridge\/ios -> /.test(result.stdout)) done();
    }, 10);
    proc.on('exit', (code) => {
      result.exitCode = code;
      done();
    });
    function done() {
      clearTimeout(timer);
      clearInterval(poll);
      resolve();
    }
  });
  result.stop = () =>
    new Promise((resolve) => {
      if (result.exitCode !== null) return resolve();
      proc.on('exit', () => resolve());
      proc.kill('SIGTERM');
    });
  return result;
}

// One raw request; resolves with everything the server sent until it closed
// or until the reply's header is complete.
function raw(port, request, host = '127.0.0.1') {
  return new Promise((resolve, reject) => {
    const sock = netConnect({ host, port }, () => sock.write(request));
    let buf = '';
    sock.setTimeout(5000, () => sock.destroy(new Error('request timed out')));
    sock.on('data', (c) => {
      buf += c.toString();
      if (/^HTTP\/1\.1 101/.test(buf) && buf.includes('\r\n\r\n')) sock.end();
    });
    sock.on('error', reject);
    sock.on('close', () => resolve(buf));
  });
}

function upgrade(port, path, { origin, protocols } = {}) {
  let req =
    `GET ${path} HTTP/1.1\r\nHost: 127.0.0.1:${port}\r\n` +
    'Upgrade: websocket\r\nConnection: Upgrade\r\n' +
    'Sec-WebSocket-Key: ZmFrZWtleQ==\r\nSec-WebSocket-Version: 13\r\n';
  if (origin !== undefined) req += `Origin: ${origin}\r\n`;
  if (protocols !== undefined) req += `Sec-WebSocket-Protocol: ${protocols}\r\n`;
  return raw(port, req + '\r\n');
}

function request(port, { method = 'GET', path = '/', host, origin, extra = '' } = {}) {
  let req = `${method} ${path} HTTP/1.1\r\n`;
  if (host !== null) req += `Host: ${host ?? `127.0.0.1:${port}`}\r\n`;
  if (origin !== undefined) req += `Origin: ${origin}\r\n`;
  req += extra;
  if (method !== 'GET' && method !== 'HEAD') req += 'Content-Length: 0\r\n';
  return raw(port, req + 'Connection: close\r\n\r\n');
}

function apiGet(port, origin) {
  let req = `GET /api/editor/state HTTP/1.1\r\nHost: 127.0.0.1:${port}\r\nConnection: close\r\n`;
  if (origin !== undefined) req += `Origin: ${origin}\r\n`;
  return raw(port, req + '\r\n');
}

const settle = () => new Promise((r) => setTimeout(r, 50));

const cases = [];
// Cases that could not do their check on this host.
let skipped = 0;
function test(name, fn) {
  cases.push({ name, fn });
}

// Every token any case used, and every byte the servers printed or sent
// back: claim 4 is checked over all of them at the end.
const tokensUsed = [];
const outputs = [];
const replies = [];

async function withSetup(fn, { tokenText, env = {} } = {}) {
  const dir = mkdtempSync(join(tmpdir(), 'editor-server-token-'));
  const tokenFile = join(dir, 'tui-term.token');
  const token = newToken();
  tokensUsed.push(token);
  writeFileSync(tokenFile, tokenText ?? token + '\n', { mode: 0o600 });
  const reviewTokenFile = join(dir, 'review.token');
  const reviewToken = newToken();
  tokensUsed.push(reviewToken);
  writeFileSync(reviewTokenFile, reviewToken + '\n', { mode: 0o600 });
  const term = await startCaptureLauncher();
  const gpui = await startCaptureLauncher();
  const daemon = await startCaptureDaemon();
  const server = await startEditorServer({
    ISONIM_BRIDGE_PORTS: `tui-term=${term.port},gpui=${gpui.port}`,
    ISONIM_TUI_TERM_TOKEN_FILE: tokenFile,
    ISONIM_DAEMON_PORT: String(daemon.port),
    ISONIM_REVIEW_TOKEN_FILE: reviewTokenFile,
    ...(typeof env === 'function' ? env({ dir, daemon }) : env),
  });
  const own = `http://127.0.0.1:${server.port}`;
  const ask = async (...args) => {
    const r = await upgrade(server.port, ...args);
    replies.push(r);
    return r;
  };
  try {
    assert.equal(server.exitCode, null, server.stderr);
    await fn({
      server, term, gpui, daemon, token, tokenFile, reviewToken, reviewTokenFile, dir, own, ask,
    });
  } finally {
    await server.stop();
    outputs.push(server.stdout, server.stderr);
    term.server.close();
    gpui.server.close();
    daemon.server.close();
    rmSync(dir, { recursive: true, force: true });
  }
}

test('listens on 127.0.0.1 only', async () => {
  const server = await startEditorServer({});
  try {
    assert.equal(server.exitCode, null, server.stderr);
    assert.match(
      server.stdout,
      new RegExp(`serving .* on http://127\\.0\\.0\\.1:${server.port}\\n`),
    );
    const others = Object.values(networkInterfaces())
      .flat()
      .filter((a) => a && a.family === 'IPv4' && !a.internal)
      .map((a) => a.address);
    for (const address of others) {
      await assert.rejects(
        raw(server.port, 'GET / HTTP/1.1\r\nHost: x\r\n\r\n', address),
        /ECONNREFUSED/,
        `served on ${address}`,
      );
    }
    outputs.push(server.stdout, server.stderr);
  } finally {
    await server.stop();
  }
});

for (const host of ['0.0.0.0', '::', '192.168.1.10', 'localhost']) {
  test(`EDITOR_SERVER_HOST=${host} stops it before it listens`, async () => {
    const server = await startEditorServer({ EDITOR_SERVER_HOST: host });
    try {
      assert.notEqual(server.exitCode, null, 'it started: ' + server.stdout);
      assert.notEqual(server.exitCode, 0);
      assert.doesNotMatch(server.stdout, /serving/);
      assert.match(server.stderr, /EDITOR_SERVER_HOST/);
    } finally {
      await server.stop();
    }
  });
}

test('an upgrade from another origin is refused before it is forwarded', async () => {
  await withSetup(async ({ server, term, gpui, own, ask }) => {
    const port = server.port;
    for (const origin of [
      undefined,
      'http://evil.example',
      'null',
      '',
      `http://127.0.0.1:${port + 1}`,
      `http://127.0.0.1:${port}/`,
      `HTTP://127.0.0.1:${port}`,
      `http://127.0.0.1:${port}, http://evil.example`,
      `https://127.0.0.1:${port}`,
      `http://[::1]:${port}`,
    ]) {
      for (const path of ['/tui-bridge', '/bridge/gpui']) {
        const reply = await ask(path, { origin });
        assert.match(reply, /^HTTP\/1\.1 403/, `${path} from ${origin}: ${reply}`);
      }
    }
    await settle();
    assert.equal(term.captured.length, 0);
    assert.equal(gpui.captured.length, 0);
    for (const origin of [own, `http://localhost:${port}`]) {
      assert.match(await ask('/tui-bridge', { origin }), /^HTTP\/1\.1 101/);
      assert.match(await ask('/bridge/gpui', { origin }), /^HTTP\/1\.1 101/);
    }
    await settle();
    assert.equal(term.captured.length, 2);
    assert.equal(gpui.captured.length, 2);
  });
});

test('an /api/ request from another origin is refused', async () => {
  await withSetup(async ({ server, daemon, own }) => {
    assert.match(await apiGet(server.port, 'http://evil.example'), /^HTTP\/1\.1 403/);
    await settle();
    assert.equal(daemon.seen.length, 0);
    assert.match(await apiGet(server.port, own), /^HTTP\/1\.1 200/);
    assert.match(await apiGet(server.port, undefined), /^HTTP\/1\.1 200/);
    assert.equal(daemon.seen.length, 2);
    // The daemon is never handed the browser's Origin.
    assert.deepEqual(daemon.seen.map((r) => r.origin), [undefined, undefined]);
  });
});

test('a request or upgrade to another host is a 421 before anything else', async () => {
  await withSetup(async ({ server, term, gpui, daemon, own }) => {
    const port = server.port;
    const foreign = [
      'evil.example',
      `evil.example:${port}`,
      `127.0.0.1:${port + 1}`,
      '127.0.0.1',
      `127.0.0.2:${port}`,
      `[::1]:${port}`,
      `127.0.0.1:${port}.evil.example`,
      '',
    ];
    for (const host of [...foreign, null]) {
      for (const path of ['/', '/index.html', '/api/editor/state']) {
        for (const origin of [undefined, own]) {
          const reply = await request(port, { path, host, origin });
          replies.push(reply);
          // Node answers a request without `Host` 400 itself.
          const refusal = host === null ? /^HTTP\/1\.1 (400|421)/ : /^HTTP\/1\.1 421/;
          assert.match(reply, refusal, `${path} with Host ${host}: ${reply}`);
          assert.doesNotMatch(reply, /isonim-review-api|ok\n/);
        }
      }
      const up =
        'GET /tui-bridge HTTP/1.1\r\n' +
        (host === null ? '' : `Host: ${host}\r\n`) +
        `Origin: ${own}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n` +
        'Sec-WebSocket-Key: ZmFrZWtleQ==\r\nSec-WebSocket-Version: 13\r\n\r\n';
      const reply = await raw(port, up);
      replies.push(reply);
      const upRefusal = host === null ? /^HTTP\/1\.1 (400|421)/ : /^HTTP\/1\.1 421/;
      assert.match(reply, upRefusal, `upgrade with Host ${host}: ${reply}`);
    }
    // Two Host lines, the first one own.
    const twice = await request(port, {
      path: '/api/editor/state',
      extra: 'Host: evil.example\r\n',
    });
    assert.match(twice, /^HTTP\/1\.1 421/, twice);
    await settle();
    assert.equal(daemon.seen.length, 0);
    assert.equal(term.captured.length, 0);
    assert.equal(gpui.captured.length, 0);
    // The own hosts, in any letter case, are served.
    for (const host of [`127.0.0.1:${port}`, `localhost:${port}`, `LocalHost:${port}`]) {
      assert.match(await request(port, { path: '/', host }), /^HTTP\/1\.1 200/);
      assert.match(await request(port, { path: '/api/editor/state', host }), /^HTTP\/1\.1 200/);
    }
  });
});

test('a non-GET request from another origin is refused on every path', async () => {
  await withSetup(async ({ server, daemon, own }) => {
    const port = server.port;
    for (const method of ['POST', 'PUT', 'DELETE', 'PATCH', 'OPTIONS']) {
      for (const path of ['/', '/index.html', '/anything', '/api/editor/state']) {
        for (const origin of ['http://evil.example', 'null', `http://127.0.0.1:${port + 1}`]) {
          const reply = await request(port, { method, path, origin });
          assert.match(reply, /^HTTP\/1\.1 403/, `${method} ${path} from ${origin}: ${reply}`);
        }
      }
    }
    await settle();
    assert.equal(daemon.seen.length, 0);
    // Its own origin, and none, are not refused for their origin.
    assert.match(await request(port, { method: 'POST', path: '/api/x', origin: own }), /^HTTP\/1\.1 200/);
    assert.match(await request(port, { method: 'POST', path: '/api/x' }), /^HTTP\/1\.1 200/);
    // A plain GET of the page from a foreign origin is not an /api/ request.
    assert.match(await request(port, { path: '/', origin: 'http://evil.example' }), /^HTTP\/1\.1 200/);
  });
});

test('the page names its own origin, never a Host value', async () => {
  await withSetup(async ({ server }) => {
    const port = server.port;
    for (const host of [`127.0.0.1:${port}`, `localhost:${port}`, `LOCALHOST:${port}`]) {
      const reply = await request(port, { path: '/', host });
      const meta = /<meta name="isonim-review-api" content="([^"]*)">/.exec(reply);
      assert.ok(meta, reply);
      assert.equal(meta[1], `http://${host.toLowerCase()}`);
    }
  });
});

for (const [label, prepare] of [
  ['a token file that is a symlink', (tokenFile, token) => {
    const target = tokenFile + '.target';
    writeFileSync(target, token + '\n', { mode: 0o600 });
    rmSync(tokenFile);
    symlinkSync(target, tokenFile);
  }],
  ['a token file of mode 0644', (tokenFile) => chmodSync(tokenFile, 0o644)],
  ['a token file of mode 0400', (tokenFile) => chmodSync(tokenFile, 0o400)],
]) {
  test(`${label} is a 502 that forwards nothing`, async () => {
    await withSetup(async ({ term, token, tokenFile, own, ask }) => {
      prepare(tokenFile, token);
      const reply = await ask('/tui-bridge', { origin: own });
      assert.match(reply, /^HTTP\/1\.1 502/, reply);
      await settle();
      assert.equal(term.captured.length, 0);
    });
  });
}

test('the tui-term upgrade carries the launch token, read at request time', async () => {
  await withSetup(async ({ term, gpui, token, tokenFile, own, ask }) => {
    const r1 = await ask('/tui-bridge', { origin: own });
    assert.match(r1, /^HTTP\/1\.1 101/);
    const r2 = await ask('/tui-bridge', {
      origin: own,
      protocols: 'isonim-tui-serve',
    });
    assert.match(r2, /^HTTP\/1\.1 101/);
    // A token entry the browser sent is not forwarded; this launcher's is.
    const r3 = await ask('/tui-bridge', {
      origin: own,
      protocols: `isonim-tui-serve, ${PREFIX}${'0'.repeat(64)}`,
    });
    assert.match(r3, /^HTTP\/1\.1 101/);
    // The file is read per upgrade: a restarted launcher's token is used.
    const second = newToken();
    tokensUsed.push(second);
    writeFileSync(tokenFile, second + '\n');
    assert.match(await ask('/tui-bridge', { origin: own }), /^HTTP\/1\.1 101/);
    assert.match(await ask('/bridge/gpui', { origin: own }), /^HTTP\/1\.1 101/);
    await settle();
    assert.deepEqual(
      term.captured.map((c) => c.protocols),
      [
        `${PREFIX}${token}`,
        `isonim-tui-serve, ${PREFIX}${token}`,
        `isonim-tui-serve, ${PREFIX}${token}`,
        `${PREFIX}${second}`,
      ],
    );
    // The browser's own Origin reaches the launcher, which checks it too.
    assert.ok(term.captured.every((c) => c.origin === own));
    assert.deepEqual(gpui.captured.map((c) => c.protocols), [undefined]);
  });
});

for (const [label, tokenText] of [
  ['a missing token file', null],
  ['an empty token file', ''],
  ['a token file without a token', 'hello\n'],
  ['a token without its newline', 'ab'.repeat(32)],
  ['a token in upper case', 'AB'.repeat(32) + '\n'],
]) {
  test(`${label} is a 502 that forwards nothing`, async () => {
    await withSetup(
      async ({ term, tokenFile, own, ask }) => {
        if (tokenText === null) rmSync(tokenFile);
        const reply = await ask('/tui-bridge', { origin: own });
        assert.match(reply, /^HTTP\/1\.1 502/, reply);
        await settle();
        assert.equal(term.captured.length, 0);
      },
      { tokenText: tokenText ?? undefined },
    );
  });
}

// An `/api/` request with `extra` header lines; the reply is recorded.
async function api(port, method, extra = '') {
  const reply = await request(port, { method, path: '/api/editor/state', extra });
  replies.push(reply);
  return reply;
}

test('an /api/ request carries the daemon token, read at each request', async () => {
  await withSetup(async ({ server, daemon, reviewToken, reviewTokenFile }) => {
    const clientToken = newToken();
    tokensUsed.push(clientToken);
    for (const method of ['GET', 'POST', 'OPTIONS']) {
      for (const extra of ['', `X-IsoNim-Review-Token: ${clientToken}\r\n`,
        `X-IsoNim-Review-Token: ${clientToken}\r\nX-IsoNim-Review-Token: ${clientToken}\r\n`]) {
        assert.match(await api(server.port, method, extra), /^HTTP\/1\.1 200/);
      }
    }
    await settle();
    assert.deepEqual(daemon.seen.map((r) => r.token), Array(9).fill(reviewToken));
    const next = newToken();
    tokensUsed.push(next);
    writeFileSync(reviewTokenFile, next + '\n', { mode: 0o600 });
    assert.match(await api(server.port, 'GET'), /^HTTP\/1\.1 200/);
    await settle();
    assert.equal(daemon.seen.at(-1).token, next);
  });
});

test('without ISONIM_REVIEW_TOKEN_FILE the daemon default path is read', async () => {
  await withSetup(
    async ({ server, daemon, dir }) => {
      const runtime = join(dir, 'runtime', 'isonim-review');
      mkdirSync(runtime, { recursive: true, mode: 0o700 });
      const token = newToken();
      tokensUsed.push(token);
      writeFileSync(join(runtime, `token-${daemon.port}`), token + '\n', { mode: 0o600 });
      assert.match(await api(server.port, 'GET'), /^HTTP\/1\.1 200/);
      await settle();
      assert.deepEqual(daemon.seen.map((r) => r.token), [token]);
    },
    { env: ({ dir }) => ({ ISONIM_REVIEW_TOKEN_FILE: '', XDG_RUNTIME_DIR: join(dir, 'runtime') }) },
  );
});

for (const [label, prepare] of [
  ['a missing daemon token file', (f) => rmSync(f)],
  ['an empty daemon token file', (f) => writeFileSync(f, '', { mode: 0o600 })],
  ['a daemon token file without a token', (f) => writeFileSync(f, 'hello\n', { mode: 0o600 })],
  ['a daemon token in upper case', (f) => writeFileSync(f, 'AB'.repeat(32) + '\n', { mode: 0o600 })],
  ['a daemon token file with two tokens', (f) =>
    writeFileSync(f, 'ab'.repeat(32) + '\n' + 'ab'.repeat(32) + '\n', { mode: 0o600 })],
  ['a daemon token file of mode 0644', (f) => chmodSync(f, 0o644)],
  ['a daemon token file that is a symlink', (f) => {
    const target = f + '.target';
    writeFileSync(target, newToken() + '\n', { mode: 0o600 });
    rmSync(f);
    symlinkSync(target, f);
  }],
]) {
  test(`${label} is a 502 that forwards nothing`, async () => {
    await withSetup(async ({ server, daemon, reviewToken, reviewTokenFile }) => {
      prepare(reviewTokenFile);
      for (const method of ['GET', 'POST', 'OPTIONS']) {
        const reply = await api(server.port, method, `X-IsoNim-Review-Token: ${reviewToken}\r\n`);
        assert.match(reply, /^HTTP\/1\.1 502/, reply);
      }
      await settle();
      assert.equal(daemon.seen.length, 0);
    });
  });
}

for (const host of ['2130706433', '127.1']) {
  test(`a daemon host of ${host} gets no token and nothing is forwarded`, async () => {
    await withSetup(async ({ server, daemon }) => {
      for (const method of ['GET', 'POST', 'OPTIONS']) {
        const reply = await api(server.port, method);
        assert.match(reply, /^HTTP\/1\.1 502/, reply);
      }
      await settle();
      assert.equal(daemon.seen.length, 0);
    }, { env: { ISONIM_DAEMON_HOST: host } });
  });
}

// A capture server on `[::1]:port`; null, with the reason printed, where
// `::1` cannot be listened on.
async function listenOnIpv6Loopback(port) {
  const seen = [];
  const server = createServer((req, res) => {
    seen.push({ host: req.headers.host, token: req.headers['x-isonim-review-token'] });
    res.writeHead(200, { 'content-type': 'text/plain' });
    res.end('ipv6');
  });
  const failed = await new Promise((resolve) => {
    server.once('error', resolve);
    server.listen(port, '::1', () => resolve(null));
  });
  if (failed === null) return { server, seen };
  skipped += 1;
  console.log(`# SKIP: no listener on [::1]:${port} here: ${failed.code || failed}`);
  return null;
}

test('a daemon host of localhost is 127.0.0.1, never another listener on ::1', async () => {
  await withSetup(async ({ server, daemon, reviewToken }) => {
    const other = await listenOnIpv6Loopback(daemon.port);
    if (other === null) return;
    try {
      for (const method of ['GET', 'POST', 'OPTIONS']) {
        assert.match(await api(server.port, method), /^HTTP\/1\.1 200/);
      }
      await settle();
      assert.deepEqual(other.seen, [], 'the listener on ::1 got a request');
      assert.deepEqual(daemon.seen.map((r) => r.token), Array(3).fill(reviewToken));
    } finally {
      await new Promise((r) => other.server.close(r));
    }
  }, { env: { ISONIM_DAEMON_HOST: 'localhost' } });
});

for (const host of ['::1', '0:0:0:0:0:0:0:1']) {
  test(`a daemon on ::1, written ${host}, gets its own name and the token`, async () => {
    await withSetup(async ({ server, daemon, reviewToken }) => {
      const v6 = await listenOnIpv6Loopback(daemon.port);
      if (v6 === null) return;
      try {
        assert.match(await api(server.port, 'GET'), /^HTTP\/1\.1 200/);
        await settle();
        assert.deepEqual(v6.seen, [{ host: `[::1]:${daemon.port}`, token: reviewToken }]);
        assert.deepEqual(daemon.seen, [], 'the listener on 127.0.0.1 got a request');
      } finally {
        await new Promise((r) => v6.server.close(r));
      }
    }, { env: { ISONIM_DAEMON_HOST: host } });
  });
}

test('an unreachable tui-term launcher is a 502', async () => {
  await withSetup(async ({ term, own, ask }) => {
    await new Promise((r) => term.server.close(r));
    const reply = await ask('/tui-bridge', { origin: own });
    assert.match(reply, /^HTTP\/1\.1 502/, reply);
  });
});

test('no output and no reply carries a token', async () => {
  assert.ok(tokensUsed.length >= 5, 'the cases above ran');
  assert.ok(replies.length > 0 && outputs.length > 0);
  for (const token of tokensUsed) {
    for (const text of [...outputs, ...replies]) {
      assert.ok(!text.includes(token), 'a token was printed or sent back');
    }
  }
});

let failed = 0;
for (const { name, fn } of cases) {
  try {
    await fn();
    console.log(`ok - ${name}`);
  } catch (err) {
    failed += 1;
    console.log(`not ok - ${name}\n  ${String(err && err.stack ? err.stack : err).replace(/\n/g, '\n  ')}`);
  }
}
console.log(`${cases.length - failed - skipped}/${cases.length} passed, ${skipped} skipped`);
process.exit(failed ? 1 : 0);
