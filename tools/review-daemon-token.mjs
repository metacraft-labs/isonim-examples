// tools/review-daemon-token.mjs
//
// Gives a Playwright browser context the review daemon's launch token
// (`X-IsoNim-Review-Token`) on its requests to the daemon, and on no other
// request: the page's own origin, a CDN or any other host never sees it.
// `editor-screenshot.mjs` uses it for the pages that call its daemon
// directly; `test-review-daemon-token-scope.mjs` tests it.

export const REVIEW_TOKEN_HEADER = "X-IsoNim-Review-Token";

// `daemonUrl` is the daemon's base URL (`http://127.0.0.1:<port>`). Call
// before the context's first page navigates.
//
// A request to the daemon's origin is sent from here, with the token, one
// step at a time: when the daemon's answer points to another URL on its own
// origin, that URL is asked here in turn, and the final answer is handed to
// the page. An answer that points to any other origin is refused, so every
// request that carries the token is to the daemon's exact origin.
//
// The daemon's two event streams, which never end and so cannot be answered
// whole, go on with the token as the browser sent them: a POST to one of
// `STREAM_PATHS` that asks for `text/event-stream`. Those routes answer with
// the stream itself and never point elsewhere; the browser would follow such
// an answer with the token, so a route that may do so doesn't belong in the
// list. Asking for an event stream anywhere else changes
// nothing: the request is sent from here like any other.
const MAX_STEPS = 20;
const STREAM_PATHS = new Set(["/api/agent/prompts", "/api/campaign/start"]);

function isDaemonStream(request, headers) {
  return request.method() === "POST"
    && STREAM_PATHS.has(new URL(request.url()).pathname)
    && (headers.accept || "").includes("text/event-stream");
}

export async function sendReviewTokenToDaemon(context, daemonUrl, token) {
  const origin = new URL(daemonUrl).origin;
  await context.route(
    (url) => url.origin === origin,
    async (route) => {
      const request = route.request();
      const headers = { ...request.headers(), [REVIEW_TOKEN_HEADER]: token };
      if (isDaemonStream(request, headers)) {
        return route.continue({ headers });
      }
      let url = request.url();
      let method = request.method();
      for (let step = 0; ; step++) {
        const response = await route.fetch({
          url, method, headers, maxRedirects: 0,
          ...(method === request.method() ? {} : { postData: "" }),
        });
        const status = response.status();
        const location = response.headers().location;
        if (status < 300 || status >= 400 || location === undefined) {
          return route.fulfill({ response });
        }
        const next = new URL(location, url);
        if (next.origin !== origin || step >= MAX_STEPS) {
          return route.abort("blockedbyclient");
        }
        if (status === 303 || ((status === 301 || status === 302) && method === "POST")) {
          method = "GET";
        }
        url = next.href;
      }
    },
  );
}
