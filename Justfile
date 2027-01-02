## Justfile - isonim-examples.

set shell := ["bash", "-eu", "-o", "pipefail", "-c"]

# `{{rq}}`: the RunQuota bridge (see runquota.just). `build` and `test` run the
# Reprobuild graph in `repro.nim`, which leases every action itself; every other
# recipe that runs `nim`, `node`, `npx` or `nix build` itself puts `{{rq}}` in
# front of that command, so it takes a lease from the host's shared budget
# where RunQuota is installed and runs unchanged where it is not. The editor's
# long-running server (`editor-serve`, `editor-serve-all`) is not prefixed: it
# would hold a lease for as long as it serves; the builds those recipes run
# first take their own. `just test-runquota-bridge` checks that each bridged
# recipe does.
import 'runquota.just'

alias t := test
alias fmt := format

# Sibling-repo paths are wired in `config.nims` (so direct `nim c`
# invocations outside `just` resolve them too); the only explicit
# search path here is `tests/` so per-test helpers under
# `tests/helpers/` resolve via `import ./helpers/...` in driver tests.
src-paths := "--path:tests"
nim-flags := "--styleCheck:usages --styleCheck:error"


# Test list — every top-level `tests/test_*.nim` (helpers under
# `tests/helpers/` are libraries, not tests, and intentionally
# excluded by anchoring the glob at the `tests/` root).
tests := `find tests -maxdepth 1 -type f -name 'test_*.nim' | sort | tr '\n' ' '`

# Build through the Reprobuild graph (`repro.nim`), which takes a RunQuota
# lease for each action: every test binary of the `tests` list at each point
# `test-orc` runs (orc release and debug), the async-perf backend variant and
# the JS test bundles. The demo launchers are built by `just build-backends`.
build:
    repro build

# Run every test through the Reprobuild graph (`repro test`). It runs what
# `test-matrix` runs: each test of the `tests` list at the `test-orc` points,
# the async-perf backend matrix and `test-js`. `repro.nim` reads those
# recipes from this file and refuses to evaluate when it cannot model one of
# their lines, so a test added here runs under `just test` too.
test:
    repro test

# The same tests as `test`, compiled and run directly with the compiler in the
# dev shell (no `repro` needed): the recipe `just test` was before it ran the
# graph. Each compile and run takes a RunQuota lease through `{{rq}}`.
test-matrix: test-orc test-async-perf-matrix test-js

# Runs EVERY entry and reports at the end. `set shell := [... -e ...]`
# above would otherwise abort this loop at the FIRST failing file, hiding
# every later result behind whichever test happens to sort first --
# swapping one mask (the pre-pipefail `tee` that discarded exit codes) for
# another. Failures are collected, not discarded: the recipe still exits
# non-zero, and it names every file that failed.
test-unit:
    #!/usr/bin/env bash
    set -euo pipefail
    mkdir -p test-logs
    failed=()
    for t in {{tests}}; do
      echo "[unit] $t"
      if ! {{rq}} nim c {{nim-flags}} {{src-paths}} --mm:orc -d:release -r "$t" 2>&1 | tee -a test-logs/test-unit.log; then
        failed+=("$t")
      fi
    done
    if [ ${#failed[@]} -gt 0 ]; then
      printf '%s\n' "${#failed[@]} file(s) FAILED:" "${failed[@]}" >&2
      exit 1
    fi

# Runs EVERY entry and reports at the end. `set shell := [... -e ...]`
# above would otherwise abort this loop at the FIRST failing file, hiding
# every later result behind whichever test happens to sort first --
# swapping one mask (the pre-pipefail `tee` that discarded exit codes) for
# another. Failures are collected, not discarded: the recipe still exits
# non-zero, and it names every file that failed.
test-integration:
    #!/usr/bin/env bash
    set -euo pipefail
    mkdir -p test-logs
    failed=()
    for t in {{tests}}; do
      echo "[integration] $t"
      if ! {{rq}} nim c {{nim-flags}} {{src-paths}} --mm:orc -d:release --threads:on -r "$t" 2>&1 | tee -a test-logs/test-integration.log; then
        failed+=("$t")
      fi
    done
    if [ ${#failed[@]} -gt 0 ]; then
      printf '%s\n' "${#failed[@]} file(s) FAILED:" "${failed[@]}" >&2
      exit 1
    fi

test-orc:
    just _matrix orc release on
    just _matrix orc debug on

test-arc:
    just _matrix arc release on

test-refc:
    just _matrix refc release on

test-threads-off:
    just _matrix orc release off

test-all: test-orc test-arc test-refc test-threads-off test-js

# The tests written for the JS target, compiled with `nim js -d:nodejs` and
# run under Node through isonim's `tools/run_nim_js_test.py`, which fails the
# run on a failure marker in the output as well as on a non-zero exit (Nim's
# JS unittest does not reliably set the exit code). The list is explicit
# rather than the `tests` glob because the other tests are synchronous C
# tests, written for and run by the native recipes above, not for JS. Add a
# test here when it is written to run on JS.
js-tests := "tests/test_actions_save_and_build.nim tests/test_task_web_end_to_end.nim"

# Runs EVERY entry and reports at the end, like the C recipes above.
test-js:
    #!/usr/bin/env bash
    set -euo pipefail
    mkdir -p test-logs build/js-tests
    failed=()
    for t in {{js-tests}}; do
      echo "[js/node] $t"
      out="build/js-tests/$(basename "$t" .nim).js"
      if ! { {{rq}} nim js -d:nodejs {{nim-flags}} {{src-paths}} --out:"$out" "$t" \
             && python3 ../isonim/tools/run_nim_js_test.py "$out"; } 2>&1 | tee -a test-logs/test-js.log; then
        failed+=("$t")
      fi
    done
    if [ ${#failed[@]} -gt 0 ]; then
      printf '%s\n' "${#failed[@]} file(s) FAILED:" "${failed[@]}" >&2
      exit 1
    fi

# --- EX-M18: fake-time async perf demo, across the native async backends ---
#
# The canonical fake-time test (tests/test_async_perf_demo.nim) is the
# teaching artifact for testing async ViewModels. It exercises 100
# mixed simulated DB ops and asserts the suite completes in well under
# 100 ms wall-clock — orders of magnitude faster than the 3-5 seconds
# those ops would burn against a real event loop.
#
# The fake-time invariant must hold across every async backend
# nim-everywhere supports. The matrix below mirrors the structure of
# nim-everywhere's own `test-async-*` recipes.

test-async-perf:
    {{rq}} nim c {{nim-flags}} {{src-paths}} --mm:orc -d:release \
        -r tests/test_async_perf_demo.nim

test-async-perf-asyncdispatch:
    {{rq}} nim c {{nim-flags}} {{src-paths}} --mm:orc -d:release \
        -d:asyncBackend=asyncdispatch \
        -r tests/test_async_perf_demo.nim

# chronos is an optional dep — gate behind a `nim check` probe so the
# matrix degrades gracefully when chronos isn't on the nimble path.
test-async-perf-chronos:
    @if {{rq}} nim check --hints:off {{src-paths}} -d:asyncBackend=chronos \
        tests/test_async_perf_demo.nim >/dev/null 2>&1; then \
      {{rq}} nim c {{nim-flags}} {{src-paths}} --mm:orc -d:release \
          -d:asyncBackend=chronos \
          -r tests/test_async_perf_demo.nim; \
    else \
      echo "[test-async-perf-chronos] chronos not on nimble path; skipping"; \
    fi

test-async-perf-matrix: test-async-perf test-async-perf-asyncdispatch test-async-perf-chronos

# Runs EVERY entry and reports at the end. `set shell := [... -e ...]`
# above would otherwise abort this loop at the FIRST failing file, hiding
# every later result behind whichever test happens to sort first --
# swapping one mask (the pre-pipefail `tee` that discarded exit codes) for
# another. Failures are collected, not discarded: the recipe still exits
# non-zero, and it names every file that failed.
_matrix mm mode threads:
    #!/usr/bin/env bash
    set -euo pipefail
    mkdir -p test-logs
    failed=()
    for t in {{tests}}; do
      echo "[{{mm}}/{{mode}}/threads:{{threads}}] $t"
      if ! {{rq}} nim c {{nim-flags}} {{src-paths}} --mm:{{mm}} -d:{{mode}} --threads:{{threads}} -r "$t" 2>&1 | tee -a test-logs/{{mm}}-{{mode}}-threads-{{threads}}.log; then
        failed+=("$t")
      fi
    done
    if [ ${#failed[@]} -gt 0 ]; then
      printf '%s\n' "${#failed[@]} file(s) FAILED:" "${failed[@]}" >&2
      exit 1
    fi

lint: lint-nim lint-nix lint-markdown lint-justfile

# Runs EVERY entry and reports at the end. `set shell := [... -e ...]`
# above would otherwise abort this loop at the FIRST failing file, hiding
# every later result behind whichever test happens to sort first --
# swapping one mask (the pre-pipefail `tee` that discarded exit codes) for
# another. Failures are collected, not discarded: the recipe still exits
# non-zero, and it names every file that failed.
lint-nim:
    #!/usr/bin/env bash
    set -euo pipefail
    mkdir -p test-logs
    failed=()
    for t in {{tests}}; do
      echo "Checking $t"
      if ! {{rq}} nim check {{nim-flags}} {{src-paths}} --mm:orc "$t" 2>&1 | tee -a test-logs/lint-nim.log; then
        failed+=("$t")
      fi
    done
    if [ ${#failed[@]} -gt 0 ]; then
      printf '%s\n' "${#failed[@]} file(s) FAILED:" "${failed[@]}" >&2
      exit 1
    fi

lint-nix:
    nixfmt --check flake.nix

lint-markdown:
    @if command -v markdownlint-cli2 >/dev/null 2>&1; then \
      markdownlint-cli2 "**/*.md" "#**/node_modules/**" "#test-logs/**" || true; \
    else \
      echo "markdownlint-cli2 not available; skipping"; \
    fi

# The recipe graph as `just` parses it: every recipe that runs something from
# `tests/browser`, or a script under `tools/` that loads Playwright, must
# depend on `browser-deps`, which installs its `node_modules`, and those
# scripts must load Playwright from there
# (`tests/test_browser_deps_recipes.sh`).
lint-justfile:
    bash tests/test_browser_deps_recipes.sh

format: format-nim format-nix

format-nim:
    @if command -v nimpretty >/dev/null 2>&1; then \
      nimpretty tests/*.nim; \
    else \
      echo "nimpretty not available; skipping Nim formatting"; \
    fi

format-nix:
    nixfmt flake.nix

bump-version version:
    sed -i 's/^version[[:space:]]*=.*/version       = "{{version}}"/' isonim_examples.nimble

bench *FLAGS:
    @echo "isonim-examples has no benchmark suite yet."

bench-quick:
    just bench --quick

clean:
    rm -rf test-logs nim-cache build

# --- IsoNim Editor (EX-M14) ---
#
# The editor instance ships a single Nim → JS bundle plus per-backend
# demo binaries built natively from this repo. The bundle is served on
# port 8091 (8090 is the upstream wanderlust editor in `isonim`).

# isonim-tui's tree-sitter grammar archive,
# `../isonim-tui/build/grammars/libisonim_tui_grammars.a`, which isonim-tui's
# `treesitter_ffi.nim` hands the linker of every binary that links
# `isonim_tui` (the TUI launchers here). isonim-tui's own `grammars` recipe
# builds it once per checkout and leaves an up-to-date archive alone, so a
# recipe that depends on this costs nothing after the first run. The
# Reprobuild graph (`just build`, `just test`) builds the same archive through
# isonim-tui's typed edges; only the recipes that run `nim c` on a launcher
# themselves need this one.
tui-grammars:
    just --justfile ../isonim-tui/Justfile --working-directory ../isonim-tui grammars

# Build per-backend demo binaries. RS-M13: the default fan-out is now
# `tui_term` (D/M/P xterm.js transport on port 8112) + web + gpui +
# freya. The legacy pixel TUI launcher (`tui.nim`) is deprecated and
# only built under `build-backends-dev-pixel-tui` for one release
# cycle of legacy support.
build-backends: tui-grammars
    @mkdir -p build/backends
    @echo "[build-backends] isonim-examples-tui-term"
    {{rq}} nim c {{nim-flags}} {{src-paths}} --mm:orc -d:release --threads:on \
        -o:build/backends/isonim-examples-tui-term \
        editor/backends/tui_term.nim 2>&1 | tee -a test-logs/build-backends.log
    @# RS-M14 Phase 2: the GPUI launcher routes through Zed's
    @# `HeadlessAppContext` + `Window::render_to_image` for real GPUI
    @# pixels whenever the build host is Darwin (the pinned Zed
    @# revision's `current_headless_renderer()` returns `None` on
    @# non-macOS, so Linux still falls through to the synthetic
    @# vertical-stripe stub at runtime; RS-M14b owns the Linux real-
    @# pixel story). The earlier `ISONIM_ENABLE_GPUI_HEADLESS=1`
    @# opt-in gate was a Phase-2 safety net while the task_app GPUI
    @# leaves had no explicit styles; with the leaves now setting
    @# real background / text colours (live: ~436 unique RGB on
    @# --demo=tasks, ~689 on --demo=settings), the headless path is
    @# always-on for Darwin builds.
    @for renderer in web gpui freya; do \
      echo "[build-backends] isonim-examples-$renderer"; \
      extra_flags=""; \
      if [ "$renderer" = "freya" ]; then \
        extra_flags="-d:useFreyaHeadless"; \
      fi; \
      if [ "$renderer" = "gpui" ] && [ "$(uname -s)" = "Darwin" ]; then \
        extra_flags="-d:useGpuiHeadless"; \
      fi; \
      {{rq}} nim c {{nim-flags}} {{src-paths}} --mm:orc -d:release --threads:on \
          $extra_flags \
          -o:build/backends/isonim-examples-$renderer \
          editor/backends/$renderer.nim 2>&1 | tee -a test-logs/build-backends.log; \
    done

# RS-M13: build the deprecated pixel TUI launcher. The default
# `build-backends` recipe no longer includes it; this target keeps it
# producible for one release cycle so consumers of the older bridge
# port (8102) have a migration window. The `tui_adapter.nim` source
# carries a `{.deprecated.}` pragma — `nim c` warns on every build.
build-backends-dev-pixel-tui: tui-grammars
    @mkdir -p build/backends
    @echo "[build-backends-dev-pixel-tui] isonim-examples-tui (deprecated)"
    {{rq}} nim c {{nim-flags}} {{src-paths}} --mm:orc -d:release --threads:on \
        -o:build/backends/isonim-examples-tui \
        editor/backends/tui.nim 2>&1 | tee -a test-logs/build-backends.log

# Build the macOS-only Cocoa launcher (EX-M19). The launcher
# `editor/backends/cocoa.nim` is gated `when defined(macosx)`: on
# Linux it compiles as an empty shell (no `runDemoBridge` symbol)
# and the editor's BackendBinaryRegistry leaves `pbCocoa`
# unregistered. On macOS this recipe produces
# `build/backends/isonim-examples-cocoa`, which the registry picks
# up via `BackendBinaryNames[pbCocoa]`.
#
# Run AFTER `just build-backends` so the four Linux launchers are
# already built; together they give the macOS host's editor a 5-backend
# matrix (Web / TUI / GPUI / Freya / Cocoa).
build-backends-macos:
    @mkdir -p build/backends
    @echo "[build-backends-macos] isonim-examples-cocoa"
    {{rq}} nim c {{nim-flags}} {{src-paths}} --mm:orc -d:release --threads:on \
        -o:build/backends/isonim-examples-cocoa \
        editor/backends/cocoa.nim 2>&1 | tee -a test-logs/build-backends.log

# Build the Android launcher (EX-M21). The launcher
# `editor/backends/android.nim` is a host-side binary (macOS or Linux)
# that talks to a connected Android device via `adb` and streams the
# device's framebuffer through the bridge. Gated `when defined(macosx)
# or defined(linux)`; other hosts compile as an empty shell and the
# editor's BackendBinaryRegistry leaves `pbAndroid` unregistered.
#
# Pairs with EX-M22's settings_app Android composition root and the
# RS-M6 Android adapter; the on-device runtime is the `nimexamples`
# flavor of `isonim-android` (`MainActivity` + `libtask_app.so`).
build-backends-android:
    @mkdir -p build/backends
    @echo "[build-backends-android] isonim-examples-android"
    {{rq}} nim c {{nim-flags}} {{src-paths}} --mm:orc -d:release --threads:on \
        -d:mockJni \
        -o:build/backends/isonim-examples-android \
        editor/backends/android.nim 2>&1 | tee -a test-logs/build-backends.log

# Build the iOS launcher. The launcher `editor/backends/ios.nim` is a
# host-side binary that talks to a UIKit app running on a paired
# iPhone over Wi-Fi: it discovers the device's TCP endpoint via Bonjour
# (`_isonim-stream._tcp`) — or falls back to the
# `ISONIM_IOS_DEVICE_ENDPOINT=<host>:<port>` env var — connects, reads
# raw F packets from the device, and republishes them through the
# render-serve bridge. Gated `when defined(macosx):` because Apple's
# iOS dev tooling is Mac-only; on other hosts this recipe still
# compiles an empty shell so the BackendBinaryRegistry leaves `pbIos`
# unregistered per the spec's "host can't serve the backend; surface,
# don't hide" rule.
build-backends-ios:
    @mkdir -p build/backends
    @echo "[build-backends-ios] isonim-examples-ios"
    {{rq}} nim c {{nim-flags}} {{src-paths}} --mm:orc -d:release --threads:on \
        -o:build/backends/isonim-examples-ios \
        editor/backends/ios.nim 2>&1 | tee -a test-logs/build-backends.log

# Build the editor (Nim → JS).
#
# TBAR-M5b: the editor's runtime JS dependencies (TipTap + xterm)
# are produced by the ``editor-vendor`` Nix derivation in the sibling
# ``isonim/`` repo (``nix build ~/metacraft/isonim#editor-vendor``).
# This recipe pulls the bundle out of the Nix store via ``nix build
# --print-out-paths`` and ``cp -L``s the files into build/editor/
# vendor/. The recipe MUST NOT invoke yarn / npm directly — all JS
# dependency resolution happens inside the Nix derivation, which is
# content-addressed on yarn.lock + the esbuild script so the bundle
# only rebuilds when those inputs change.
editor-build:
    @mkdir -p build/editor build/editor/vendor
    {{rq}} nim js -o:build/editor/editor.js editor/main.nim
    cp editor/index.html build/editor/index.html
    @echo "[editor-build] pulling editor-vendor bundle from Nix"
    @vendor_out=$({{rq}} nix --extra-experimental-features 'nix-command flakes' \
        build --no-link --print-out-paths \
        ../isonim#editor-vendor); \
     cp -L "$vendor_out/tiptap.umd.js" build/editor/vendor/tiptap.umd.js; \
     cp -L "$vendor_out/xterm.umd.js"  build/editor/vendor/xterm.umd.js; \
     cp -L "$vendor_out/xterm.css"     build/editor/vendor/xterm.css; \
     cp -L "$vendor_out/MANIFEST.txt"  build/editor/vendor/MANIFEST.txt
    @chmod u+w build/editor/vendor/tiptap.umd.js \
                build/editor/vendor/xterm.umd.js \
                build/editor/vendor/xterm.css \
                build/editor/vendor/MANIFEST.txt
    @echo "Built: build/editor/ - open build/editor/index.html"

# The port `editor-serve` and `editor-serve-all` serve on.
editor-port := if env("PORT", "") == "" { "8091" } else { env("PORT") }

# Serve the editor at http://127.0.0.1:8091 (`PORT` moves it), with its
# agent API and with /bridge/<backend> WebSocket connections proxied to the
# per-backend launcher ports. It listens on loopback only; from another
# machine, reach it through `ssh -L 8091:127.0.0.1:8091 <host>`. The tui-term
# preview needs the launcher's token file in ISONIM_TUI_TERM_TOKEN_FILE
# (`editor-serve-all` sets it up). ARGS go to isonim's launcher, see
# `editor-launch`.
editor-serve *ARGS: editor-build build-backends
    @just editor-launch {{ARGS}}

# Start what `editor-build` built. isonim's launcher starts the daemon behind
# the editor's agent API for this project, runs tools/editor-server.mjs with
# that daemon's address and token file, and ends the daemon with it. It builds
# the daemon in ../isonim first, unless ARGS say otherwise:
# `--daemon-binary <file>` takes a built one, and `--daemon-url <url>` a
# running one, which it leaves running.
editor-launch *ARGS:
    @echo "Serving editor on http://127.0.0.1:{{editor-port}} (with /bridge/* WS proxy)"
    @exec python3 ../isonim/tools/editor_server.py --directory build/editor \
      --project-root . --port {{editor-port}} {{ARGS}} \
      --command node tools/editor-server.mjs

# The editor and its agent API as `editor-launch` starts them, on a free port
# with a home directory of its own. `ISONIM_REVIEW_BINARY=<file>` takes a
# built daemon; without it the launcher builds the one in ../isonim.
test-editor-launch: editor-build
    node tools/test-editor-launch.mjs

# Like `editor-serve` but also background-starts the per-backend
# launcher subprocesses so the live preview pane actually streams
# frames. Without the launchers, the editor's `/bridge/<backend>` WS
# proxy connects to a port with no listener and the preview renders
# black. The launchers and the editor-server.mjs proxy all bind to
# 127.0.0.1. The tui-term launcher writes its launch token to a file in a
# private temporary directory, and the proxy reads it from there.
#
# Cocoa launcher runs only on macOS; iOS/Android launchers are skipped
# unconditionally (no simulator/device wiring). Ctrl-C in the editor
# server kills the whole process group so children get torn down too.
editor-serve-all *ARGS: editor-build build-backends
    @echo "Starting per-backend launchers + editor-server.mjs (Ctrl-C to stop all)"
    @set -euo pipefail; \
     tokdir=$(mktemp -d); \
     trap 'kill 0 2>/dev/null; wait 2>/dev/null; rm -rf "$tokdir"' EXIT INT TERM; \
     export ISONIM_TUI_TERM_TOKEN_FILE="$tokdir/tui-term.token"; \
     build/backends/isonim-examples-tui-term --port 8112 \
       --token-file "$ISONIM_TUI_TERM_TOKEN_FILE" \
       --allowed-origin http://127.0.0.1:{{editor-port}} \
       --allowed-origin http://localhost:{{editor-port}} \
       > /tmp/isonim-launcher-tui-term.log 2>&1 & \
     build/backends/isonim-examples-gpui --port 8103 --demo task \
       > /tmp/isonim-launcher-gpui.log 2>&1 & \
     build/backends/isonim-examples-freya --port 8104 --demo task \
       > /tmp/isonim-launcher-freya.log 2>&1 & \
     if [ "$(uname -s)" = "Darwin" ] && \
        [ -x build/backends/isonim-examples-cocoa ]; then \
       build/backends/isonim-examples-cocoa --port 8105 --demo task \
         > /tmp/isonim-launcher-cocoa.log 2>&1 & \
     fi; \
     echo "  launcher logs in /tmp/isonim-launcher-*.log"; \
     just editor-launch {{ARGS}}

# Installs `tests/browser/node_modules` (Playwright) from the committed
# `tests/browser/package-lock.json` with `npm ci`, for every recipe that runs
# something from `tests/browser` and for the screenshot recipes, whose tool
# loads Playwright from there (`tools/browser-playwright.mjs`). A checkout
# that already has the Playwright runner (`node_modules/.bin/playwright`) is
# left as it is, so this costs nothing after the first run; delete
# `tests/browser/node_modules` to reinstall after the lock file changes.
# `just lint-justfile` checks that each such recipe depends on it.
browser-deps:
    @test -x tests/browser/node_modules/.bin/playwright || (cd tests/browser && {{rq}} npm ci)

# The conversation app's editor stories, mounted live over the stand-in
# services. Needs only the editor bundle and its server (no launchers);
# serves on port 8191. `browser-deps` installs the Playwright runner.
test-browser-conversation: browser-deps editor-build
    cd tests/browser && {{rq}} npx playwright test -c playwright.config.conversation.ts

# The task app's editor stories, mounted live over the stand-in services.
# Needs only the editor bundle and its server (no launchers); serves on
# port 8192. `browser-deps` installs the Playwright runner.
test-browser-task: browser-deps editor-build
    cd tests/browser && {{rq}} npx playwright test -c playwright.config.task.ts

# The settings app's editor stories, mounted live over the stand-in
# services. Needs only the editor bundle and its server (no launchers);
# serves on port 8193. `browser-deps` installs the Playwright runner.
test-browser-settings: browser-deps editor-build
    cd tests/browser && {{rq}} npx playwright test -c playwright.config.settings.ts

# The editor-chrome showcase's stories, mounted live from their editor
# states. Needs only the editor bundle and its server (no launchers);
# serves on port 8194. `browser-deps` installs the Playwright runner.
test-browser-chrome: browser-deps editor-build
    cd tests/browser && {{rq}} npx playwright test -c playwright.config.chrome.ts

# Screenshot all editor views at all sizes -> build/editor/screenshots/.
# The screenshot recipes load Playwright from the install `browser-deps` makes.
editor-screenshot: browser-deps
    {{rq}} node tools/editor-screenshot.mjs

# Screenshot a specific view (shell, sidebar-only, ...).
editor-screenshot-view view: browser-deps
    {{rq}} node tools/editor-screenshot.mjs --view {{view}}

# Screenshot at a specific size (wide, laptop, ...).
editor-screenshot-size size: browser-deps
    {{rq}} node tools/editor-screenshot.mjs --size {{size}}

# CHRM-M6: screenshot the gallery views (requires the isonim
# dev shell because Postgres is only available there). The screenshot
# tool's --view flag is single-valued; iterate per view so the daemon
# is booted (and torn down) once per invocation against an isolated
# ephemeral PG cluster.
editor-screenshot-gallery *FLAGS: browser-deps
    @for view in gallery-empty-state gallery-grid gallery-full-tab gallery-compare; do \
      echo "[editor-screenshot-gallery] $view"; \
      {{rq}} direnv exec ~/metacraft/isonim node tools/editor-screenshot.mjs \
        --view $view {{FLAGS}} || exit 1; \
    done

# --- M-EVP-12: Visual feedback loop coverage ---
#
# `test-editor-visual-gates` is the recipe the M-EVP-12 acceptance
# scenario expects: fan out per-screen captures across the M-EVP-12
# scope list (shell + sidebar-quick-nav + story-selected + vector
# editor variants + canvas-preview variants) and write deterministic
# screenshots into `screenshots/`. The per-screen design briefs live
# under `briefs/chrome/<slug>.md` and `briefs/render/<slug>.md` in the
# new REV-M1 YAML-frontmatter format (migrated from the legacy freeform
# tree by REV-M10).
#
# Prereqs (the recipe checks; build them yourself if missing):
#   - `just build-backends`           (TUI launcher for canvas views)
#   - `just build-backends-macos`     (Cocoa launcher; macOS only)
#   - `just editor-build`             (the JS bundle the screenshot
#                                      tool serves on port 8091)
#   - `just browser-deps`             (Playwright; a dependency, so
#                                      the recipe installs it)
#
# Output: `screenshots/<screen>-<viewport>.png` at the repo root.
# Viewports: shell-* captures wide / laptop / narrow; the other
# screens capture wide + laptop. Canvas screens spawn the TUI
# launcher subprocess once for the whole run; vector-editor variants
# use only real interactions (sidebar Edit affordance + Next button)
# against the seeded `usesVectorSymbols` workspace data in
# `editor/stories.nim`.
#
# The recipe iterates the M-EVP-12 in-scope view list explicitly so
# pre-existing legacy views (e.g. `story-selected-tui`) do not block
# the gate — they remain reachable through the standalone
# `editor-screenshot` recipe.
test-editor-visual-gates: browser-deps editor-build
    @rm -rf screenshots
    @mkdir -p screenshots
    @for view in shell story-selected sidebar-quick-nav \
                 vector-editor-empty vector-editor-with-symbol \
                 vector-editor-carousel canvas-preview-tui \
                 canvas-preview-edit-mode \
                 canvas-preview-vector-dblclick-open; do \
      echo "[test-editor-visual-gates] $view"; \
      {{rq}} node tools/editor-screenshot.mjs \
          --no-build \
          --view $view \
          --out-dir screenshots || exit 1; \
    done

# Entering the dev shell from another git repository must write nothing there.
# Runs `nix develop`, so it is not part of the in-shell test recipes.
test-dev-shell:
    bash tests/test_dev_shell_writes_nothing_elsewhere.sh

# The flake's package (`nix build .#default`), as CI's `nix-build` job runs it.
# Through `{{rq}}` the build takes a RunQuota lease, and RunQuota's nix adapter
# bounds its jobs and cores to the grant; without RunQuota it is the plain
# `nix build`.
nix-build:
    {{rq}} nix build .#default

# The gate for the `{{rq}}` bridge: every bridged recipe above takes a lease
# for each heavy command, and two sessions at once stay inside one budget
# (`tests/test_runquota_bridge.sh`, with stand-in tools and a private RunQuota
# daemon); then the same run with `{{rq}}` stripped from the Justfile, which
# must fail. Needs `runquota` with the `run` verb and `runquotad` on PATH (or
# in RUNQUOTA_BIN_DIR).
test-runquota-bridge:
    bash tests/test_runquota_bridge.sh --require
    bash tests/test_runquota_bridge.sh --require --mutate-drop-bridge
