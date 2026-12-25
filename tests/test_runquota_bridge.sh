#!/usr/bin/env bash
#
# test_runquota_bridge.sh — the recipes that still call the compiler, node,
# Playwright and `nix build` directly take a RunQuota lease through `{{rq}}`,
# and two sessions running them at once stay inside one shared budget.
#
# WHY IT EXISTS. `just build` and `just test` run through the Reprobuild graph,
# which leases every action itself. The other recipes, among them
# `test-matrix` and `_matrix` that CI's nix lane runs directly, put `{{rq}}`
# (`runquota.just`) in front of each heavy command. Without it every checkout,
# agent session or CI job on a host assumes it owns every core. A recipe that
# loses its prefix still passes, so this is the only thing that notices.
#
# WHAT IS REAL.
#   * the real `just` runs the REAL `Justfile` and `runquota.just` of this
#     repository, copied into two staged checkouts;
#   * a REAL `runquotad` on a private socket in a scratch directory, with a
#     one-slot budget, and the REAL `runquota run` bridge, found by the real
#     probe in `runquota.just`;
#   * the test lists the recipes loop over (`tests`, `js-tests`) are read from
#     the real Justfile and the real `tests/` directory, so a test added to
#     either needs no edit here;
#   * peak concurrency is MEASURED by sampling /proc every 30 ms for the whole
#     contended run (counting live stub processes), not read from a log.
#
# WHAT IS MOCKED, AND WHY. `nim`, `node`, `npm`, `npx`, `yarn` and `nix` are
# STUB executables placed first on PATH. The real recipes compile and run
# some 140 tests and build the editor and its launchers; running them to
# measure scheduling would measure the compiler. The property under test is
# which commands the Justfile hands to the bridge and that the bridge bounds
# them, so each stub stands in for "a process that holds one slot for a
# moment", and logs its argv and the RUNQUOTA_RUN_WIDTH it was started with.
# A stub never forks (a forked child would be a second process in the
# sampler), which is why it waits with a timed `read` on a FIFO instead of
# `sleep`. The `nix` stub also prints a staged directory for
# `--print-out-paths`, which `editor-build` copies the vendor bundle from.
# `python3` is a stub that only exits 0: `test-js` runs isonim's JS test
# runner with it, which is not bridged and is not in the staged checkouts.
# `direnv` is a stub that runs the command after `exec DIR`, so
# `editor-screenshot-gallery` reaches its `node` stub without a real
# environment.
#
# THE FALSIFYING MUTATION is built in: `--mutate-drop-bridge` strips `{{rq}} `
# from the staged Justfile. The run must then FAIL (no command gets a width,
# and the two contended sessions run at once, over the budget);
# `--mutate-drop-bridge` exits 0 only when it did fail.
#
# Not exercised: `editor-serve` and `editor-serve-all`. Their `node` server
# runs until it is stopped and is deliberately not bridged (it would hold a
# lease for as long as it serves); the builds they run first are
# `editor-build` and `build-backends`, which are exercised below.
#
# Run: bash tests/test_runquota_bridge.sh [--require] [--mutate-drop-bridge]
#
# Exit codes:
#   0  every check passed (with --mutate-drop-bridge: the mutated run failed,
#      as it must)
#   1  a check failed (with --mutate-drop-bridge: the mutated run PASSED,
#      which means the test cannot tell a bridged Justfile from an unbridged one)
#   3  not run: no `just`, no `runquota` with the `run` verb, no `runquotad`
#      beside it, or no /proc (with --require this is exit 1); the reason is
#      printed

set -uo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
require=0
mutate=0
for arg in "$@"; do
  case "${arg}" in
  --require) require=1 ;;
  --mutate-drop-bridge) mutate=1 ;;
  *)
    echo "unknown argument: ${arg}" >&2
    exit 2
    ;;
  esac
done

not_run() {
  echo "NOT RUN: $*" >&2
  if [ "${require}" -eq 1 ]; then exit 1; fi
  exit 3
}

budget_slots=1
# One recipe at a time the stubs only need to start; two sessions at once
# need them to overlap long enough for the sampler to see it.
quick_seconds=0.05
contended_seconds=0.3
# A hung daemon or a lost grant must fail the test, not hang it.
deadline_seconds=600

[ -d /proc/self ] || not_run "no /proc: the sampler reads /proc/<pid>/cmdline (Linux only)"
command -v just >/dev/null 2>&1 || not_run "no just on PATH"
rq_cli="$(command -v runquota 2>/dev/null || true)"
[ -n "${RUNQUOTA_BIN_DIR:-}" ] && rq_cli="${RUNQUOTA_BIN_DIR}/runquota"
[ -n "${rq_cli}" ] && [ -x "${rq_cli}" ] || not_run "no runquota on PATH (or in RUNQUOTA_BIN_DIR)"
rq_dir="$(dirname "${rq_cli}")"
rqd="${rq_dir}/runquotad"
[ -x "${rqd}" ] || not_run "no runquotad beside ${rq_cli}"
# A runquota that predates `run` prints its usage and exits 0 for it.
if ! "${rq_cli}" run --adapter list 2>/dev/null | grep -q '^adapters'; then
  not_run "${rq_cli} has no \`run\` verb"
fi

checks=0
failures=0
ok() {
  checks=$((checks + 1))
  printf '  [OK]     %s\n' "$*"
}
bad() {
  checks=$((checks + 1))
  failures=$((failures + 1))
  printf '  [FAILED] %s\n' "$*"
}

# A short parent: a Unix socket path is limited to about 100 bytes.
work="$(mktemp -d /tmp/exrq.XXXXXX)"
daemon_pid=""
sampler_pid=""
# shellcheck disable=SC2329 # invoked by the EXIT trap
cleanup() {
  if [ -n "${sampler_pid}" ]; then kill "${sampler_pid}" 2>/dev/null || true; fi
  # Only the daemon this script started: by its recorded PID, and only while
  # that PID is alive and its command line still names this run's directory.
  if [ -n "${daemon_pid}" ] && kill -0 "${daemon_pid}" 2>/dev/null &&
    ps -ww -o command= -p "${daemon_pid}" 2>/dev/null | grep -qF -- "${work}"; then
    kill "${daemon_pid}" 2>/dev/null || true
    wait "${daemon_pid}" 2>/dev/null || true
  fi
  rm -rf "${work:?}"
}
trap cleanup EXIT

# --- the stub toolchain ------------------------------------------------------
stubs="${work}/stubs"
mkdir -p "${stubs}"
mkfifo "${work}/hold"
log="${work}/stub.log"
: >"${log}"
vendor="${work}/vendor"
mkdir -p "${vendor}"
for f in tiptap.umd.js xterm.umd.js xterm.css MANIFEST.txt; do : >"${vendor}/${f}"; done
cat >"${stubs}/nim" <<'STUB'
#!/usr/bin/env bash
# Stub tool: holds one slot for EXRQ_STUB_SECONDS and logs how it was started.
# No fork, so exactly one process per invocation is visible to the sampler.
case "${1:-}" in --version) echo "stub"; exit 0 ;; esac
printf 'start %s %s %s width=%s argv=%s\n' "${EPOCHREALTIME}" "${EXRQ_SESSION:-}" \
	"${BASH_SOURCE[0]##*/}" "${RUNQUOTA_RUN_WIDTH:--}" "$*" >>"${EXRQ_LOG}"
# `nix build --print-out-paths` (editor-build): the staged vendor bundle.
case " $* " in *" --print-out-paths "*) printf '%s\n' "${EXRQ_VENDOR}" ;; esac
read -r -t "${EXRQ_STUB_SECONDS}" -u 9 9<>"${EXRQ_HOLD}"
printf 'end %s %s\n' "${EPOCHREALTIME}" "${EXRQ_SESSION:-}" >>"${EXRQ_LOG}"
exit 0
STUB
for tool in node npm npx yarn nix; do cp "${stubs}/nim" "${stubs}/${tool}"; done
printf '#!/usr/bin/env bash\nexit 0\n' >"${stubs}/python3"
cat >"${stubs}/direnv" <<'STUB'
#!/usr/bin/env bash
# Stub: `direnv exec DIR CMD...` runs CMD.
[ "${1:-}" = exec ] || exit 2
shift 2
exec "$@"
STUB
chmod +x "${stubs}"/*

# --- staged checkouts of this repository's Justfile -------------------------
# The `tests` glob lists `tests/test_*.nim`: empty files with the real names.
# `editor-build` copies `editor/index.html`; the launcher recipes append to
# `test-logs/` without creating it; the Playwright recipes `cd tests/browser`.
stage() {
  local dir="$1" t
  mkdir -p "${dir}/tests/browser" "${dir}/editor" "${dir}/test-logs"
  cp "${repo_root}/Justfile" "${repo_root}/runquota.just" "${dir}/"
  for t in "${repo_root}"/tests/test_*.nim; do : >"${dir}/tests/${t##*/}"; done
  : >"${dir}/editor/index.html"
  if [ "${mutate}" -eq 1 ]; then
    # The falsifying mutation: no bridge in any recipe.
    sed -i 's/{{rq}} //g' "${dir}/Justfile"
  fi
}
stage "${work}/co-a"
stage "${work}/co-b"

# --- a private daemon with a small budget ------------------------------------
sock="${work}/d.sock"
export RUNQUOTA_SOCKET="${sock}"
export RUNQUOTA_ENDPOINT_SCOPE=private
# A lease this test itself runs under (a wrapper that leases the whole run, or
# CI) exports its width and stats key; a stand-in that inherited them would
# count as leased with the bridge removed, so they go too.
unset RUNQUOTA_USER_ENDPOINT_DIR RUNQUOTA_ENDPOINT_GROUP RUNQUOTA_ENDPOINT_OWNER_UID \
  RUNQUOTA_EXIT_WITH_PARENT RUNQUOTA_EXIT_WITH_PARENT_PID LISTEN_PID LISTEN_FDS \
  LISTEN_FDNAMES RUNQUOTA_PARENT_LEASE RUNQUOTA_RUN_WIDTH RUNQUOTA_RUN_STATS_KEY \
  RQ ISONIM_SCENARIO_NODE
"${rqd}" --socket "${sock}" --host-config "${work}/host.toml" \
  --host-identity-file "${work}/host-id" --estimate-db "${work}/est.sqlite" \
  --no-write-stats --ambient-sample-interval-millis 0 \
  --memory-pressure-source unavailable --cpu-milli $((budget_slots * 1000)) \
  >"${work}/daemon.log" 2>&1 &
daemon_pid=$!
up=0
for _ in $(seq 1 100); do
  if "${rq_cli}" status >/dev/null 2>&1; then
    up=1
    break
  fi
  sleep 0.1
done
if [ "${up}" -ne 1 ]; then
  echo "the private daemon did not answer on ${sock}:" >&2
  cat "${work}/daemon.log" >&2
  exit 1
fi

echo "=== the bridged recipes on a ${budget_slots}-slot budget ==="
echo "    runquota: ${rq_cli}  ($("${rq_cli}" --version 2>&1 | head -1))"
[ "${mutate}" -eq 1 ] && echo "    MUTATION: {{rq}} removed from the staged Justfile"
echo

# run_recipe SESSION SECONDS RECIPE ARGS... -> exit status of `just RECIPE ARGS...`
run_recipe() {
  local session="$1" seconds="$2"
  shift 2
  (
    cd "${work}/co-${session}" || exit 99
    export EXRQ_LOG="${log}" EXRQ_STUB_SECONDS="${seconds}" EXRQ_HOLD="${work}/hold"
    export EXRQ_SESSION="examples-${session}" EXRQ_VENDOR="${vendor}"
    export PATH="${stubs}:${rq_dir}:${PATH}"
    timeout "${deadline_seconds}" just "$@" >>"${work}/out-${session}.txt" 2>&1
  )
}

# The test lists the recipes loop over: the files the `tests` glob finds in
# the staged checkout, and the words of `js-tests`.
n_tests="$(find "${work}/co-a/tests" -maxdepth 1 -type f -name 'test_*.nim' | wc -l)"
n_js="$(sed -n 's/^js-tests := "\(.*\)"$/\1/p' "${work}/co-a/Justfile" | wc -w)"
n_async="$(sed -n 's/^test-async-perf-matrix: //p' "${work}/co-a/Justfile" | wc -w)"
if [ "${n_tests}" -lt 1 ] || [ "${n_js}" -lt 1 ] || [ "${n_async}" -ne 3 ]; then
  echo "could not read the test lists from the Justfile (tests=${n_tests}" \
    "js-tests=${n_js} async-perf recipes=${n_async}, 3 expected)" >&2
  exit 1
fi

# --- 1. every bridged recipe, one at a time: each heavy command has a lease ---
# recipe|its arguments|how many stub commands it must start
#
# `test-matrix` is what `just test` ran before it ran the graph, and what CI's
# nix lane runs: `test-orc` (the `tests` list at two points), the async-perf
# backends (one compile each; the chronos recipe's `nim check` probe passes
# against the stub, so it compiles too: 4 commands) and `test-js`. The
# `test-browser-*` recipes and `test-editor-visual-gates` also run
# `editor-build` (`nim js` + `nix build`: 2), and the `test-browser-*` recipes,
# the screenshot recipes and `test-editor-visual-gates` run `browser-deps` too:
# the staged `tests/browser` has no `node_modules`, so its `npm ci` runs (1).
cases=(
  "_matrix|orc release on|${n_tests}"
  "test-matrix||$((2 * n_tests + 4 + n_js))"
  "test-orc||$((2 * n_tests))"
  "test-async-perf-matrix||4"
  "test-js||${n_js}"
  "test-unit||${n_tests}"
  "test-integration||${n_tests}"
  "lint-nim||${n_tests}"
  "build-backends||4"
  "build-backends-dev-pixel-tui||1"
  "build-backends-macos||1"
  "build-backends-android||1"
  "build-backends-ios||1"
  "editor-build||2"
  "browser-deps||1"
  "test-browser-conversation||4"
  "test-browser-task||4"
  "test-browser-settings||4"
  "test-browser-chrome||4"
  "editor-screenshot||2"
  "editor-screenshot-view|shell|2"
  "editor-screenshot-size|wide|2"
  "editor-screenshot-gallery||5"
  "test-editor-visual-gates||12"
  "nix-build||1"
)
for c in "${cases[@]}"; do
  IFS='|' read -r recipe args want <<<"${c}"
  before="$(grep -c '^start ' "${log}" || true)"
  # shellcheck disable=SC2086 # the arguments are words
  run_recipe a "${quick_seconds}" "${recipe}" ${args}
  rc=$?
  runs="$(grep '^start ' "${log}" | tail -n +"$((before + 1))")"
  n="$(printf '%s' "${runs}" | grep -c '^start ' || true)"
  unleased="$(printf '%s' "${runs}" | grep -vc ' width=[1-9]' || true)"
  if [ "${rc}" -ne 0 ]; then
    bad "just ${recipe} ${args}: exited ${rc}; last lines:"
    tail -n 6 "${work}/out-a.txt" | sed 's/^/             /'
  elif [ "${n}" -ne "${want}" ]; then
    bad "just ${recipe} ${args}: started ${n} heavy commands, expected ${want}"
  elif [ "${unleased}" -ne 0 ]; then
    bad "just ${recipe} ${args}: ${unleased} of ${n} heavy commands ran with no lease (no RUNQUOTA_RUN_WIDTH): the recipe is not routed through {{rq}}"
  else
    ok "just ${recipe} ${args}: all ${n} heavy commands ran under a lease"
  fi
done

for tool in node npm npx nix; do
  if grep -q "^start .* ${tool} width=[1-9]" "${log}"; then
    ok "${tool} ran under a lease"
  else
    bad "${tool} never ran under a lease"
  fi
done

# One awk pass over the log for each check, not `grep ... | grep -q`: under
# `pipefail` the `-q` reader exits at its first match, the writer then dies of
# SIGPIPE on a log this size, and the pipeline reports failure even though the
# flag is there.
#
# RunQuota's nim adapter sets `--parallelBuild` to the granted width for
# compile commands (`nim c|cpp|js|compile`, not `nim check` or `nim r`). So
# every such call must have run under a lease and carry exactly that width: one
# `--parallelBuild` anywhere in the log would not show that the rest got it.
pb="$(awk '
  /^start / && match($0, / nim width=[^ ]* argv=/) {
    w = substr($0, RSTART + 11, RLENGTH - 17)
    a = substr($0, RSTART + RLENGTH)
    if (a !~ /^(c|cpp|js|compile) /) next
    n++
    if (w !~ /^[0-9]+$/) { bad++; next }
    if (match(a, /--parallelBuild:[0-9]+/) && substr(a, RSTART + 16, RLENGTH - 16) == w) good++
    else bad++
  }
  END { printf "%d %d %d", n, good, bad }' "${log}")"
read -r pb_n pb_good pb_bad <<<"${pb}"
if [ "${pb_n}" -gt 0 ] && [ "${pb_bad}" -eq 0 ]; then
  ok "the nim adapter set --parallelBuild to the granted width on all ${pb_n} compiles"
else
  bad "--parallelBuild matched the granted width on ${pb_good} of ${pb_n} nim compiles"
fi
# The same for Playwright: every `playwright test` run carries `--workers`
# equal to its grant.
pw="$(awk '
  /^start / && match($0, / npx width=[^ ]* argv=playwright test/) {
    w = substr($0, RSTART + 11)
    sub(/ .*/, "", w)
    n++
    if (w !~ /^[0-9]+$/) { bad++; next }
    if (match($0, /--workers=[0-9]+/) && substr($0, RSTART + 10, RLENGTH - 10) == w) good++
    else bad++
  }
  END { printf "%d %d %d", n, good, bad }' "${log}")"
read -r pw_n pw_good pw_bad <<<"${pw}"
if [ "${pw_n}" -gt 0 ] && [ "${pw_bad}" -eq 0 ]; then
  ok "every Playwright run (${pw_n}) got its grant as its worker count (--workers)"
else
  bad "--workers matched the granted width on ${pw_good} of ${pw_n} Playwright runs; they were started as:"
  grep '^start .* npx width=' "${log}" | sed 's/^/             /'
fi

# --- 2. two sessions at once share the budget --------------------------------
peak_file="${work}/peak"
stop_file="${work}/stop"
echo 0 >"${peak_file}"
# The stub is recognised by its path in /proc/<pid>/cmdline; the bracket keeps
# the sampler's own grep from matching itself.
stub_pat="${stubs%?}[${stubs: -1}]/nim"
(
  peak=0
  while [ ! -e "${stop_file}" ]; do
    n="$(grep -l -a -E -- "${stub_pat}" /proc/[0-9]*/cmdline 2>/dev/null | wc -l)"
    if [ "${n}" -gt "${peak}" ]; then
      peak="${n}"
      echo "${peak}" >"${peak_file}"
    fi
    sleep 0.03
  done
) &
sampler_pid=$!
run_recipe a "${contended_seconds}" test-async-perf-matrix &
pa=$!
run_recipe b "${contended_seconds}" test-async-perf-matrix &
pb=$!
wait "${pa}"
rca=$?
wait "${pb}"
rcb=$?
: >"${stop_file}"
wait "${sampler_pid}" 2>/dev/null || true
sampler_pid=""
peak="$(cat "${peak_file}")"
if [ "${rca}" -eq 0 ] && [ "${rcb}" -eq 0 ]; then
  ok "two concurrent \`just test-async-perf-matrix\` sessions both exited 0"
else
  bad "concurrent sessions exited ${rca} and ${rcb}"
fi
if [ "${peak}" -ge 1 ] && [ "${peak}" -le "${budget_slots}" ]; then
  ok "sampled peak ${peak} <= budget ${budget_slots} across both sessions"
else
  bad "sampled peak ${peak} is outside 1..${budget_slots} (the budget)"
fi

echo
if [ "${failures}" -eq 0 ]; then
  echo "RESULT: OK (${checks} checks)"
  result=0
else
  echo "RESULT: FAILED (${failures} of ${checks} checks)"
  result=1
fi
if [ "${mutate}" -eq 1 ]; then
  if [ "${result}" -ne 0 ]; then
    echo "MUTATION KILLED: the unbridged Justfile failed the test, as it must"
    exit 0
  fi
  echo "MUTATION SURVIVED: the unbridged Justfile passed; this test cannot see the bridge"
  exit 1
fi
exit "${result}"
