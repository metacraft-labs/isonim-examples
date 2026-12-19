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
export async function sendReviewTokenToDaemon(context, daemonUrl, token) {
  const origin = new URL(daemonUrl).origin;
  await context.route(
    (url) => url.origin === origin,
    (route) => route.continue({
      headers: { ...route.request().headers(), [REVIEW_TOKEN_HEADER]: token },
    }),
  );
}
