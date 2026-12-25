// tools/browser-playwright.mjs
//
// Loads Playwright for the scripts under tools/ from the browser tests'
// install, `tests/browser/node_modules`, which `just browser-deps` installs
// with `npm ci` from the committed `tests/browser/package-lock.json`.
//
// A bare `import("playwright")` from a script here resolves from tools/
// upward, from a root node_modules that nothing installs and no committed
// lock records. This loader reads `@playwright/test` (which exports
// `chromium`, `firefox`, `webkit` and `devices`) from that one install only,
// so every script runs the Playwright version the lock records, and fails
// with the command to run when the install is missing rather than fall back
// to another copy. `tests/test_browser_deps_recipes.sh` checks both.

import { createRequire } from "module";
import { existsSync } from "fs";
import { dirname, join } from "path";
import { fileURLToPath } from "url";

const browserTests = join(
  dirname(fileURLToPath(import.meta.url)),
  "..",
  "tests",
  "browser",
);

export function loadPlaywright() {
  const pkg = join(browserTests, "node_modules", "@playwright", "test");
  if (!existsSync(join(pkg, "package.json"))) {
    throw new Error(
      `Playwright is not installed in ${join(browserTests, "node_modules")}; ` +
        "run `just browser-deps` (npm ci from tests/browser/package-lock.json)",
    );
  }
  return createRequire(join(browserTests, "package.json"))(pkg);
}
