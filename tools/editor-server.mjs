// Editor server with same-origin WebSocket proxying.
//
// Replaces `python3 -m http.server 8091`: the editor page, the daemon API
// and every launcher's WebSocket are reached through this one origin.
//
// This server:
//  * Listens on loopback only (127.0.0.1), like the daemon and the
//    launchers it relays, since it presents the tui-term launcher's launch
//    token on the page's behalf. A reviewer on another machine reaches it
//    through an SSH tunnel (`ssh -L 8091:127.0.0.1:8091 <editor host>`),
//    which keeps the page's origin `http://127.0.0.1:8091`.
//    `EDITOR_SERVER_HOST` may only name 127.0.0.1; any other value stops the
//    server.
//  * Serves the static editor bundle from `build/editor/` on the configured
//    port (default 8091).
//  * Proxies WS upgrades on `/bridge/<backend>` to the matching launcher
//    listening on 127.0.0.1:<port>. The path-based URL means the browser
//    always connects to the same origin as the page; we tunnel inside.
//  * Answers 421, before anything else, a request or upgrade whose `Host`
//    is not exactly one of this server's own (`127.0.0.1:<port>` or
//    `localhost:<port>`, the bound port), or that carries no `Host` or more
//    than one: a page that reached this port under another name is not
//    this server's page.
//  * Refuses, with 403, a WebSocket upgrade whose `Origin` is not exactly
//    this server's own (`http://127.0.0.1:<port>` or
//    `http://localhost:<port>`), a missing `Origin` included, and any other
//    request that carries another `Origin` and is an `/api/` request or
//    uses a method other than GET and HEAD: the proxy serves its own page
//    only. A browser sends `Origin` on every WebSocket handshake and on
//    every cross-origin request that is not a GET or HEAD.
//  * Builds the index page's `isonim-review-api` meta tag from its own
//    origin, HTML-escaped, never from the request's `Host`.
//  * Adds the tui-term launcher's launch token to the upgrade it forwards
//    on `/tui-bridge`: the launcher refuses an upgrade without it. The
//    token is read, at each upgrade, from the file the launcher wrote with
//    `--token-file` (`ISONIM_TUI_TERM_TOKEN_FILE`), so a restarted launcher
//    is picked up. It is never logged, and no reply carries it.
//  * Adds the review daemon's launch token (`X-IsoNim-Review-Token`) to
//    every `/api/` request it forwards, in place of any value the client
//    sent: the daemon answers nothing but `/health` without it. The token
//    is read, at each request, from the daemon's token file:
//    `ISONIM_REVIEW_TOKEN_FILE`, else the daemon's default
//    (`$XDG_RUNTIME_DIR/isonim-review/token-<daemon port>`, or
//    `~/.isonim/run/...` without `XDG_RUNTIME_DIR`). When it cannot be
//    read, or `ISONIM_DAEMON_HOST` is not `localhost` or a loopback IP
//    address as written (the daemon listens on loopback only, and its token
//    goes to no other host), the request is a 502 and nothing is
//    forwarded. `localhost` is reached at 127.0.0.1, never by a name
//    lookup; a daemon on `::1` is named by that address. It is never
//    logged, and no reply carries it.
//
// The editor JS bundle is responsible for producing `ws://<location.host>/bridge/<backend>`
// URLs (see `bridgeUrlForBackend` in src/isonim/editor/streaming_preview.nim).

import { createServer, request as httpRequest } from 'node:http';
import { connect as tcpConnect, isIPv4, isIPv6 } from 'node:net';
import { readFile, stat } from 'node:fs/promises';
import { closeSync, constants as fsConstants, fstatSync, openSync, readSync } from 'node:fs';
import { homedir } from 'node:os';
import { fileURLToPath } from 'node:url';
import { dirname, join, normalize, sep } from 'node:path';

const PORT = Number.parseInt(process.env.PORT || '8091', 10);

// Loopback only: see the header. The variable exists so a launch script can
// state the host explicitly; it cannot widen the bind.
const HOST = '127.0.0.1';
{
  const asked = (process.env.EDITOR_SERVER_HOST || '').trim();
  if (asked !== '' && asked !== HOST) {
    console.error(
      `[editor-server] EDITOR_SERVER_HOST=${asked}: this server listens on ` +
        `${HOST} only (it relays loopback-only launchers and presents their ` +
        `launch token); reach it from elsewhere through an SSH tunnel`,
    );
    process.exit(2);
  }
}

// The tui-term launcher's token file (its `--token-file`). Read at each
// `/tui-bridge` upgrade, never at startup, and never logged.
const TUI_TERM_TOKEN_FILE = process.env.ISONIM_TUI_TERM_TOKEN_FILE || '';
const TOKEN_PROTOCOL_PREFIX = 'isonim-tui-serve.token.';
const ROOT = process.env.EDITOR_STATIC_ROOT
  ? process.env.EDITOR_STATIC_ROOT
  : join(dirname(fileURLToPath(import.meta.url)), '..', 'build', 'editor');

// Daemon HTTP API proxy — forwards /api/* to the local isonim-review
// daemon (default 127.0.0.1:8113). Lets the editor JS bundle call
// /api/design-review/*, /api/agent/*, /api/campaign/* via the SAME
// origin as the editor, so:
//   * cross-machine access works (the daemon stays bound to loopback,
//     this server is the only listener exposed to the LAN);
//   * the browser never makes a cross-port fetch (no CORS headers
//     required on the daemon).
const DAEMON_HOST = process.env.ISONIM_DAEMON_HOST || '127.0.0.1';
const DAEMON_PORT = Number.parseInt(
  process.env.ISONIM_DAEMON_PORT || '8113',
  10,
);

// Whether `host` is `localhost` or a loopback IP address, as written (a name
// or number that only resolves to one is not).
function isLoopbackHost(host) {
  if (host === 'localhost') return true;
  if (isIPv4(host)) return host.split('.')[0] === '127';
  return isIPv6(host) && new URL(`http://[${host}]/`).hostname === '[::1]';
}
const DAEMON_IS_LOOPBACK = isLoopbackHost(DAEMON_HOST);
// The address the proxy connects to. `localhost` is 127.0.0.1, where the
// daemon listens: looked up by name it can also answer `::1`, where another
// listener on the same port would get the token.
const DAEMON_ADDRESS = DAEMON_HOST === 'localhost' ? '127.0.0.1' : DAEMON_HOST;

// The daemon's launch token file: see the header. Read at each `/api/`
// request, never at startup, and never logged.
const REVIEW_TOKEN_HEADER = 'x-isonim-review-token';
const REVIEW_TOKEN_FILE =
  process.env.ISONIM_REVIEW_TOKEN_FILE ||
  join(
    process.env.XDG_RUNTIME_DIR || join(homedir(), '.isonim', 'run'),
    'isonim-review',
    `token-${DAEMON_PORT}`,
  );

// Per-backend launcher port table — the defaults must match
// `bridgePortForBackend` in src/isonim/editor/streaming_preview.nim.
//
// RS-M13: the TUI launcher moved to a separate transport (D/M/P via
// `isonim-tui-serve`) on a new port (8112) and a new proxy route
// (`/tui-bridge`). The historical `tui: 8102` entry stays here for
// one release cycle so the deprecated pixel TUI launcher (built via
// `just build-backends-dev-pixel-tui`) is still proxied if someone
// boots it; new traffic should target `tui-term`.
const DEFAULT_BRIDGE_PORTS = {
  tui: 8102,
  'tui-term': 8112,
  gpui: 8103,
  freya: 8104,
  cocoa: 8105,
  android: 8106,
  ios: 8107,
};

// A run that must not use the default ports (a test given its own port
// range, a second editor on the same host) moves them:
//
//   ISONIM_BRIDGE_PORT_OFFSET=<n>  adds n to every default port;
//   ISONIM_BRIDGE_PORTS=<backend>=<port>[,<backend>=<port>...]
//                                  sets the named backends' ports, and wins
//                                  over the offset for them.
//
// The launchers must listen on the same ports. A value that cannot be read
// stops the server, so a typo never proxies to a port nobody chose.
function bridgePortsFromEnv(env) {
  const fail = (message) => {
    console.error(`[editor-server] ${message}`);
    process.exit(2);
  };
  const isPort = (n) => Number.isInteger(n) && n >= 1 && n <= 65535;
  const ports = { ...DEFAULT_BRIDGE_PORTS };

  const offsetText = (env.ISONIM_BRIDGE_PORT_OFFSET || '').trim();
  if (offsetText !== '') {
    const offset = /^-?\d+$/.test(offsetText) ? Number(offsetText) : NaN;
    for (const backend of Object.keys(ports)) {
      const port = ports[backend] + offset;
      if (!isPort(port)) {
        fail(
          `ISONIM_BRIDGE_PORT_OFFSET=${offsetText}: not an offset that keeps ` +
            `every bridge port (${backend} ${ports[backend]}) within 1-65535`,
        );
      }
      ports[backend] = port;
    }
  }

  const listText = (env.ISONIM_BRIDGE_PORTS || '').trim();
  if (listText !== '') {
    for (const entry of listText.split(',')) {
      const match = entry.trim().match(/^([a-z-]+)=(\d+)$/);
      const port = match ? Number(match[2]) : NaN;
      if (!match || !isPort(port)) {
        fail(
          `ISONIM_BRIDGE_PORTS: "${entry.trim()}" is not <backend>=<port> ` +
            `with a port in 1-65535`,
        );
      }
      if (!Object.hasOwn(DEFAULT_BRIDGE_PORTS, match[1])) {
        fail(
          `ISONIM_BRIDGE_PORTS: unknown backend "${match[1]}" (known: ` +
            `${Object.keys(DEFAULT_BRIDGE_PORTS).join(', ')})`,
        );
      }
      ports[match[1]] = port;
    }
  }
  return ports;
}

const BRIDGE_PORTS = bridgePortsFromEnv(process.env);

const MIME = {
  '.html': 'text/html; charset=utf-8',
  '.js': 'application/javascript; charset=utf-8',
  '.mjs': 'application/javascript; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.json': 'application/json; charset=utf-8',
  '.png': 'image/png',
  '.svg': 'image/svg+xml',
  '.ico': 'image/x-icon',
};

function mimeFor(path) {
  const dot = path.lastIndexOf('.');
  if (dot < 0) return 'application/octet-stream';
  return MIME[path.substring(dot)] || 'application/octet-stream';
}

async function safePath(reqUrl) {
  let p = decodeURIComponent(reqUrl.split('?')[0]);
  if (p === '/' || p === '') p = '/index.html';
  // Strip any leading slashes then resolve to prevent escape.
  p = normalize(p).replace(/^[/\\]+/, '');
  const full = join(ROOT, p);
  // Ensure resolved path is still inside ROOT.
  if (!full.startsWith(ROOT + sep) && full !== ROOT) {
    return null;
  }
  try {
    const s = await stat(full);
    if (s.isDirectory()) {
      // Serve index.html from directories.
      return safePath('/' + p.replace(/\/+$/, '') + '/index.html');
    }
    return full;
  } catch {
    return null;
  }
}

// Proxy /api/* HTTP requests to the daemon. Streams request and
// response bodies bidirectionally; preserves headers verbatim except
// for `host`, which we rewrite to the daemon's address so the daemon
// sees the request as local, `origin`, which is dropped, and the
// daemon's launch token, which is this server's own (see the header).
function proxyToDaemon(req, res) {
  const token = DAEMON_IS_LOOPBACK
    ? readTokenFile(REVIEW_TOKEN_FILE, /^([0-9a-f]{64})\n?$/)
    : null;
  if (token === null) {
    req.resume();
    res.writeHead(502, { 'content-type': 'text/plain' });
    res.end('Editor daemon token unavailable');
    return;
  }
  const headers = { ...req.headers };
  headers[REVIEW_TOKEN_HEADER] = token;
  delete headers.host;
  // An IPv6 address goes in brackets and in its short form: a daemon started
  // on `::1` answers to `[::1]:<port>` and refuses the bare address.
  const name = isIPv6(DAEMON_HOST) ? new URL(`http://[${DAEMON_HOST}]/`).hostname : DAEMON_HOST;
  headers.host = `${name}:${DAEMON_PORT}`;
  // The browser's `Origin` was checked here (`refusedByOrigin`). The
  // daemon admits only the origins it is told to and refuses any other, so
  // it is not forwarded: to the daemon this is a same-host client.
  delete headers.origin;

  const upstream = httpRequest(
    {
      host: DAEMON_ADDRESS,
      port: DAEMON_PORT,
      method: req.method,
      path: req.url,
      headers,
    },
    (upRes) => {
      res.writeHead(upRes.statusCode || 502, upRes.headers);
      upRes.pipe(res);
    },
  );
  upstream.on('error', (e) => {
    if (!res.headersSent) {
      res.writeHead(502, { 'content-type': 'text/plain' });
    }
    res.end(`daemon proxy error: ${e.message}`);
  });
  // A page that leaves ends its request at the daemon too. Otherwise an event
  // stream it was reading stays open there for as long as this server runs.
  res.on('close', () => upstream.destroy());
  req.pipe(upstream);
}

// Rewrite `index.html` on the fly to inject a `<meta
// name="isonim-review-api">` tag pointing at this same-origin server,
// so the editor's `daemon_discovery` resolves to the proxy rather than
// to `<location.host-without-port>:8113` (the latter only works when
// the daemon is bound to the LAN, which it isn't by default).
//
// CHRM-M6 opt-in: when `ISONIM_REVIEW_API_FOR_SCREENSHOTS` is set
// (the editor-screenshot.mjs daemon path), the meta tag content is
// REPLACED with that env var's value rather than `http://<host>`. The
// daemon spawned by editor-screenshot.mjs binds to a per-run ephemeral
// port (parsed via the READY handshake) — pointing the editor at it
// directly means the editor's `daemon_discovery` fetches go straight
// to that daemon (not through the proxy on this server). The daemon
// grants that cross-port fetch only to the origins its
// `ISONIM_REVIEW_ALLOWED_ORIGINS` names, which editor-screenshot.mjs sets
// to this server's origin.
const REVIEW_API_OVERRIDE_FOR_SCREENSHOTS =
  process.env.ISONIM_REVIEW_API_FOR_SCREENSHOTS || "";

function escapeAttribute(text) {
  return text
    .replace(/&/g, '&amp;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&#39;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;');
}

// `origin` is one of this server's own origins (`ownOriginFor`), never a
// value read from the request.
function injectDaemonMeta(html, origin) {
  const apiBase =
    REVIEW_API_OVERRIDE_FOR_SCREENSHOTS.length > 0
      ? REVIEW_API_OVERRIDE_FOR_SCREENSHOTS
      : origin;
  const tag = `<meta name="isonim-review-api" content="${escapeAttribute(apiBase)}">`;
  return html.replace(/<head>/i, `<head>\n    ${tag}`);
}

// This server's own hosts and origins, once it is bound: the loopback
// spellings of the bound port. An origin is an exact string match, no
// prefix or case folding; a host compares without letter case, as host
// names do.
let ownHosts = new Set();
let ownOrigins = new Set();

function originIsOwn(origin) {
  return typeof origin === 'string' && ownOrigins.has(origin);
}

// The request's `Host`, lowercased, when it is exactly one of this server's
// own and sent once; `null` otherwise. Node keeps only the first of several
// `Host` lines in `req.headers`, so they are counted in `rawHeaders`.
function ownHostOf(req) {
  let count = 0;
  for (let i = 0; i < req.rawHeaders.length; i += 2) {
    if (req.rawHeaders[i].toLowerCase() === 'host') count += 1;
  }
  if (count !== 1 || typeof req.headers.host !== 'string') return null;
  const host = req.headers.host.toLowerCase();
  return ownHosts.has(host) ? host : null;
}

// The own origin a request with own host `host` was made to.
function ownOriginFor(host) {
  return `http://${host}`;
}

// A request this server refuses because of its `Origin`: see the header.
function refusedByOrigin(req, url) {
  const origin = req.headers.origin;
  if (origin === undefined) return false;
  const reads = req.method === 'GET' || req.method === 'HEAD';
  if (reads && !url.startsWith('/api/')) return false;
  return !originIsOwn(origin);
}

// A launch token, read now from the token file at `path`, whose whole text
// must match `form` (its first group is the token). `null` when the path is
// unset or the file is missing or holds anything else; the caller answers
// 502 without saying more. The file must be a regular file, not a symlink
// (opened with `O_NOFOLLOW`), owned by this user and of mode 0600, as the
// daemon and the launcher write it; anything else is refused the same way.
function readTokenFile(path, form) {
  if (path === '') return null;
  let fd;
  try {
    fd = openSync(
      path,
      fsConstants.O_RDONLY | fsConstants.O_NOFOLLOW | fsConstants.O_NONBLOCK | fsConstants.O_NOCTTY,
    );
  } catch {
    return null;
  }
  let text;
  try {
    const st = fstatSync(fd);
    if (!st.isFile() || st.uid !== process.getuid() || (st.mode & 0o777) !== 0o600) return null;
    const buf = Buffer.alloc(128);
    const n = readSync(fd, buf, 0, buf.length, 0);
    text = buf.subarray(0, n).toString('latin1');
  } catch {
    return null;
  } finally {
    closeSync(fd);
  }
  const match = form.exec(text);
  return match ? match[1] : null;
}

// The tui-term launcher's token: 64 lowercase hex digits and a newline.
function readTuiTermToken() {
  return readTokenFile(TUI_TERM_TOKEN_FILE, /^([0-9a-f]{64})\n$/);
}

// The `Sec-WebSocket-Protocol` value to send upstream: what the browser
// offered, without any token entry of its own, then this launcher's token.
function withLaunchToken(offered, token) {
  const entries = (Array.isArray(offered) ? offered.join(',') : offered || '')
    .split(',')
    .map((e) => e.trim())
    .filter((e) => e !== '' && !e.startsWith(TOKEN_PROTOCOL_PREFIX));
  entries.push(TOKEN_PROTOCOL_PREFIX + token);
  return entries.join(', ');
}

const server = createServer(async (req, res) => {
  const url = req.url || '/';
  // This server's own host only, before anything else: see the header.
  const host = ownHostOf(req);
  if (host === null) {
    res.writeHead(421, { 'content-type': 'text/plain', connection: 'close' });
    res.end('misdirected request: not this server\'s host');
    return;
  }
  // A request another page's script sent carries that page's `Origin`.
  if (refusedByOrigin(req, url)) {
    res.writeHead(403, { 'content-type': 'text/plain' });
    res.end('forbidden: foreign origin');
    return;
  }
  // Daemon HTTP API proxy — anything under /api/* goes to the daemon.
  if (url.startsWith('/api/')) {
    proxyToDaemon(req, res);
    return;
  }

  const full = await safePath(url);
  if (!full) {
    res.writeHead(404, { 'content-type': 'text/plain' });
    res.end('not found');
    return;
  }
  try {
    let body = await readFile(full);
    const contentType = mimeFor(full);
    // Inject the daemon meta tag into the index page so the editor
    // bundle's daemon discovery resolves to this same-origin server.
    if (full.endsWith('index.html')) {
      body = Buffer.from(injectDaemonMeta(body.toString('utf-8'), ownOriginFor(host)), 'utf-8');
    }
    res.writeHead(200, {
      'content-type': contentType,
      'cache-control': 'no-store',
    });
    res.end(body);
  } catch (e) {
    res.writeHead(500, { 'content-type': 'text/plain' });
    res.end('read error');
  }
});

server.on('upgrade', (req, clientSocket, head) => {
  // This server's own host and origin only, before any routing: see the
  // header.
  if (ownHostOf(req) === null) {
    clientSocket.write(
      'HTTP/1.1 421 Misdirected Request\r\nContent-Type: text/plain\r\n' +
        'Connection: close\r\n\r\nmisdirected request: not this server\'s host',
    );
    clientSocket.destroy();
    return;
  }
  if (!originIsOwn(req.headers.origin)) {
    clientSocket.write(
      'HTTP/1.1 403 Forbidden\r\nContent-Type: text/plain\r\n' +
        'Connection: close\r\n\r\nforbidden: foreign or missing origin',
    );
    clientSocket.destroy();
    return;
  }
  // Path-based bridge routing: /bridge/tui -> 127.0.0.1:8102, etc.
  // (the defaults; see BRIDGE_PORTS for the overrides).
  //
  // RS-M13 adds a parallel `/tui-bridge` route (the new D/M/P
  // terminal transport on port 8112). Same proxy mechanics — the path
  // is rewritten to `/` before forwarding so the launcher sees a
  // direct-client request.
  const url = req.url || '';
  let backend = null;
  const tuiBridgeMatch = url.match(/^\/tui-bridge(?:\/.*)?$/);
  if (tuiBridgeMatch) {
    backend = 'tui-term';
  } else {
    const bridgeMatch = url.match(/^\/bridge\/([a-z]+)(?:\/.*)?$/);
    if (bridgeMatch) {
      backend = bridgeMatch[1];
    }
  }
  if (!backend) {
    clientSocket.write('HTTP/1.1 404 Not Found\r\n\r\n');
    clientSocket.destroy();
    return;
  }
  const port = BRIDGE_PORTS[backend];
  if (!port) {
    clientSocket.write('HTTP/1.1 404 Not Found\r\n\r\n');
    clientSocket.destroy();
    return;
  }
  // The tui-term launcher requires its launch token on the upgrade.
  let protocols = req.headers['sec-websocket-protocol'];
  if (backend === 'tui-term') {
    const token = readTuiTermToken();
    if (token === null) {
      clientSocket.write(
        'HTTP/1.1 502 Bad Gateway\r\nContent-Type: text/plain\r\n' +
          'Connection: close\r\n\r\nlauncher tui-term: no launch token ' +
          '(start it with --token-file and set ISONIM_TUI_TERM_TOKEN_FILE)',
      );
      clientSocket.destroy();
      return;
    }
    protocols = withLaunchToken(protocols, token);
  }
  // Open a TCP socket to the launcher and forward the upgrade request
  // verbatim. After the launcher's 101 response, both sides just pipe
  // raw bytes (RFC 6455 framing is opaque to us).
  const upstream = tcpConnect({ host: '127.0.0.1', port }, () => {
    // Rebuild the HTTP/1.1 request preserving headers but rewriting Host
    // and the path (strip the /bridge/<backend> prefix so the launcher
    // sees `/` like a direct client would).
    const lines = [];
    lines.push(`GET / HTTP/1.1`);
    for (const [k, v] of Object.entries(req.headers)) {
      if (k.toLowerCase() === 'host') {
        lines.push(`Host: 127.0.0.1:${port}`);
      } else if (k.toLowerCase() === 'sec-websocket-protocol') {
        // Rebuilt below (with the tui-term token where it applies).
      } else {
        const values = Array.isArray(v) ? v : [v];
        for (const vv of values) lines.push(`${k}: ${vv}`);
      }
    }
    if (protocols) lines.push(`Sec-WebSocket-Protocol: ${protocols}`);
    lines.push('\r\n');
    upstream.write(lines.join('\r\n'));
    if (head && head.length) upstream.write(head);
    upstream.pipe(clientSocket);
    clientSocket.pipe(upstream);
  });
  upstream.on('error', (e) => {
    try {
      clientSocket.write(
        `HTTP/1.1 502 Bad Gateway\r\nContent-Type: text/plain\r\n\r\n` +
          `launcher ${backend} unreachable: ${e.message}`,
      );
    } catch {}
    clientSocket.destroy();
  });
  clientSocket.on('error', () => upstream.destroy());
  clientSocket.on('close', () => upstream.destroy());
});

server.listen(PORT, HOST, () => {
  // Read back from the socket, so the line states the bind that happened.
  const bound = server.address();
  ownHosts = new Set([`127.0.0.1:${bound.port}`, `localhost:${bound.port}`]);
  ownOrigins = new Set([...ownHosts].map(ownOriginFor));
  console.log(
    `[editor-server] serving ${ROOT} on http://${bound.address}:${bound.port}`,
  );
  console.log(`[editor-server] /api/* -> ${DAEMON_HOST}:${DAEMON_PORT}  (isonim-review daemon)`);
  console.log(`[editor-server] bridge routes:`);
  for (const [k, v] of Object.entries(BRIDGE_PORTS)) {
    if (k === 'tui-term') {
      console.log(`  /tui-bridge -> 127.0.0.1:${v}  (xterm.js terminal)`);
    } else {
      console.log(`  /bridge/${k} -> 127.0.0.1:${v}`);
    }
  }
});
