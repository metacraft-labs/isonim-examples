## Reprobuild project file for isonim-examples.
##
## **Typed-Cross-Project-Deps rollout — the W3 KEYSTONE of the IsoNim
## ecosystem: the shared, canonical demo tree (SC-11 develop-mode from-source
## sibling consumption) that is BOTH a multi-sibling CONSUMER and a
## LIBRARY PRODUCER.** ``isonim-examples`` is the single home for the IsoNim
## layered demo apps (``task_app/`` + ``settings_app/``): a shared Layer-3
## ViewModel + Layer-2 view template with per-platform Layer-1 leaves and
## Layer-4 composition roots. Every renderer repo (isonim-tui, isonim-gpui,
## isonim-freya, isonim-cocoa, isonim-android, the render-serve / tui-serve
## bridges) consumes this repo's demo tree as a path-based dependency; the
## keystone role is why this recipe both declares ``library isonim_examples``
## (so isonim-tui's PASS-2 ``task_app`` edges can ``uses: "isonim-examples"``)
## and threads the widest ``uses:`` sibling set in the rollout.
##
## ===========================================================================
## SIBLING CONSUMPTION (uses:) — the SC-11 develop-mode from-source library
## producers whose ``src/`` roots this repo's ``config.nims`` hardcodes as
## ``--path:../<repo>/src`` literals, expressed here the reprobuild-native way
## ===========================================================================
##
## The repo's ``config.nims`` resolves its cross-repo imports with a wall of
## ``switch("path", "$config/../<repo>/src")`` literals. This recipe replaces
## each such literal for a LIBRARY-EXPORTING sibling with a ``uses:
## "<sibling>"`` edge: reprobuild builds the sibling from source (its
## ``library`` edge) and threads its ``src/`` root onto this repo's ``nim c
## --path:`` via the SC-11 ``nimPathDirs`` aux channel
## (Cross-Repo-Source-Consumption.md §4.2a). Editing a sibling's ``src/``
## invalidates + rebuilds this repo's affected test compiles. Mirrors the
## landed sibling consumer recipes ``isonim-tui/repro.nim`` (uses: isonim +
## nim-termctl + nim-pty + nim-everywhere), ``isonim-freya/repro.nim`` +
## ``isonim-gpui/repro.nim`` (uses: isonim + nim-everywhere), widened to the
## full demo-tree consumption set.
##
## The THIRTEEN library-exporting ``uses:`` siblings, each verified to ship a
## committed ``repro.nim`` with a ``library`` export whose default exported
## path is ``src`` (Cross-Repo-Source-Consumption.md §4.2a.4):
##
##   * ``isonim``              — ``library isonim`` (reactive core + DSL +
##     testing/mock_dom + renderers/terminal_demo; the demo cores + views +
##     every leaf import ``isonim/core/*`` / ``isonim/testing/*``).
##   * ``isonim-tui``          — ``library isonim_tui`` (the TUI renderer +
##     ``newTerminalTestHarness``; the tui leaves / tui end-to-end + parity
##     tests import ``isonim_tui`` / ``isonim_tui/{events,renderer}``).
##   * ``isonim-freya``        — ``library isonim_freya`` (``isonim_freya/
##     {renderer,bindings}``; the freya leaves / launcher / parity tests).
##   * ``isonim-gpui``         — ``library isonim_gpui`` (``isonim_gpui/
##     {renderer,bindings}``; the gpui leaves / launcher / parity tests).
##   * ``isonim-cocoa``        — ``library isonim_cocoa`` (``isonim_cocoa/
##     renderer``; the cocoa leaves compile-gate + macOS-only tests. The
##     Cocoa modules collapse to empty shells off ``-d:macosx`` so the Linux
##     compile-gate test drives ``nim check --os:macosx`` over the fixture).
##   * ``isonim-render-serve`` — ``library isonim_render_serve`` (the
##     streaming bridge + per-renderer adapters the editor launcher backends
##     and the ``*_launcher_element_tree`` tests import).
##   * ``isonim-tui-serve``    — ``library isonim_tui_serve`` (the D/M/P
##     xterm.js packet codec + element-tree/story-dispatch helpers the
##     ``tui_term`` launcher + cross-renderer-component-paths tests import).
##   * ``nim-acp``             — ``library nim_acp`` (transitive under the
##     editor's design-review ``nim_agents`` adapter).
##   * ``nim-agent-harbor``    — ``library nim_agent_harbor`` (same).
##   * ``nim-agents``          — ``library nim_agents`` (the editor's
##     design-review adapter; transitively pulls nim-acp + nim-agent-harbor).
##   * ``nim-everywhere``      — ``library nim_everywhere`` (the cross-target
##     platform seam + ``FakeAsyncContext`` / ``async_compat`` the async-perf
##     + fake-time VM tests drive; also isonim's transitive platform seam).
##   * ``nim-pty``             — ``library nim_pty`` (isonim-tui's real-pty
##     dependency, threaded transitively when a test pulls the full
##     ``isonim_tui`` umbrella).
##   * ``nim-termctl``         — ``library nim_termctl`` (isonim-tui's input
##     parser, threaded transitively via ``isonim_tui/renderer``).
##
## ===========================================================================
## NON-uses: sibling / third-party source trees — threaded via ``paths:``
## (the way ``config.nims`` and the landed sibling recipes treat them)
## ===========================================================================
##
##   * ``../nim-faststreams`` + ``../nim-stew`` — THIRD-PARTY status-im
##     upstreams EXCLUDED from the rollout (no ``repro.nim`` ``library``
##     export). They are isonim's transitive nimble deps (``requires
##     "faststreams"``), resolved by ``--path`` exactly as isonim's own
##     build resolves them, matching ``isonim-tui/repro.nim`` +
##     ``isonim-freya/repro.nim``. NOT ``uses:`` edges.
##   * ``../isonim-android/nim-lib/src`` + ``../isonim-android/src`` — the
##     Android renderer sibling. Unlike the other twelve renderer/library
##     siblings, ``isonim-android/repro.nim`` declares **NO ``library``**
##     export (its ``package isonim_android`` block has only ``uses: isonim``
##     + a test corpus; the renderer lives under the non-default
##     ``nim-lib/src/isonim_android/`` root, and ``src/`` is an empty
##     scaffold). Per Cross-Repo-Source-Consumption.md §4.2a.2 the SC-11
##     ``nimPathDirs`` channel only threads a sibling that declares a
##     ``library``, so ``uses: "isonim-android"`` would NOT thread
##     ``nim-lib/src`` (and would fail to resolve — no library, no
##     executable). It is therefore threaded the same way as the third-party
##     trees: both its roots are listed in ``paths:``. (The only modelled
##     test that transitively references the Android renderer at COMPILE time,
##     ``test_settings_parity_across_renderers``, imports ``isonim_android/
##     renderer`` under a ``when defined(android)`` guard, so on this Linux
##     host the import is inert — but the roots are listed unconditionally so
##     the guard's ``--os:android`` sibling (the ``android_leaves_compile``
##     subprocess ``nim check``) resolves them.) When isonim-android lands a
##     ``library`` export it can be promoted to a ``uses:`` edge.
##
## **``config.nims`` co-existence.** ``nim c`` reads this repo's
## ``config.nims`` from the project root, which ALSO lists every sibling
## ``--path:../<repo>/src`` literal. The ``uses:`` ``nimPathDirs`` channel and
## the ``config.nims`` literals resolve to the SAME sibling ``src/`` roots (in
## develop mode the develop-overrides point each sibling at ``../<repo>``, the
## exact location ``config.nims`` expects), so the duplicate ``--path`` entries
## are harmless (``nim`` de-duplicates its path list). ``config.nims`` also
## bakes the four launcher ``-d:with*`` defines (``withCodecWebP``,
## ``withInProcessWebP``, ``withElementTreeDelta``); those gate only the
## per-backend LAUNCHER builds (``editor/backends/*``), not the modelled test
## corpus, and are read from ``config.nims`` for any build that needs them.
##
## ===========================================================================
## LIBRARY EXPORT (the keystone half)
## ===========================================================================
##
## ``library isonim_examples`` exports this repo's importable demo tree so a
## downstream repo can consume it via ``uses: "isonim-examples"`` — the
## PASS-2 cycle-break isonim-tui's recipe documents: isonim-tui's four
## ``task_app`` tests ``import task_app/main_tui`` / ``task_app/main_web``
## (which live HERE), while this repo's tests ``import isonim_tui``. Neither
## lands fully first; isonim-tui landed PASS-1 (its library + every headless
## test EXCEPT those four), which unblocked this recipe; this recipe's
## ``library isonim_examples`` in turn unblocks isonim-tui's PASS-2, where the
## four deferred ``task_app`` edges arrive via ``uses: "isonim-examples"``.
##
## The exported path is ``src`` by convention default. This repo has **no
## ``src/`` directory** — the demo modules live under ``task_app/`` /
## ``settings_app/`` (+ shared ``services/`` / ``editor/``), consumed as
## ``import task_app/main_tui`` etc. So the export sets ``exportedPath = "."``
## (Cross-Repo-Source-Consumption.md §4.2a.4): the repo ROOT is the importable
## root, exactly what isonim-tui's ``--path:../isonim-examples`` (repo root)
## resolves against. A consumer ``uses: "isonim-examples"`` then gets
## ``../isonim-examples`` on ``--path``, and ``import task_app/main_tui``
## resolves from source.
##
## ===========================================================================
## TEST CORPUS — everything ``just test-matrix`` (the former ``just test``)
## runs, read from the ``Justfile``
## ===========================================================================
##
## ``just test`` is ``repro test`` and ``just build`` is ``repro build``, so this
## graph runs at least what the former ``just test`` ran. That recipe is now
## ``test-matrix`` (``test-orc test-async-perf-matrix test-js``), and the graph
## reads it and the recipes it names from the ``Justfile`` (``staticRead``):
##
##   * ``test-orc``: one ``just _matrix <mm> <mode> <threads>`` line per matrix
##     point (orc release and orc debug, threads on). ``_matrix`` runs every
##     file of the ``tests`` list, which is every top-level
##     ``tests/test_*.nim``. The graph lists that directory at compile time
##     (``walkDir``), so a new test file is in the graph without an edit here,
##     and makes one BUILD edge (``buildNimUnittest.build`` →
##     ``build/test-bin/<stem>[_<point>]``, collected into ``test-builds``) and
##     one EXECUTE edge (``edge.testBinary.run``, collected into ``test``) per
##     file and point. The release point keeps the ids and binaries this graph
##     has always had; the other points add a suffix (``_debug``).
##   * ``test-async-perf-matrix``: the fake-time async-perf demo under each
##     async backend. A line that is exactly a matrix leg (``test-async-perf``:
##     orc, release, threads at Nim's default ``on``) is that leg's edge; the
##     ``asyncdispatch`` line gets edges of its own; the ``chronos`` line, which
##     probes for chronos with ``nim check`` and skips when it is absent, is a
##     shell edge that runs the line as written.
##   * ``test-js``: each file of the ``js-tests`` list, compiled with ``nim js
##     -d:nodejs`` and run under node through isonim's
##     ``tools/run_nim_js_test.py``, which also fails on the failure markers
##     Nim's JS unittest can exit 0 with.
##
## Each of these recipes is checked for the exact shape modelled here (the
## ``tests`` glob, the ``nim-flags`` and ``src-paths`` values, the ``_matrix``
## and ``test-js`` command lines, the async-perf flags). A change the graph
## does not model stops the evaluation with a message naming the recipe, so a
## leg is never silently dropped from ``just test``.
##
## Every test runs as the recipe runs it, including the ones that need what a
## headless host may lack: the launcher tests start a built
## ``build/backends/isonim-examples-<renderer>`` (``just build-backends``), the
## Android device tests need ``adb`` and a device, and the GPUI / Freya tests
## load the renderers' prebuilt Rust shims. They pass or fail here exactly as
## they do under ``just test-matrix``.
##
## ``paths = @[".", "tests", <non-uses: trees>]`` supplies the repo ROOT (so
## ``import task_app/...`` / ``settings_app/...`` / ``services/...`` /
## ``editor/...`` resolve — the ``config.nims`` ``switch("path", "$config")``
## equivalent), the ``tests`` root (the ``Justfile``'s ``src-paths``,
## ``--path:tests`` — the per-test helpers under ``tests/helpers/`` resolve via
## ``import ./helpers/...``), the two THIRD-PARTY status-im trees, and the two
## isonim-android roots. The THIRTEEN library-sibling ``src`` roots are
## threaded off the ``uses:`` ``nimPathDirs`` channel, NOT spelled here. The
## ``Justfile``'s ``nim-flags`` (``--styleCheck:usages --styleCheck:error``)
## are set in ``config.nims``, which every compile here reads, because the
## typed ``nim c`` / ``nim js`` calls have no flag for them.
##
## **Freya-shim rpath.** The Freya renderer's ``bindings.nim`` FFI is a
## bare-soname ``{.dynlib: "libfreya_nim_shim.so".}`` (unlike the GPUI
## bindings, which resolve an ABSOLUTE ``currentSourcePath()``-derived path
## into ``../isonim-gpui/rust/target/debug`` — so the GPUI shim loads with no
## env). So every test that constructs a ``FreyaRenderer`` (the freya
## leaves / parity tests) needs ``libfreya_nim_shim.so`` reachable at run
## time. Rather than an ``LD_LIBRARY_PATH`` env, every test BUILD edge bakes
## an absolute ``-Wl,-rpath,../isonim-freya/rust/target/debug`` (the same
## intent as ``isonim-freya/repro.nim``'s own rpath), so a freya-constructing
## binary ``dlopen``s the prebuilt sibling shim from its rpath. The shim is a
## PREBUILT native artifact from the isonim-freya sibling build (reprobuild's
## dev shell has no ``cargo`` tool to rebuild it here — it is out-of-band, per
## the isonim-freya recipe header). The GPUI shim likewise must be prebuilt in
## the sibling; both are present from the landed sibling recipe builds.
##
## **Product fix folded in (separate commit).** ``test_freya_leaves_end_to_end``
## asserted the OLD ASCII checkbox markers ``[ ]`` / ``[x]``, but the Freya
## leaves' Round-10 "designed checkbox" redesign (``task_app/freya/leaves.nim``
## — a deliberate visual affordance) renders a hollow ``☐`` (off) / filled
## ``✓`` (on), distinct from the TUI flavour's ASCII markers. The test golden
## predated that redesign (STALE golden — the same class the landed sibling
## recipes fixed): the assertions are refreshed to the current designed
## glyphs (NOT weakened — every structural + count + class assertion stands).
##
## **Tool provisioning.** ``defaultToolProvisioning "path"`` matches the
## canonical recipes: the nix dev shell puts ``nim`` + ``gcc`` (+ the
## renderer siblings' system libs — yoga / tree-sitter — on the linker path)
## on the environment, so the weak-local PATH resolver is the right default.
## It is also required for the ``uses:`` declarations to resolve at all
## ("typed tool provisioning is required for uses declarations").


import std/[algorithm, os, strutils]
import repro_project_dsl
import repro_dsl_stdlib/foreign_env
import repro_dsl_stdlib/packages/sh as sh

# ``ct_test_nim_unittest`` supplies the ``buildNimUnittest.build(...)`` typed
# tool used by every test BUILD edge and the ``edge.testBinary.run(...)`` UFCS
# dispatch for the EXECUTE edges. It re-exports ``repro_project_dsl`` so the
# import order is unimportant. Like the other consumer sibling recipes this
# file does NOT import ``ct_test_runner_install`` (engine-coupled,
# reprobuild-internal): the execute edges route through the engine's default
# direct-binary runner (run the binary, key on exit status), which is exactly
# the exit-0 verification this corpus needs — Nim ``unittest`` prints per-suite
# results and exits non-zero on failure.
import ct_test_nim_unittest

# Absolute rpath to the prebuilt Freya Rust cdylib directory (see the
# Freya-shim rpath note in the module docstring). ``currentSourcePath`` is
# this ``repro.nim`` at the repo root, so ``parentDir`` is the repo root;
# joining ``../isonim-freya/rust/target/debug`` + ``absolutePath`` yields the
# directory that holds ``libfreya_nim_shim.so``.
const repoRoot = currentSourcePath().parentDir()
let freyaShimRpath =
  absolutePath(repoRoot / ".." / "isonim-freya" / "rust" / "target" / "debug")

# --- What the ``Justfile``'s ``test-matrix`` runs ---------------------------
# (See TEST CORPUS in the module docstring.) The helpers below read the
# ``Justfile`` text at compile time. Each ``doAssert`` names the recipe or
# variable whose shape changed, so a change the graph does not model stops
# the evaluation instead of dropping a leg from ``just test``.

const justfileText = staticRead("Justfile")

proc justVar(justfile, name: string): string =
  ## The right-hand side of the ``name := ...`` assignment, as written.
  for line in justfile.splitLines:
    if line.startsWith(name & " := "):
      return line[(name & " := ").len .. ^1]
  doAssert false, "the Justfile has no `" & name & " := ...` line"

proc justRecipeHeader(justfile, recipe: string): string =
  ## The ``recipe [params]: [deps]`` line of ``recipe``.
  for line in justfile.splitLines:
    if line.len == 0 or line[0] in {' ', '\t', '#'}: continue
    let colon = line.find(':')
    if colon <= 0 or (colon + 1 < line.len and line[colon + 1] == '='):
      continue
    let words = line[0 ..< colon].splitWhitespace
    if words.len > 0 and words[0] == recipe:
      return line
  doAssert false, "the Justfile has no `" & recipe & ":` recipe"

proc justRecipeDeps(justfile, recipe: string): seq[string] =
  ## The recipes ``recipe`` depends on, in order.
  let header = justRecipeHeader(justfile, recipe)
  header[header.find(':') + 1 .. ^1].splitWhitespace

proc justRecipeLines(justfile, recipe: string): seq[string] =
  ## The command lines of ``recipe``: its indented body with comments (and a
  ## shebang) and blank lines dropped, each ``\``-continued line joined into
  ## one, a leading ``@`` and every ``{{rq}} `` bridge prefix removed, and
  ## runs of blanks collapsed to one.
  let header = justRecipeHeader(justfile, recipe)
  var inBody = false
  var pending = ""
  for raw in justfile.splitLines:
    if not inBody:
      if raw == header: inBody = true
      continue
    if raw.len > 0 and raw[0] notin {' ', '\t'}: break
    var line = raw.strip
    if pending.len == 0 and (line.len == 0 or line.startsWith("#")): continue
    if pending.len == 0 and line.startsWith("@"): line = line[1 .. ^1]
    let continued = line.endsWith("\\")
    if continued: line = line[0 ..< ^1]
    pending.add(line & " ")
    if not continued:
      result.add pending.replace("{{rq}} ", "").splitWhitespace.join(" ")
      pending = ""
  doAssert pending.len == 0, "the `" & recipe & "` recipe ends in a `\\`"

type
  MatrixPoint = object
    mm, mode, threads: string  ## ``_matrix``'s three parameters
    suffix: string             ## of the edge ids and binaries

  AsyncLeg = object
    recipe: string             ## the ``test-async-perf-*`` recipe
    source: string
    mm: string
    defines: seq[string]
    threads: string            ## ``--threads:`` value, "" = Nim's default
    shell: string              ## non-empty: the line, run as written

const
  expectedTestsGlob =
    "`find tests -maxdepth 1 -type f -name 'test_*.nim' | sort | tr '\\n' ' '`"
  # The flags ``nim-flags`` and ``src-paths`` add. The graph gets the first
  # from ``config.nims`` and the second as the ``tests`` entry of
  # ``basePaths``; a flag added to either variable has to be modelled here.
  expectedNimFlags = "\"--styleCheck:usages --styleCheck:error\""
  expectedSrcPaths = "\"--path:tests\""
  expectedMatrixLine = "if ! nim c {{nim-flags}} {{src-paths}} " &
    "--mm:{{mm}} -d:{{mode}} --threads:{{threads}} -r \"$t\" 2>&1 | " &
    "tee -a test-logs/{{mm}}-{{mode}}-threads-{{threads}}.log; then"
  expectedJsLine = "if ! { nim js -d:nodejs {{nim-flags}} {{src-paths}} " &
    "--out:\"$out\" \"$t\" && python3 ../isonim/tools/run_nim_js_test.py " &
    "\"$out\"; } 2>&1 | tee -a test-logs/test-js.log; then"
  # isonim's JS test runner, which ``test-js`` runs through its sibling path.
  jsTestRunner = "../isonim/tools/run_nim_js_test.py"

proc nimFlagsExpanded(): string =
  justVar(justfileText, "nim-flags").strip(chars = {'"'}) & " " &
    justVar(justfileText, "src-paths").strip(chars = {'"'})

proc parseMatrixPoints(): seq[MatrixPoint] =
  ## The ``just _matrix <mm> <mode> <threads>`` lines of ``test-orc``.
  for line in justRecipeLines(justfileText, "test-orc"):
    let w = line.splitWhitespace
    doAssert w.len == 5 and w[0] == "just" and w[1] == "_matrix",
      "repro.nim models `test-orc` lines of the form " &
      "`just _matrix <mm> <mode> <threads>` only: " & line
    var p = MatrixPoint(mm: w[2], mode: w[3], threads: w[4])
    if p.mode != "release": p.suffix.add "_" & p.mode
    if p.mm != "orc": p.suffix.add "_" & p.mm
    if p.threads != "on": p.suffix.add "_threads_" & p.threads
    for q in result:
      doAssert q.suffix != p.suffix, "`test-orc` runs one point twice: " & line
    result.add p
  doAssert result.len > 0, "`test-orc` has no `just _matrix` line"

proc parseAsyncLeg(recipe: string): AsyncLeg =
  ## One ``test-async-perf-*`` recipe: a single ``nim c ... -r <source>``
  ## line, or the chronos probe-then-run line, kept as a shell leg.
  let lines = justRecipeLines(justfileText, recipe)
  doAssert lines.len == 1, "repro.nim models one command line in `" &
    recipe & "`: " & lines.join(" / ")
  let line = lines[0]
  result = AsyncLeg(recipe: recipe)
  if line.startsWith("if "):
    # The probe and the run as written, with the two variables expanded.
    doAssert "{{" notin line.multiReplace(("{{nim-flags}}", ""),
        ("{{src-paths}}", "")),
      "repro.nim cannot expand this `" & recipe & "` line: " & line
    result.shell = line.multiReplace(
      ("{{nim-flags}}", justVar(justfileText, "nim-flags").strip(chars = {'"'})),
      ("{{src-paths}}", justVar(justfileText, "src-paths").strip(chars = {'"'})))
    return
  let w = line.splitWhitespace
  doAssert w.len >= 4 and w[0] == "nim" and w[1] == "c" and w[^2] == "-r",
    "repro.nim models `" & recipe & "` as `nim c ... -r <source>`: " & line
  result.source = w[^1]
  for word in w[2 ..< ^2]:
    if word in ["{{nim-flags}}", "{{src-paths}}"]: discard
    elif word.startsWith("--mm:"): result.mm = word["--mm:".len .. ^1]
    elif word.startsWith("-d:"): result.defines.add word["-d:".len .. ^1]
    elif word.startsWith("--threads:"):
      result.threads = word["--threads:".len .. ^1]
    else:
      doAssert false, "repro.nim does not model the option `" & word &
        "` of `" & recipe & "`: " & line

proc listTestStems(): seq[string] =
  ## Every top-level ``tests/test_*.nim``, sorted: what the ``tests`` glob
  ## (``find tests -maxdepth 1 -type f -name 'test_*.nim' | sort``) lists.
  for kind, path in walkDir(repoRoot / "tests", relative = true):
    if kind == pcFile and path.startsWith("test_") and path.endsWith(".nim"):
      result.add path[0 ..< ^(".nim".len)]
  result.sort()
  doAssert result.len > 0, "no tests/test_*.nim found"

const
  testStems = listTestStems()
  matrixPoints = parseMatrixPoints()
  jsTestStems = block:
    var stems: seq[string] = @[]
    for word in justVar(justfileText, "js-tests").strip(chars = {'"'}).splitWhitespace:
      doAssert word.startsWith("tests/") and word.endsWith(".nim"),
        "unexpected entry in the Justfile's js-tests list: " & word
      stems.add word["tests/".len ..< ^(".nim".len)]
    stems

static:
  doAssert justVar(justfileText, "tests") == expectedTestsGlob,
    "the Justfile's `tests` list is no longer the top-level tests/test_*.nim " &
    "glob that repro.nim lists (listTestStems); model the new list"
  doAssert justVar(justfileText, "nim-flags") == expectedNimFlags and
    justVar(justfileText, "src-paths") == expectedSrcPaths,
    "the Justfile's `nim-flags` / `src-paths` changed; give the graph's " &
    "compiles the same flags (config.nims or basePaths) and update repro.nim"
  doAssert justRecipeDeps(justfileText, "test-matrix") ==
    @["test-orc", "test-async-perf-matrix", "test-js"],
    "`test-matrix` (what `just test` ran before it ran this graph) names " &
    "recipes repro.nim does not model"
  doAssert justRecipeDeps(justfileText, "test-orc").len == 0 and
    justRecipeDeps(justfileText, "test-js").len == 0
  var matrixLines = 0
  for line in justRecipeLines(justfileText, "_matrix"):
    if "nim " in line:
      doAssert line == expectedMatrixLine,
        "repro.nim does not model this `_matrix` line: " & line
      inc matrixLines
  doAssert matrixLines == 1, "`_matrix` must compile each test once"
  doAssert "for t in {{tests}}; do" in justRecipeLines(justfileText, "_matrix")
  var jsLines = 0
  for line in justRecipeLines(justfileText, "test-js"):
    if "nim " in line:
      doAssert line == expectedJsLine,
        "repro.nim does not model this `test-js` line: " & line
      inc jsLines
  doAssert jsLines == 1, "`test-js` must compile each test once"
  doAssert "for t in {{js-tests}}; do" in justRecipeLines(justfileText, "test-js")
  doAssert justRecipeDeps(justfileText, "test-async-perf-matrix").len > 0

package isonim_examples:
  defaultToolProvisioning "path"

  devEnv:
    useFlakeDevShell()

  uses:
    # Toolchain floor — the PATH-resolvable binaries the build needs. ``nim``
    # compiles every test binary (the ``buildNimUnittest.build`` edges below,
    # matching the nimble file's ``requires "nim >= 2.0.0"``) and every JS
    # test bundle (``nim.js``); ``gcc`` is the C back-end ``nim c`` shells out
    # to and links through (it also compiles isonim's vendored Yoga C++ + the
    # tree-sitter grammar C sources the renderer siblings pull in).
    # ``python3`` runs isonim's JS test runner and ``node`` the bundle it
    # starts (``test-js``). Sufficient for the path-mode resolver under
    # ``nix develop``.
    "nim >=2.0"
    "gcc >=12"
    "python3 >=3.9"
    "node >=20"

    # The THIRTEEN landed sibling Nim-library producers this repo consumes
    # from source (SC-11 develop-mode). Naming each workspace project here
    # makes reprobuild build the sibling from source (its ``library`` edge)
    # and thread its ``src/`` root onto this repo's ``nim c --path:`` via the
    # ``nimPathDirs`` aux channel — replacing the ``config.nims``
    # ``--path:../<repo>/src`` literals. See the SIBLING CONSUMPTION section
    # of the module docstring for the per-sibling import mapping. (isonim-
    # android is threaded via ``paths:`` instead — it declares no ``library``
    # export; see the NON-uses: section.)
    "isonim"              # library isonim
    "isonim-tui"          # library isonim_tui
    "isonim-freya"        # library isonim_freya
    "isonim-gpui"         # library isonim_gpui
    "isonim-cocoa"        # library isonim_cocoa
    "isonim-render-serve" # library isonim_render_serve
    "isonim-tui-serve"    # library isonim_tui_serve
    "nim-acp"             # library nim_acp
    "nim-agent-harbor"    # library nim_agent_harbor
    "nim-agents"          # library nim_agents
    "nim-everywhere"      # library nim_everywhere
    "nim-pty"             # library nim_pty
    "nim-termctl"         # library nim_termctl

  # Library declaration — the demo tree is importable when this package is
  # consumed via ``uses: "isonim-examples"`` (the isonim-tui PASS-2
  # ``task_app`` edges; see the LIBRARY EXPORT note in the module docstring).
  # The exported root is the repo ROOT (``exportedPath = "."``) because the
  # demo modules live under ``task_app/`` / ``settings_app/`` — there is no
  # ``src/`` directory. A consumer then ``import task_app/main_tui`` etc.
  library isonim_examples:
    exportedPath: "."

  build:
    # Two-edge test template (Package-Model.md §"The test template"): one
    # compile BUILD edge + one EXECUTE edge per test file and matrix point.
    # BUILD halves collect into ``test-builds`` (compile verification);
    # EXECUTE halves into ``test`` so ``repro test`` / ``repro build test``
    # materialise the runnable closure (each execute edge transitively
    # depends on its build edge). A bare ``repro build`` (``just build``)
    # builds every edge outside ``test``: every test binary and JS bundle.
    #
    # ``basePaths`` supplies the repo ROOT (``import task_app/... /
    # settings_app/... / services/... / editor/...``), the ``tests`` root
    # (per-test ``./helpers/...``), the two THIRD-PARTY status-im trees, and
    # the two isonim-android roots (no ``library`` export → threaded here, not
    # via ``uses:``; see the module docstring). The THIRTEEN library-sibling
    # ``src`` roots are threaded off the ``uses:`` ``nimPathDirs`` channel,
    # NOT listed here.
    const basePaths = @[
      ".", "tests",
      "../nim-faststreams", "../nim-stew",
      "../isonim-android/nim-lib/src", "../isonim-android/src",
    ]
    # The demo trees + shared helper dirs + the nimble file are declared
    # inputs so the monitor tracks the transitively imported module trees.
    const demoInputs = @[
      "task_app", "settings_app", "conversation_app", "editor_chrome",
      "services", "editor", "tests/helpers", "tests/leaf_trees",
      "config.nims", "isonim_examples.nimble"]

    # Every test BUILD edge bakes the absolute Freya-shim rpath so a binary
    # that constructs a ``FreyaRenderer`` ``dlopen``s the prebuilt sibling
    # ``libfreya_nim_shim.so`` at run time with no ``LD_LIBRARY_PATH`` (see
    # the Freya-shim rpath note in the module docstring). It is harmless on
    # binaries that never load the shim (an unused rpath entry).
    let freyaRpathPassL = @["-Wl,-rpath," & freyaShimRpath]

    var testBuildActions: seq[BuildActionDef] = @[]
    var testExecuteActions: seq[BuildActionDef] = @[]
    # What makes two legs the same test run, and the edge that runs it.
    var legEdges: seq[tuple[key: string, run: BuildActionDef]] = @[]

    proc legKey(source, mm: string; defines: seq[string];
                threadsOn: bool): string =
      var d = defines
      d.sort()
      source & "|" & mm & "|" & d.join(",") & "|" & $threadsOn

    proc nimTest(source, name, mm: string; defines: seq[string];
                 threadsOn: bool): BuildActionDef =
      ## The build and execute edges of one ``nim c -r`` leg; a leg that is
      ## exactly one already made (same source, memory manager, defines and
      ## threads) is that leg's execute edge.
      let key = legKey(source, mm, defines, threadsOn)
      for (k, run) in legEdges:
        if k == key: return run
      let edge = buildNimUnittest.build(
        source = source,
        binary = "build/test-bin/" & name,
        defines = defines,
        paths = basePaths,
        mm = mm,
        threadsOn = threadsOn,
        extraPassL = freyaRpathPassL,
        actionId = "isonim-examples.test_build." & name,
        extraInputs = demoInputs)
      testBuildActions.add(edge.action)
      # ``registerImplicitName = false``: the BUILD edge already owns the
      # binary basename as the implicit target name; the explicit
      # ``actionId`` is the execute edge's selector (two-edge shape).
      result = edge.testBinary.run(
        actionId = "isonim-examples.test_execute." & name,
        registerImplicitName = false)
      testExecuteActions.add(result)
      legEdges.add((key, result))

    # ---- ``test-orc``: every test at every ``_matrix`` point ---------------
    var orcActions: seq[BuildActionDef] = @[]
    for point in matrixPoints:
      # ``buildNimUnittest`` passes ``--threads:on`` or nothing, and Nim 2's
      # default is on, so a threads-off point cannot be spelled here yet.
      doAssert point.threads == "on", "repro.nim models `test-orc` points " &
        "with threads on only, not " & point.threads
      for stem in testStems:
        orcActions.add nimTest("tests/" & stem & ".nim", stem & point.suffix,
          point.mm, @[point.mode], threadsOn = true)

    # ---- ``test-async-perf-matrix``: the async backends --------------------
    var asyncActions: seq[BuildActionDef] = @[]
    for recipe in justRecipeDeps(justfileText, "test-async-perf-matrix"):
      let leg = parseAsyncLeg(recipe)
      let name = recipe.replace("-", "_")
      if leg.shell.len > 0:
        let run = sh.shell(command = leg.shell, cacheable = false,
          actionId = "isonim-examples.test_execute." & name,
          extraInputs = demoInputs)
        testExecuteActions.add(run)
        asyncActions.add(run)
      else:
        # No ``--threads:`` is Nim 2's default, on; as above, off cannot be
        # spelled by ``buildNimUnittest``.
        doAssert leg.threads in ["", "on"], "repro.nim models `" & recipe &
          "` with threads on only, not " & leg.threads
        asyncActions.add nimTest(leg.source, name, leg.mm, leg.defines,
          threadsOn = true)

    # ---- ``test-js``: each ``js-tests`` file under node --------------------
    var jsActions: seq[BuildActionDef] = @[]
    for stem in jsTestStems:
      let jsOut = "build/test-bin/" & stem & ".js"
      let compile = nim.js(
        source = "tests/" & stem & ".nim", output = jsOut,
        defines = @["nodejs"], paths = basePaths,
        hintsOff = true, warningsOff = true,
        actionId = "isonim-examples.test_js_build." & stem,
        extraInputs = demoInputs)
      testBuildActions.add(compile)
      let run = sh.shell(command = "python3 " & jsTestRunner & " " & jsOut,
        cacheable = false, actionId = "isonim-examples.test_js." & stem,
        after = @[compile], extraInputs = @[jsOut, jsTestRunner])
      testExecuteActions.add(run)
      jsActions.add(run)

    discard collect("test-orc", orcActions)
    discard collect("test-async-perf-matrix", asyncActions)
    discard collect("test-js", jsActions)
    discard collect("test", testExecuteActions)
    discard collect("test-builds", testBuildActions)
