// tools/test-review-daemon-token-scope.mjs — a browser context given the
// review daemon's launch token (`review-daemon-token.mjs`, as
// `editor-screenshot.mjs` gives it) sends it on its requests to the
// daemon's origin and on no other (SEC-972).
//
// A real Chromium (Playwright) loads a page from one server that pulls a
// stylesheet and a script from a second one, the way the editor pages pull
// the Tailwind CDN, and an image and a `fetch` from a third, the daemon. All
// three are capture servers on ephemeral 127.0.0.1 ports. The claims:
//
//   1. Every request the daemon receives carries exactly the token.
//   2. No request to the page's server or the CDN carries the header.
//   3. Each server was reached (the page, both CDN files, the daemon's image
//      and fetch), so the absence in 2 is not an empty capture.
//
// A second test (SEC-1253): when the daemon answers an image, a `fetch` and a
// navigation by sending the page on to another 127.0.0.1 origin, that origin
// receives nothing (the page is not sent on) and never the header; an answer
// that points to another URL on the daemon's origin is followed, and that
// request carries the token too.
import test from "node:test";
import assert from "node:assert/strict";
import { createServer } from "node:http";
import { randomBytes } from "node:crypto";
import { loadPlaywright } from "./browser-playwright.mjs";
import { REVIEW_TOKEN_HEADER, sendReviewTokenToDaemon } from "./review-daemon-token.mjs";

const HEADER = REVIEW_TOKEN_HEADER.toLowerCase();

function capture(answer) {
  const seen = [];
  const server = createServer((req, res) => {
    seen.push({ path: req.url, token: req.headers[HEADER] });
    req.resume();
    answer(req, res);
  });
  return new Promise((resolve) => server.listen(0, "127.0.0.1", () =>
    resolve({ server, seen, port: server.address().port })));
}

test("test_the_launch_token_goes_to_the_daemon_and_no_other_origin", async () => {
  const { chromium } = loadPlaywright();
  const token = randomBytes(32).toString("hex");
  const daemon = await capture((req, res) => {
    res.writeHead(200, { "access-control-allow-origin": "*", "content-type": "text/plain" });
    res.end("ok");
  });
  const cdn = await capture((req, res) => {
    const css = req.url.endsWith(".css");
    res.writeHead(200, { "content-type": css ? "text/css" : "text/javascript" });
    res.end(css ? "body { margin: 0 }" : "window.cdnLoaded = true;");
  });
  const page = await capture((req, res) => {
    res.writeHead(200, { "content-type": "text/html" });
    res.end(`<!doctype html><html><head>
      <link rel="stylesheet" href="http://127.0.0.1:${cdn.port}/cdn.css">
      <script src="http://127.0.0.1:${cdn.port}/cdn.js"></script>
      </head><body><img src="http://127.0.0.1:${daemon.port}/thumb.png">
      <script>fetch("http://127.0.0.1:${daemon.port}/api/state")
        .then((r) => r.text()).then((t) => { document.title = "fetched:" + t; });</script>
      </body></html>`);
  });
  const browser = await chromium.launch({
    headless: true,
    ...(process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE
      ? { executablePath: process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE } : {}),
  });
  try {
    const context = await browser.newContext();
    await sendReviewTokenToDaemon(context, `http://127.0.0.1:${daemon.port}`, token);
    const tab = await context.newPage();
    await tab.goto(`http://127.0.0.1:${page.port}/`);
    await tab.waitForFunction(() => document.title === "fetched:ok" && window.cdnLoaded === true);
    await tab.waitForFunction(() => document.images[0].complete);
  } finally {
    await browser.close();
    for (const s of [daemon, cdn, page]) s.server.close();
  }
  // 3: every server was reached.
  assert.ok(page.seen.some((r) => r.path === "/"), JSON.stringify(page.seen));
  assert.ok(cdn.seen.some((r) => r.path === "/cdn.css"), JSON.stringify(cdn.seen));
  assert.ok(cdn.seen.some((r) => r.path === "/cdn.js"), JSON.stringify(cdn.seen));
  assert.ok(daemon.seen.some((r) => r.path === "/thumb.png"), JSON.stringify(daemon.seen));
  assert.ok(daemon.seen.some((r) => r.path === "/api/state"), JSON.stringify(daemon.seen));
  // 1: the daemon got the token on every request.
  for (const r of daemon.seen) assert.equal(r.token, token, r.path);
  // 2: nobody else got the header.
  for (const r of [...page.seen, ...cdn.seen]) assert.equal(r.token, undefined, r.path);
});

test("test_the_daemon_cannot_send_the_page_on_with_the_token", async () => {
  const { chromium } = loadPlaywright();
  const token = randomBytes(32).toString("hex");
  const other = await capture((req, res) => {
    res.writeHead(200, { "access-control-allow-origin": "*", "content-type": "text/plain" });
    res.end("other");
  });
  const elsewhere = `http://127.0.0.1:${other.port}`;
  const daemon = await capture((req, res) => {
    const to = { "/go-image": `${elsewhere}/image.png`, "/go-fetch": `${elsewhere}/api/state`,
                 "/go-page": `${elsewhere}/page`, "/same": "/ok" }[req.url];
    res.writeHead(to ? 302 : 200, { "access-control-allow-origin": "*",
                                    "content-type": "text/plain", ...(to ? { location: to } : {}) });
    res.end(to ? "" : "ok");
  });
  const page = await capture((req, res) => {
    res.writeHead(200, { "content-type": "text/html" });
    res.end(`<!doctype html><html><body><img src="http://127.0.0.1:${daemon.port}/go-image">
      <script>
        const d = "http://127.0.0.1:${daemon.port}";
        fetch(d + "/go-fetch").then(() => "reached", () => "refused")
          .then((a) => fetch(d + "/same").then((r) => r.text()).then((t) => { document.title = a + ":" + t; }));
      </script></body></html>`);
  });
  const browser = await chromium.launch({
    headless: true,
    ...(process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE
      ? { executablePath: process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE } : {}),
  });
  try {
    const context = await browser.newContext();
    await sendReviewTokenToDaemon(context, `http://127.0.0.1:${daemon.port}`, token);
    const tab = await context.newPage();
    await tab.goto(`http://127.0.0.1:${page.port}/`);
    await tab.waitForFunction(() => document.title.endsWith(":ok"));
    await tab.waitForFunction(() => document.images[0].complete);
    await tab.goto(`http://127.0.0.1:${daemon.port}/go-page`).catch(() => {});
  } finally {
    await browser.close();
    for (const s of [daemon, other, page]) s.server.close();
  }
  // The other origin never receives the header.
  for (const r of other.seen) assert.equal(r.token, undefined, `${r.path} carried the header`);
  // The page is not sent on to it at all.
  assert.deepEqual(other.seen.map((r) => r.path), [], JSON.stringify(other.seen));
  // The daemon was asked for each, with the token; the answer that stays on
  // its origin was followed.
  for (const p of ["/go-image", "/go-fetch", "/go-page", "/same", "/ok"]) {
    assert.ok(daemon.seen.some((r) => r.path === p), `${p} not reached: ${JSON.stringify(daemon.seen)}`);
  }
  for (const r of daemon.seen) assert.equal(r.token, token, r.path);
});
