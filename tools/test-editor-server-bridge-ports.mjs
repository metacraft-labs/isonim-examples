// The editor server takes its backend bridge ports from the environment.
//
// `tools/editor-server.mjs` proxies `/bridge/<backend>` and `/tui-bridge` to
// a launcher on 127.0.0.1. The ports default to the launchers' own (gpui
// 8103, tui-term 8112, ...), and a run that must not use them (a test given
// its own port range, a second run on the same host) moves them with:
//
//   ISONIM_BRIDGE_PORTS="gpui=18103,tui-term=18112"   one port per backend
//   ISONIM_BRIDGE_PORT_OFFSET=300                     every default + 300
//
// This test binds no fixed port: each launcher is a capture server on an
// ephemeral port, and the editor server is pointed at it through the
// environment. Before the override existed, the server kept connecting to
// 8103 and 8112, so the captures saw nothing and the upgrades failed.
//
// Real subprocesses and real TCP; the capture servers answer the upgrade with
// a stub 101 and record the forwarded request line and Host header.
//
// Run: node tools/test-editor-server-bridge-ports.mjs

import { strict as assert } from 'node:assert';
import { spawn } from 'node:child_process';
import { createServer } from 'node:http';
import { connect as netConnect } from 'node:net';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';
import { mkdtempSync, writeFileSync } from 'node:fs';
import { randomBytes } from 'node:crypto';
import { tmpdir } from 'node:os';

const SERVER = join(dirname(fileURLToPath(import.meta.url)), 'editor-server.mjs');
const START_TIMEOUT_MS = 5000;

function startCaptureServer() {
  return new Promise((resolve) => {
    const captured = [];
    const server = createServer();
    server.on('upgrade', (req, socket) => {
      captured.push({ url: req.url, host: req.headers.host });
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

function freePort() {
  return new Promise((resolve) => {
    const s = createServer();
    s.listen(0, '127.0.0.1', () => {
      const p = s.address().port;
      s.close(() => resolve(p));
    });
  });
}

// Spawns the editor server with `env` added. Resolves with the process and
// its output once it is serving, or once it has exited (`exitCode` set).
async function startEditorServer(env) {
  const staticRoot = mkdtempSync(join(tmpdir(), 'editor-server-static-'));
  writeFileSync(join(staticRoot, 'index.html'), 'ok\n', 'utf8');
  // `/tui-bridge` needs a launch token to forward (see
  // test-editor-server-origin-and-token.mjs); any token serves here.
  const tokenFile = join(staticRoot, 'tui-term.token');
  writeFileSync(tokenFile, randomBytes(32).toString('hex') + '\n', { mode: 0o600 });
  const port = await freePort();
  const proc = spawn(process.execPath, [SERVER], {
    env: {
      ...process.env,
      ISONIM_BRIDGE_PORTS: '',
      ISONIM_BRIDGE_PORT_OFFSET: '',
      ISONIM_TUI_TERM_TOKEN_FILE: tokenFile,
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
      // The route listing is printed last; wait for it in full.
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
  return result;
}

function upgrade(port, path) {
  return new Promise((resolve, reject) => {
    const sock = netConnect({ host: '127.0.0.1', port }, () => {
      sock.write(
        // `localhost`, so the launcher's `127.0.0.1:<its port>` shows the
        // Host rewrite.
        `GET ${path} HTTP/1.1\r\nHost: localhost:${port}\r\n` +
          `Origin: http://127.0.0.1:${port}\r\n` +
          'Upgrade: websocket\r\nConnection: Upgrade\r\n' +
          'Sec-WebSocket-Key: ZmFrZWtleQ==\r\nSec-WebSocket-Version: 13\r\n\r\n',
      );
    });
    let buf = '';
    sock.setTimeout(5000, () => sock.destroy(new Error(`upgrade ${path} timed out`)));
    sock.on('data', (c) => {
      buf += c.toString();
      if (buf.includes('\r\n\r\n')) {
        sock.end();
        resolve(buf);
      }
    });
    sock.on('error', reject);
    sock.on('close', () => resolve(buf));
  });
}

const cases = [];
function test(name, fn) {
  cases.push({ name, fn });
}

test('ISONIM_BRIDGE_PORTS moves each named backend', async () => {
  const gpui = await startCaptureServer();
  const term = await startCaptureServer();
  const server = await startEditorServer({
    ISONIM_BRIDGE_PORTS: ` gpui=${gpui.port}, tui-term=${term.port} `,
  });
  try {
    assert.equal(server.exitCode, null, server.stderr);
    const reply = await upgrade(server.port, '/bridge/gpui');
    assert.match(reply, /^HTTP\/1\.1 101/, '/bridge/gpui: ' + reply);
    assert.deepEqual(gpui.captured, [{ url: '/', host: `127.0.0.1:${gpui.port}` }]);
    const termReply = await upgrade(server.port, '/tui-bridge');
    assert.match(termReply, /^HTTP\/1\.1 101/, '/tui-bridge: ' + termReply);
    assert.deepEqual(term.captured, [{ url: '/', host: `127.0.0.1:${term.port}` }]);
    // The startup listing names the ports in use; the others keep defaults.
    assert.match(server.stdout, new RegExp(`/bridge/gpui -> 127\\.0\\.0\\.1:${gpui.port}\\n`));
    assert.match(server.stdout, new RegExp(`/tui-bridge -> 127\\.0\\.0\\.1:${term.port} `));
    assert.match(server.stdout, /\/bridge\/freya -> 127\.0\.0\.1:8104\n/);
    // A backend the table does not name is still not bridged.
    assert.match(await upgrade(server.port, '/bridge/nosuchbackend'), /^HTTP\/1\.1 404/);
  } finally {
    server.proc.kill('SIGTERM');
    gpui.server.close();
    term.server.close();
  }
});

test('ISONIM_BRIDGE_PORT_OFFSET shifts every default port', async () => {
  const freya = await startCaptureServer();
  const offset = freya.port - 8104;
  const server = await startEditorServer({ ISONIM_BRIDGE_PORT_OFFSET: String(offset) });
  try {
    assert.equal(server.exitCode, null, server.stderr);
    const reply = await upgrade(server.port, '/bridge/freya');
    assert.match(reply, /^HTTP\/1\.1 101/, '/bridge/freya: ' + reply);
    assert.deepEqual(freya.captured, [{ url: '/', host: `127.0.0.1:${freya.port}` }]);
    assert.match(server.stdout, new RegExp(`/bridge/gpui -> 127\\.0\\.0\\.1:${8103 + offset}\\n`));
    assert.match(server.stdout, new RegExp(`/tui-bridge -> 127\\.0\\.0\\.1:${8112 + offset} `));
  } finally {
    server.proc.kill('SIGTERM');
    freya.server.close();
  }
});

test('an explicit port wins over the offset', async () => {
  const gpui = await startCaptureServer();
  const server = await startEditorServer({
    ISONIM_BRIDGE_PORT_OFFSET: '300',
    ISONIM_BRIDGE_PORTS: `gpui=${gpui.port}`,
  });
  try {
    assert.equal(server.exitCode, null, server.stderr);
    assert.match(await upgrade(server.port, '/bridge/gpui'), /^HTTP\/1\.1 101/);
    assert.equal(gpui.captured.length, 1);
    assert.match(server.stdout, new RegExp(`/bridge/gpui -> 127\\.0\\.0\\.1:${gpui.port}\\n`));
    assert.match(server.stdout, /\/bridge\/freya -> 127\.0\.0\.1:8404\n/);
  } finally {
    server.proc.kill('SIGTERM');
    gpui.server.close();
  }
});

test('without overrides the ports are the launchers\' defaults', async () => {
  const server = await startEditorServer({});
  try {
    assert.equal(server.exitCode, null, server.stderr);
    const want = {
      tui: 8102, gpui: 8103, freya: 8104, cocoa: 8105, android: 8106, ios: 8107,
    };
    for (const [backend, port] of Object.entries(want)) {
      assert.match(server.stdout, new RegExp(`/bridge/${backend} -> 127\\.0\\.0\\.1:${port}\\n`));
    }
    assert.match(server.stdout, /\/tui-bridge -> 127\.0\.0\.1:8112 /);
  } finally {
    server.proc.kill('SIGTERM');
  }
});

for (const [label, env, message] of [
  ['an unknown backend', { ISONIM_BRIDGE_PORTS: 'gpu=18103' }, /ISONIM_BRIDGE_PORTS.*gpu/],
  ['a port that is not a number', { ISONIM_BRIDGE_PORTS: 'gpui=81o3' }, /ISONIM_BRIDGE_PORTS.*81o3/],
  ['a port out of range', { ISONIM_BRIDGE_PORTS: 'gpui=70000' }, /ISONIM_BRIDGE_PORTS.*70000/],
  ['an entry without a port', { ISONIM_BRIDGE_PORTS: 'gpui' }, /ISONIM_BRIDGE_PORTS.*gpui/],
  ['an offset that is not a number', { ISONIM_BRIDGE_PORT_OFFSET: 'ten' }, /ISONIM_BRIDGE_PORT_OFFSET.*ten/],
  ['an offset past the last port', { ISONIM_BRIDGE_PORT_OFFSET: '60000' }, /ISONIM_BRIDGE_PORT_OFFSET.*60000/],
]) {
  test(`refuses to start on ${label}`, async () => {
    const server = await startEditorServer(env);
    try {
      assert.notEqual(server.exitCode, null, 'the server started: ' + server.stdout);
      assert.notEqual(server.exitCode, 0);
      assert.match(server.stderr, message);
    } finally {
      server.proc.kill('SIGTERM');
    }
  });
}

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
console.log(`${cases.length - failed}/${cases.length} passed`);
process.exit(failed ? 1 : 0);
