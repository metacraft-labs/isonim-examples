# isonim-examples

Canonical home for [IsoNim](https://github.com/metacraft-labs/isonim)
showcase applications. Each demo lives once here as a layered set of
modules and is consumed by every platform-specific renderer (TUI, web,
GPUI, Freya, Cocoa, Android, iOS) without duplicated business logic.

## What this repo is

`isonim-examples` is the single canonical home for IsoNim demo apps:

- `task_app/`: a task list (add, complete, filter, clear completed);
- `settings_app/`: a settings screen over a catalog of groups and items;
- `conversation_app/`: a conversation list beside a transcript, with a
  streamed reply; the reference for ViewModels over injected services;
- `editor_chrome/`: a small preview-only showcase of the editor's chrome
  icons. Its editor stories are its View over the ViewModel of each editor
  state (`editor_chrome/editor_states.nim`), mounted live by
  `editor/chrome_mount.nim`.

`editor/` configures an IsoNim Editor instance over these demos, with one
launcher per native backend (`editor/backends/`). `services/` holds what
the demo apps share (see below). Renderer repositories such as
`isonim-tui`, `isonim-tui-serve`, `isonim-gpui`, `isonim-freya`,
`isonim-cocoa` and `isonim-android` consume this repo as a path-based
dependency; they never re-implement a demo's ViewModel or its View
template.

## Layered-demo architecture

Every demo is split into four layers, so that one ViewModel and one View
template drive every renderer. The shared slices live under
`<demo>/core/` and the per-platform slices under `<demo>/<platform>/`:

```text
<demo>/
  core/
    services.nim         # the service interface the ViewModel calls
    real_service.nim     # the product's service logic over a store
    standin.nim          # the editor's one stand-in, parametric
    network_services.nim # the services behind a simulated connection
    vm.nim               # Layer 3 - ViewModel (state, commands, derived values)
    views.nim            # Layer 2 - View template, generic over the renderer
  <platform>/            # tui, web, gpui, freya, cocoa, android, ios
    leaves.nim           # Layer 1 - the platform's leaf widgets
  main_<platform>.nim    # Layer 4 - the platform's composition root
  editor_states.nim      # each editor story: stand-in parameters + profile
  measure_readiness.nim  # readiness marks per editor state, as JSON
```

- **Layer 3 (ViewModel) is shared.** `core/vm.nim` owns all state,
  commands and derived values. It depends only on the IsoNim reactive core
  and on the services it is given, never on a renderer.
- **Layer 2 (View template) is shared.** It expresses the demo's
  structure once and is parametrised over a bundle of leaves, so any
  platform can render it. The settings app keeps its group and item
  components in `settings_app/components/`, and a shell per platform.
- **Layer 1 (leaves) is per-platform.** Each `<demo>/<platform>/leaves.nim`
  satisfies the leaf bundle protocol against the renderer it targets.
- **Layer 4 (composition root) is per-platform.** Each
  `<demo>/main_<platform>.nim` builds the ViewModel over the real service
  and a store, wires it to the View template and the platform's leaves,
  and runs the host loop.

This split keeps a demo's behaviour the same on every renderer; the
cross-renderer parity tests (`tests/test_vm_parity_across_renderers.nim`,
`tests/test_settings_parity_across_renderers.nim`) check it.

## Status

- The task and settings apps run on the TUI, web, GPUI and Freya
  renderers on Linux, and on Cocoa, Android and iOS on their hosts (GPUI
  and Freya need the renderers' Rust shims built).
- The conversation app runs in the editor's web preview and in the
  headless tests; it has no native entry points.
- Each app's ViewModel reads and writes through injected services with
  async values, records readiness marks, and is shown in the editor
  through editor states over its stand-in.
- The task list and the settings show loading and failure in the web and
  editor Views; the native leaves do not show them yet. The conversation
  app draws its own skeleton rows while it loads.

## Commands

```sh
just build           # repro build: every test binary and JS test bundle
just test            # repro test: the orc matrix, the async-perf matrix and
                     #   the JS tests
just test-matrix     # the same tests as `just test`, run directly with nim
just test-all        # every memory-manager / threads leg, and the JS tests
just test-runquota-bridge # the {{rq}} RunQuota bridge of the direct recipes
just lint            # nim check + nixfmt --check + markdownlint +
                     #   the Justfile's browser-deps check
just format          # nimpretty + nixfmt
just build-backends  # the editor's per-backend launchers (Linux)
just editor-serve    # build the editor and serve it on port 8091
```

`just build` and `just test` run the Reprobuild graph in `repro.nim`, which
takes a RunQuota lease for each action. `repro.nim` reads `test-matrix` and
the recipes it runs (`test-orc`, `test-async-perf-matrix`, `test-js`) from the
Justfile and makes edges of every test they run, and it refuses to evaluate
when one of their lines changes in a way it does not model, so a test added
to them runs under `just test` too. Every other recipe that runs `nim`,
`node`, `npx` or `nix build` itself puts `{{rq}}` (`runquota.just`) in front of
it, so it takes a lease from the host's budget where RunQuota is installed and
runs unchanged where it is not; `RQ=` turns the bridge off for one run. The
editor's long-running server (`editor-serve`, `editor-serve-all`) is the
exception: a lease would be held for as long as it serves. Keep
the prefix on any heavy command you add: `just test-runquota-bridge` fails
when a bridged recipe loses it.

Some tests run against artifacts that `just test` does not build, so build
them first on a fresh checkout:

- The launcher tests start the binaries in `build/backends/`:
  `just build-backends`, plus `just build-backends-dev-pixel-tui` for the
  deprecated pixel TUI launcher and `just build-backends-android` for the
  Android launcher.
- The GPUI and Freya tests load the renderers' Rust shims, built in the
  sibling checkouts with `just rust-build` (`../isonim-gpui`,
  `../isonim-freya`). A test binary finds the GPUI shim at the path it was
  compiled against, so build the shim before the tests.
- The Android launcher tests need a device or emulator that `adb devices`
  lists in the `device` state. Without one they fail rather than skip.

The matrix recipes (`test-arc`, `test-orc`, `test-refc`,
`test-threads-off`) exercise the mm x mode x threads grid over every
top-level `tests/test_*.nim`.

`just test-js` compiles the tests written for the JS target with
`nim js -d:nodejs` and runs them under Node through
`../isonim/tools/run_nim_js_test.py`. Its list of tests is explicit
(the `js-tests` variable in the Justfile), because the other tests are
synchronous C tests. `just test`, `just test-matrix` and `just test-all` run
it.

`just test-browser-task`, `just test-browser-settings`,
`just test-browser-conversation` and `just test-browser-chrome` drive each
app's editor stories in a headless browser.

## Project structure

```text
task_app/ settings_app/ conversation_app/ editor_chrome/   # the demos
services/                       # what the demo apps share
editor/                         # the IsoNim Editor over the demos
editor/backends/                # one launcher per native backend
briefs/ campaigns/              # design-review briefs and campaigns
tools/                          # editor server and screenshot scripts
tests/                          # Nim tests; tests/browser/ (Playwright)
.github/workflows/              # lint + test + matrix
flake.nix                       # nix devShell + checks
Justfile                        # build/test/lint/format
runquota.just                   # the {{rq}} RunQuota bridge
repro.nim                       # reprobuild package (build + test graph)
isonim_examples.nimble          # single source of truth for version
AGENTS.md                       # this file (README.md is a symlink to it)
```

What `services/` holds:

- `tracked_writes.nim`: writes that run side by side, with the count in
  flight (`pendingOps`) and the last failure (`lastError`);
- `load_state.nim`: where a screen's data is (`loading`, `refreshing`,
  `ready`, `failed`), derived from its async value;
- `answers.nim`: already-settled futures for services that answer from
  memory;
- `demo_network.nim`: the connection the demo apps assume by default;
- `readiness_runs.nim`: what the readiness measurement commands share;
- `view_root.nim`: the reactive root of a View a native host builds, and
  builds again, without leaking the previous build.

## Coding conventions

- Nim style: `--styleCheck:usages --styleCheck:error`, `--mm:orc` by
  default in the matrix.
- Markdown: enforced by `markdownlint-cli2` via the dev-shell
  pre-commit hook.
- Nix: `nixfmt-rfc-style`.
- Each demo's shared core is renderer-agnostic; the only IsoNim layers
  imported there are the reactive primitives + the DSL builder. Never
  import a Layer 1 module from `core/`.

## Try the editor

The repository configures an IsoNim Editor instance with the demo apps.
Build the per-backend launcher binaries, build the editor JS bundle, and
serve it on port 8091 (port 8090 is left to the upstream `isonim`
editor). From the dev shell:

```sh
just build-backends
just editor-build
just editor-serve
```

`just editor-serve` starts isonim's launcher (`../isonim/tools/editor_server.py`),
which runs the daemon behind the editor's agent API for this project next to
the editor server and ends it with the server. It builds the daemon in
`../isonim` first, which needs `repro` and takes minutes the first time;
`just editor-serve --daemon-binary <file>` takes one that is built. That
daemon serves the agent API only, and `ISONIM_DAEMON_HOST` and
`ISONIM_DAEMON_PORT` do not select another: use `--daemon-url <url>` for one
that is running, such as a daemon with the design-review routes. `PORT` moves the editor to another port. `just editor-launch`
does the same without building the editor and the launchers again, and
`just test-editor-launch` tests it.

The editor renders a combined catalog (Foundations / Components /
Patterns / Pages / Flows for the demo apps), plus the edge-strip chrome:
the left-edge strip exposes the Web / TUI / GPUI / Freya / Cocoa / Android
backends (Cocoa and Android surface as unavailable on Linux), and the
right-edge strip exposes the View / Comment / Edit mode toggle.

The editor server (`tools/editor-server.mjs`) proxies `/bridge/<backend>`
and `/tui-bridge` to each launcher on 127.0.0.1, by default on the
launchers' own ports (`tui-term` 8112, `gpui` 8103, `freya` 8104, `cocoa`
8105, `android` 8106, `ios` 8107, and 8102 for the old pixel TUI). A run
that must not use them, such as a test given its own port range or a second
editor on the same host, moves them with `ISONIM_BRIDGE_PORT_OFFSET=<n>`
(every default plus `n`) or `ISONIM_BRIDGE_PORTS=gpui=18103,tui-term=18112`
(the named backends, over the offset). A value it cannot read stops the
server.

The editor server listens on 127.0.0.1 only (`EDITOR_SERVER_HOST` may
name nothing else); from another machine, reach it through
`ssh -L 8091:127.0.0.1:8091 <host>`. It serves its own page only. Every
request and upgrade must name its own host, `127.0.0.1:<port>` or
`localhost:<port>`, in a single `Host` header, or it is answered `421`
before anything else. It forwards a WebSocket upgrade only when its
`Origin` is exactly its own, `http://127.0.0.1:<port>` or
`http://localhost:<port>`, and refuses (`403`) an `/api/` request, or any
request other than GET and HEAD, that carries another `Origin`. The page's
`isonim-review-api` meta tag names the origin the page was asked for, one
of those two, HTML-escaped. The tui-term token file must be a regular
file of this user of mode 0600, not a symlink.

The tui-term launcher (`isonim-examples-tui-term`) is isonim-tui-serve's
server with an in-process connection hook, so every upgrade must present
its launch token (the subprotocol `isonim-tui-serve.token.<token>`;
anything else is a `401`) and pass its `Origin` check. `--token-file
<path>` writes the token (mode 0600) before the listening line and removes
it when the launcher ends; `--allowed-origin <origin>` (repeatable) admits
the editor's page origin, which the proxy forwards unchanged. The editor
tab does not handle the token: the editor server reads it from
`ISONIM_TUI_TERM_TOKEN_FILE` at each `/tui-bridge` upgrade and adds it to
the request it forwards, and never logs it. `just editor-serve-all` and
the browser suite's config wire both ends.
`node tools/test-editor-server-bridge-ports.mjs`,
`node tools/test-editor-server-proxy.mjs` and
`node tools/test-editor-server-origin-and-token.mjs` test the proxy.
`node tools/test-review-daemon-token-scope.mjs` tests that the screenshot
tool's browser contexts send the review daemon's launch token to the daemon
only (`tools/review-daemon-token.mjs`).

Per-backend dispatch convention: one launcher per Linux backend
(`build/backends/isonim-examples-{web,tui,gpui,freya}`). Each
launcher constructs the real demo Layer-4 composition for its
renderer (a `TaskAppVM` over the task stand-in, opening on three sample
tasks, or a `SettingsVM` over the settings stand-in with the demo catalog
when `--demo=settings`), wraps
the resulting tree in the matching `isonim-render-serve` adapter
(TUI rasteriser, GPUI tree raster, Freya tree raster, web stub
fingerprint), and streams real demo frames to the bridge.

What this means in practice:

- For the **Web** backend the editor renders the demo in-iframe via
  `srcdoc` (the launcher's WebSocket stream is the symmetric "every
  backend has a registered binary" entry; the iframe path is the
  surface the user sees inside the editor).
- For **TUI**, the launcher mounts a `TerminalTestHarness`, runs
  the demo's TUI composition root, and the bridge rasterises the
  resulting `ScreenBuffer` cell grid through an 8x8 ASCII bitmap
  font. Streamed frames carry real demo text (task names, settings
  group labels).
- For **GPUI** and **Freya**, the launcher builds the demo's
  headless element tree and the bridge rasterises it via the
  existing adapter. Each adapter adds a 2-pixel backend-identifier
  band (teal for GPUI, purple for Freya) so the canvas hashes stay
  pairwise distinct even when the two tree layouts converge.

The Freya launcher dispatches `--demo=tasks|settings`. `--demo=settings`
mounts `settings_app/main_freya.nim`, a vertically stacked card layout
where every group renders as its own `<div class="settings-card">` with the
inner shared group section showing all of its items simultaneously. This
makes the Freya chrome visibly distinct from the TUI accordion (one
expanded section), the web sidebar+pane (only the active group's items),
and the GPUI two-column grid (only the active group's items in the right
column). Cocoa / Android remain visibly disabled on Linux.

## ViewModels over injected services: the conversation app

`conversation_app/` is the reference for writing a ViewModel against
services it is given, and for designing how fast a screen fills with data
while the UI is still a prototype. It is a conversation list beside a
transcript; the assistant's reply to a prompt is a streamed response.

```text
conversation_app/core/
  services.nim          # the service interface the ViewModel calls
  real_service.nim      # the product's service logic (store + language model)
  standin.nim           # the ONE stand-in, parametric (data, reply, failures)
  network_services.nim  # the interface behind a simulated connection
  vm.nim                # the ViewModel
  views.nim             # the View, generic over the renderer
```

The same ViewModel runs over four sets of services: the real service in
the product; a recording mock in unit tests
(`tests/test_conversation_vm_with_mocks.nim`); the real service with only
the language model scripted in the headless integration test
(`tests/test_conversation_headless_integration.nim`); and the stand-in in
the IsoNim Editor. The stand-in runs the product's own service logic over a
fixture store, so every control works in a preview: a sent prompt stays in
the transcript, a new conversation appears in the list. An editor state is
the stand-in's parameters plus a network profile; it never sets ViewModel
signals.

Perceived-performance techniques, each visible in `vm.nim`:

- placeholders: skeleton rows and bubbles until data arrives, a typing
  indicator until the reply's first increment;
- batching: one `loadInitialScreen` call returns the first page of the list
  and the first transcript together;
- initial screen first, then backfill: the rest of the list is fetched in
  pages after the first screen is up;
- streaming: the reply is a `ServiceStream[string]` rendered as it grows;
- readiness marks: `conversations:first`, `conversations`, `transcript` per
  load and `reply:first`, `reply` per prompt (`isonim/services/readiness`).

The practice the ViewModel follows, which is the one to copy:

- **A ViewModel over injected services.** It calls only the
  `ConversationServices` it is given. Whether they are the product's, a test
  mock or the editor's stand-in, and whether a simulated network sits in
  front of them, is decided by whoever constructs it, never inside it.
- **Async values instead of generation counters.** Each answer the screen
  waits for (the first screen, the rest of the list, the selected transcript,
  the reply) is an async value from `isonim/services/async_value`: a question
  derived from what the user did, and the service call that answers it. When
  the question changes, the async value cancels the old call and never shows
  its answer, so the ViewModel keeps no counter to recognise stale answers.
  Whether something is loading, waiting, streaming or failed is derived from
  those values rather than written by each action, so an action only records
  what the user did (sent a prompt, picked a conversation, pressed Retry).
  The values are not yet a stable API.
- **Tests on fake time.** Every test installs a `FakeAsyncContext` and moves
  the clock itself; none sleeps. The unit tests decide the order in which a
  mock's answers arrive (an older transcript after a newer one, a stopped
  reply that keeps arriving), which is how they show that a replaced answer
  never reaches the screen.

In the editor (`just editor-serve`, then Pages → "Conversation App / Pages")
each story is an editor state from `conversation_app/editor_states.nim`:
typical data under instant, 4G and slow-3G connections, empty, large (500
conversations backfilled in pages), a failing first screen, and a reply that
breaks off. `editor/conversation_mount.nim` mounts the live screen into the
web preview, so sending a prompt, switching conversations, Retry and New
conversation all work there. `just test-browser-conversation` drives those
stories in a headless browser.

For agents, `conversation_app/measure_readiness.nim` loads editor states
under chosen profiles on simulated time and prints every readiness mark as
JSON, so designs are compared by numbers:

```sh
nim c -r -d:release conversation_app/measure_readiness.nim \
  --profiles:instant,4g,slow-3g "--states:Typical (4G),Large (4G)"
```

`withNetwork(services, profile)` puts any implementation behind a simulated
connection (`isonim/services/network`: latency, bandwidth, jitter, failure
rate; presets from `InstantNetwork` to `Slow3GNetwork`). The integration test
prints the readiness marks per profile as JSON:

```sh
nim c -r --path:tests tests/test_conversation_headless_integration.nim
```

## The task app over the same practice

`task_app/` follows the same shape, for a screen with one read (the task
list) and several writes:

```text
task_app/core/
  services.nim          # TaskServices: load, save, delete, clear completed
  real_service.nim      # TaskStore and the service over it (no latency)
  standin.nim           # the ONE stand-in, parametric (tasks, failures)
  network_services.nim  # the interface behind a simulated connection
  vm.nim                # the ViewModel
task_app/editor_states.nim  # each task story: stand-in params + profile
```

- The list is an async value over `loadTasks`; `listState` (`loading`,
  `refreshing`, `ready`, `failed`) and `loading` (a read in flight) are
  derived from it. A write reads the list again quietly once it has
  answered, so the old list stays shown, and the answer to a replaced read
  never shows.
- Writes run side by side, and `pendingOps` counts those in flight. That
  count, and `lastError`, are kept by one helper shared with the settings
  app (`services/tracked_writes.nim`), from each write's outcome; it is not
  an action from `isonim/services/actions`, because an action runs its
  calls one at a time per lane and tells only whether it is busy.
- Readiness marks (`vm.readiness`, prefix `task:`): element `tasks`, marked
  `tasks:first` and `tasks` together when the list's one answer arrives.
  A load starts at construction and on `reload` (Retry); the quiet
  re-reads after writes are not loads. `task_app/measure_readiness.nim`
  prints them per editor state and profile as JSON, in the shape of the
  conversation app's command (`--profiles`, `--states`; a state by name
  or by "group / name"):

  ```sh
  nim c -r -d:release task_app/measure_readiness.nim \
    --profiles:instant,4g,slow-3g "--states:Inbox,Large (4G)"
  ```
- Each task story in the editor (the pages, and the TaskInput / FilterBar /
  TaskList / SummaryBar component stories) is an editor state:
  `editor/task_mount.nim` mounts the live View, or the story's one
  component, over the state's ViewModel into the web preview, using the
  same web leaves as the headless tests (`task_app/web/leaves_body.nim`)
  over the browser DOM; `just test-browser-task` drives those stories in a
  headless browser. The native launchers keep one ViewModel and show a
  story by putting it over that state's stand-in (its tasks, failing
  operations and network profile), opening its filter and draft and reading
  the list again (`editor/backends/story_dispatch_demo.nim`).
- On Android, rebuilding the screen disposes of the previous View's root
  (`services/view_root.nim`, shared with the settings app) while the
  ViewModel is kept.
- The app's entry points (`task_app/main_*.nim`) run the real service over
  a store, `newTaskAppVM(store)`, as a product does; the stand-in is the
  editor's. `newTaskAppVM()` (the stand-in, empty) stays for renderer
  tests.
- Tests: `tests/test_task_app_vm_with_mocks.nim` (a recording mock whose
  answers the test settles in any order), `tests/test_task_app_async_vm.nim`
  and `tests/test_vm_round_trip.nim` (the real service behind the network
  simulator), `tests/test_task_app_editor_states.nim` (every state),
  `tests/test_task_android_view_root.nim`,
  `tests/test_task_measure_readiness.nim`,
  `tests/test_product_roots_real_service.nim` (the entry points of both
  apps).

## The settings app over the same practice

`settings_app/` follows the same shape, for a screen whose schema (the
catalog of groups and items) is known up front and whose values are read
and written through services:

```text
settings_app/core/
  services.nim          # SettingsServices: load the values, save one
  real_service.nim      # SettingsStore and the service over it (no latency)
  standin.nim           # the ONE stand-in, parametric (catalog, overrides, failures)
  network_services.nim  # the interface behind a simulated connection
  vm.nim                # the ViewModel
settings_app/editor_states.nim  # each settings story: stand-in params + profile
```

- The catalog is a constructor argument (`newSettingsVM(services,
  catalog, activeGroup)`), not a service answer: it is the screen's
  schema, so group switching and validation (numbers clamped, unknown
  choices rejected) stay synchronous. `newSettingsVM(catalog)` builds one
  over the stand-in with the catalog's defaults.
- The values are an async value over `loadSettings` whose placeholder is
  the catalog's defaults; `valuesState` (`loading`, `refreshing`, `ready`,
  `failed`) and `loading` are derived from it. Both apps derive that state
  with the same `services/load_state.nim` (`listState` in the task app). The per-item accessors
  (`toggleValue`, `numberValue`, `choiceValue`) are tracked reads, so a
  leaf re-renders when a saved write reads the values again.
- Writes (`setToggle`, `setNumber`, `setChoice`, `resetDefaults`) run side
  by side through the same `services/tracked_writes.nim` helper as the task
  app's.
- Readiness marks (`vm.readiness`, prefix `settings:`): element `values`,
  marked `values:first` and `values` together when the values answer; the
  catalog's defaults shown before are a placeholder and mark nothing. A
  load starts at construction and on `reload` (Retry).
  `settings_app/measure_readiness.nim` prints them per editor state and
  profile as JSON, with the same options as the task app's.
- Each settings story (the pages, and the Group / ToggleItem / ChoiceItem /
  NumberItem component stories) is an editor state: the stand-in with the
  values that differ from the defaults, its failing operations and a
  network profile. `editor/settings_mount.nim` mounts the live View, or the
  story's one group or item, into the web preview with the same web leaves
  as the headless tests (`settings_app/web/leaves_body.nim`) over the
  browser DOM; `just test-browser-settings` drives those stories in a
  headless browser. The native launchers show a story by putting their one
  ViewModel over that state's stand-in and opening its group, so
  "ToggleItem / On" shows the toggle on.
- On Android, rebuilding the screen disposes of the previous View's root
  (`services/view_root.nim`) while the ViewModel is kept.
- The app's entry points (`settings_app/main_*.nim`) run the real service
  over a store holding the catalog's defaults, `newSettingsVM(store,
  catalog)`; the stand-in is the editor's.
- Until the values first answer, the catalog's defaults are provisional
  (`vm.values.provisional`): the web and editor View dims the items and
  disables their controls, so nothing is sent from a default the user has
  not seen confirmed. A failed load shows "Could not load the settings"
  with Retry; a failed quiet re-read, once values are shown, shows "Could
  not refresh the settings" and keeps them editable; a failed save shows
  its message (`lastError`) with Dismiss. There is no loading boundary:
  the defaults are the screen's content while it loads.
- Tests: `tests/test_settings_vm_with_mocks.nim` (a recording mock),
  `tests/test_settings_app_async_vm.nim` and
  `tests/test_settings_vm_round_trip.nim` (the real service behind the
  network simulator), `tests/test_settings_editor_states.nim` (every
  state), `tests/test_settings_android_view_root.nim`,
  `tests/test_settings_measure_readiness.nim`. The services
  themselves, behind the network simulator and with scripted failures,
  are covered by `tests/test_demo_services.nim`.

## Testing async ViewModels

The canonical example is `tests/test_async_perf_demo.nim`. Read it to
learn the pattern:

1. Install a `FakeAsyncContext` from nim-everywhere.
2. Construct an `AsyncDriver` (`tests/helpers/async_drive.nim`): the fake
   clock, the task app's services (the real task service over
   `drv.store`, behind the network simulator with a seeded 30-50 ms
   connection; `drv.scriptFailure` makes an operation's next calls fail)
   and the settings app's services (the real settings service over
   `drv.settingsStore`, behind the same connection; `drv.seedSettings`
   fills the store with a catalog's defaults).
3. Construct the VM over the driver's services
   (`newTaskAppVM(drv.taskServices)`,
   `newSettingsVM(drv.settingsServices, drv.settingsCatalog)`).
4. After each VM action, call `drv.flush()` to advance the clock and
   drain pending callbacks.
5. Assert against VM signals — they reflect the post-async state.

The headline assertion: 100 mixed simulated ops complete in <100 ms
wall-clock, even though each op nominally takes 30-50 ms. Fake time
replaces the clock, but every other path (signal propagation, the guard
against out-of-order answers, error handling) runs through the real
reactive graph.

## No removed APIs, no hand-written async state

`tests/test_no_legacy_apis.nim` fails when a source or test file names
IsoNim's removed resource, suspense and transition APIs, its removed
streaming slot API (`ssrSuspense` and the names that went with it; use
`streamLoading`), or this repository's removed `fake_db` store, and when a
ViewModel module or a shared service keeps a generation counter, a pending
or loading signal of its own, or a hand-kept count of them. Use an async
value (`isonim/services/async_value`) instead: it says whether its answer
is loading, pending or in flight, and drops a replaced question's answer.
Its allow-list names each exception with the reason; today that is the
count of writes in flight that `services/tracked_writes.nim` keeps for the
task and settings ViewModels (`pendingOps`).

## Repository conventions

The repository follows the organisation's repository layout: a Nix flake
with the dev shell and checks, a Justfile with `build`, `test`, `lint` and
`format` recipes, CI that runs lint and the test matrix, a license, this
`AGENTS.md` (with `README.md` a symlink to it), and a nimble manifest that
is the single source of truth for the version.
`tests/test_repo_requirements_skeleton.nim` checks that these are in
place.
