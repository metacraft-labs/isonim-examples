#!/usr/bin/env bash
#
# test_browser_deps_recipes.sh — every recipe that runs Playwright depends,
# directly or through other recipes, on the recipe that installs
# `tests/browser/node_modules` (`browser-deps`), and every script under
# `tools/` that loads Playwright loads it from that install.
#
# WHY IT EXISTS. The Playwright recipes `cd tests/browser` and run
# `npx playwright`, which needs `@playwright/test` from
# `tests/browser/node_modules`. The screenshot recipes run
# `node tools/editor-screenshot.mjs`, which loads Playwright too. Nothing else
# in the build installs that directory (it is not committed;
# `tests/browser/package-lock.json` is), so a recipe that reads it without
# depending on `browser-deps` works only in a checkout where someone ran
# `npm ci` by hand, and fails in a fresh one. A script that imports
# `playwright` by its bare name resolves it from `tools/` upward, from a root
# `node_modules` that no recipe installs and no committed lock records, so it
# fails in a fresh checkout even when `browser-deps` has run.
#
# HOW. The recipe graph comes from just itself (`just --dump --dump-format
# json`), not from patterns over the Justfile text: the recipe names, their
# bodies and their dependencies are what just parsed, including the recipes
# `runquota.just` contributes through `import`. A recipe "runs something from
# `tests/browser`" when its body names `tests/browser` or `playwright`, or
# runs a script under `tools/` whose source names Playwright. The install
# recipe itself is exempt; every other such recipe must reach it through its
# dependencies, transitively.
#
# Each such script must not import or require a Playwright package by its
# bare name (that resolves from `tools/` upward); it loads Playwright through
# `tools/browser-playwright.mjs`. That loader is then run for real with
# `node` in a scratch tree: it must load `@playwright/test` from
# `tests/browser/node_modules`, and, when only a root `node_modules` has it,
# it must fail and name `just browser-deps` rather than use the root copy.
# The `@playwright/test` packages there are one-line stand-ins that say which
# copy was loaded; installing the real one would test npm, not the loader.
#
# CONTROL. The scan must find at least the four `test-browser-*` recipes and
# the five screenshot recipes. An empty or short scan (a renamed directory or
# script, a changed dump format) fails instead of passing with nothing
# checked.
#
# NO MOCKS but the stand-in packages above: the real `just`, the real
# Justfile, the real scripts under `tools/`, the real `node`.
#
# Run: bash tests/test_browser_deps_recipes.sh
#
# Exit codes:
#   0  every check passed
#   1  a check failed; each uncovered recipe is named
#   3  not run: no `just`, `python3` or `node` on PATH (the reason is
#      printed)

set -uo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
install_recipe="browser-deps"

command -v just >/dev/null 2>&1 || {
  echo "NOT RUN: no just on PATH" >&2
  exit 3
}
command -v python3 >/dev/null 2>&1 || {
  echo "NOT RUN: no python3 on PATH" >&2
  exit 3
}
command -v node >/dev/null 2>&1 || {
  echo "NOT RUN: no node on PATH" >&2
  exit 3
}

scratch="$(mktemp -d)"
trap 'rm -rf "${scratch}"' EXIT

# `--dump` parses the Justfile and its imports without evaluating any
# backtick, so this runs no recipe and no probe.
if ! dump="$(cd "${repo_root}" && just --dump --dump-format json)"; then
  echo "FAILED: \`just --dump --dump-format json\` did not parse the Justfile" >&2
  exit 1
fi

printf '%s' "${dump}" | python3 -I -c '
import json, os, re, shutil, subprocess, sys

install, root, scratch = sys.argv[1], sys.argv[2], sys.argv[3]
loader = "tools/browser-playwright.mjs"
# The recipes the control requires the scan to find.
required = ["test-browser-conversation", "test-browser-task",
            "test-browser-settings", "test-browser-chrome",
            "editor-screenshot", "editor-screenshot-view",
            "editor-screenshot-size", "editor-screenshot-gallery",
            "test-editor-visual-gates"]
# A body that names the directory or the tool reads tests/browser/node_modules.
reads_browser = re.compile(r"tests/browser|\bplaywright\b")
# A script of this repository that a recipe body runs.
tool_script = re.compile(r"\btools/[\w.-]+\.(?:mjs|cjs|js)\b")
# A Playwright package loaded by its bare name, which Node resolves from the
# script`s own directory upward.
bare_load = re.compile(
    r"(?:\bimport\s*\(|\bfrom|\bimport|\brequire\s*\()\s*"
    r"[\x22\x27](?:@playwright/test|playwright(?:-core)?)(?:/[^\x22\x27]*)?"
    r"[\x22\x27]")

def source(rel):
    path = os.path.join(root, rel)
    return open(path, encoding="utf-8").read() if os.path.isfile(path) else None

def playwright_scripts(text):
    # The scripts under tools/ that this body runs and that name Playwright.
    out = []
    for rel in sorted(set(tool_script.findall(text))):
        src = source(rel)
        if src is not None and re.search(r"playwright", src, re.I):
            out.append(rel)
    return out

dump = json.load(sys.stdin)
if dump.get("modules"):
    # Recipes in `mod` submodules resolve dependencies in their own namespace;
    # this scan does not model that, so it refuses rather than skip them.
    print("  [FAILED] the Justfile declares modules (%s); extend this scan to "
          "cover them" % ", ".join(sorted(dump["modules"])))
    sys.exit(1)
recipes = dump["recipes"]

def body_text(recipe):
    # A body line is a list of fragments: literal text, or an interpolation
    # (`{{rq}}`), which is rendered back as `{{...}}` for the pattern.
    out = []
    for line in recipe["body"]:
        for frag in line:
            out.append(frag if isinstance(frag, str) else "{{...}}")
        out.append("\n")
    return "".join(out)

def closure(name):
    # Every recipe `name` depends on, transitively.
    seen, stack = set(), [name]
    while stack:
        for dep in recipes[stack.pop()]["dependencies"]:
            if dep["recipe"] not in seen:
                seen.add(dep["recipe"])
                stack.append(dep["recipe"])
    return seen

checks = failures = 0
def ok(msg):
    global checks
    checks += 1
    print("  [OK]     " + msg)
def bad(msg):
    global checks, failures
    checks += 1
    failures += 1
    print("  [FAILED] " + msg)

readers = sorted(n for n, r in recipes.items()
                 if n != install and (reads_browser.search(body_text(r))
                                      or playwright_scripts(body_text(r))))
scripts = sorted({rel for n in readers
                  for rel in playwright_scripts(body_text(recipes[n]))})

missing = [n for n in required if n not in readers]
if missing:
    bad("control: the scan did not find %s among the recipes that run "
        "something from tests/browser (found: %s)"
        % (", ".join(missing), ", ".join(readers) or "none"))
else:
    ok("control: the scan found %d recipe(s) that run something from "
       "tests/browser: %s" % (len(readers), ", ".join(readers)))

if install not in recipes:
    bad("there is no `%s` recipe to install tests/browser/node_modules" % install)
elif "npm ci" not in body_text(recipes[install]):
    bad("`%s` does not install from the lock file (`npm ci`)" % install)
else:
    ok("`%s` installs tests/browser/node_modules with `npm ci`" % install)

uncovered = [n for n in readers if install not in closure(n)]
for n in readers:
    if n in uncovered:
        bad("`%s` runs something from tests/browser but does not depend on "
            "`%s`" % (n, install))
    else:
        ok("`%s` depends on `%s`" % (n, install))

if not scripts:
    bad("control: no recipe runs a script under tools/ that loads Playwright "
        "(tools/editor-screenshot.mjs was expected)")
for rel in scripts:
    hits = [m.group(0) for m in bare_load.finditer(source(rel))]
    if hits:
        bad("`%s` loads Playwright by its bare name (%s), which resolves from "
            "tools/ upward, not from tests/browser/node_modules; load it "
            "through %s" % (rel, ", ".join(sorted(set(hits))), loader))
    elif loader.split("/")[-1] not in source(rel):
        bad("`%s` names Playwright but does not load it through %s"
            % (rel, loader))
    else:
        ok("`%s` loads Playwright through %s" % (rel, loader))

# The loader, run for real in a scratch tree.
def stand_in(base, which):
    pkg = os.path.join(base, "node_modules", "@playwright", "test")
    os.makedirs(pkg)
    with open(os.path.join(pkg, "package.json"), "w") as f:
        json.dump({"name": "@playwright/test", "main": "index.js"}, f)
    with open(os.path.join(pkg, "index.js"), "w") as f:
        f.write("module.exports = { chromium: %s };\n" % json.dumps(which))

def run_loader(tree):
    probe = ("import { loadPlaywright } from %s;"
             "process.stdout.write(String(loadPlaywright().chromium));"
             % json.dumps(os.path.join(tree, loader)))
    return subprocess.run(["node", "--input-type=module", "-e", probe],
                          capture_output=True, text=True, timeout=60)

if source(loader) is None:
    bad("there is no %s to load Playwright from tests/browser/node_modules"
        % loader)
else:
    for case in ("installed", "root-only"):
        tree = os.path.join(scratch, case)
        os.makedirs(os.path.join(tree, "tools"))
        os.makedirs(os.path.join(tree, "tests", "browser"))
        shutil.copy(os.path.join(root, loader), os.path.join(tree, loader))
        shutil.copy(os.path.join(root, "tests/browser/package.json"),
                    os.path.join(tree, "tests/browser/package.json"))
        stand_in(tree, "root")
        if case == "installed":
            stand_in(os.path.join(tree, "tests", "browser"), "tests/browser")
        r = run_loader(tree)
        if case == "installed":
            if r.returncode == 0 and r.stdout == "tests/browser":
                ok("%s loads @playwright/test from tests/browser/node_modules"
                   % loader)
            else:
                bad("%s did not load @playwright/test from "
                    "tests/browser/node_modules (exit %d, loaded %r): %s"
                    % (loader, r.returncode, r.stdout, r.stderr.strip()[-300:]))
        elif r.returncode != 0 and "just browser-deps" in r.stderr:
            ok("%s refuses a root node_modules when tests/browser has none, "
               "and names `just browser-deps`" % loader)
        else:
            bad("%s with no tests/browser/node_modules: exit %d, loaded %r, "
                "expected a failure naming `just browser-deps`: %s"
                % (loader, r.returncode, r.stdout, r.stderr.strip()[-300:]))

print()
if failures:
    print("RESULT: FAILED (%d of %d checks); uncovered recipes: %s"
          % (failures, checks, ", ".join(uncovered) or "none"))
    sys.exit(1)
print("RESULT: OK (%d checks)" % checks)
' "${install_recipe}" "${repo_root}" "${scratch}"
