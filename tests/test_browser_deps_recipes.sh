#!/usr/bin/env bash
#
# test_browser_deps_recipes.sh — every recipe that runs something from
# `tests/browser` depends, directly or through other recipes, on the recipe
# that installs `tests/browser/node_modules` (`browser-deps`).
#
# WHY IT EXISTS. The Playwright recipes `cd tests/browser` and run
# `npx playwright`, which needs `@playwright/test` from
# `tests/browser/node_modules`. Nothing else in the build installs that
# directory (it is not committed; `tests/browser/package-lock.json` is), so a
# recipe that reads it without depending on `browser-deps` works only in a
# checkout where someone ran `npm ci` by hand, and fails in a fresh one.
#
# HOW. The recipe graph comes from just itself (`just --dump --dump-format
# json`), not from patterns over the Justfile text: the recipe names, their
# bodies and their dependencies are what just parsed, including the recipes
# `runquota.just` contributes through `import`. A recipe "runs something from
# `tests/browser`" when its body names `tests/browser` or `playwright`. The
# install recipe itself is exempt; every other such recipe must reach it
# through its dependencies, transitively.
#
# CONTROL. The scan must find at least the four `test-browser-*` recipes. An
# empty or short scan (a renamed directory, a changed dump format) fails
# instead of passing with nothing checked.
#
# NO MOCKS: the real `just`, the real Justfile.
#
# Run: bash tests/test_browser_deps_recipes.sh
#
# Exit codes:
#   0  every check passed
#   1  a check failed; each uncovered recipe is named
#   3  not run: no `just` or no `python3` on PATH (the reason is printed)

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

# `--dump` parses the Justfile and its imports without evaluating any
# backtick, so this runs no recipe and no probe.
if ! dump="$(cd "${repo_root}" && just --dump --dump-format json)"; then
  echo "FAILED: \`just --dump --dump-format json\` did not parse the Justfile" >&2
  exit 1
fi

printf '%s' "${dump}" | python3 -I -c '
import json, re, sys

install = sys.argv[1]
# The four recipes the control requires the scan to find.
required = ["test-browser-conversation", "test-browser-task",
            "test-browser-settings", "test-browser-chrome"]
# A body that names the directory or the tool reads tests/browser/node_modules.
reads_browser = re.compile(r"tests/browser|\bplaywright\b")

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
                 if n != install and reads_browser.search(body_text(r)))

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

print()
if failures:
    print("RESULT: FAILED (%d of %d checks); uncovered recipes: %s"
          % (failures, checks, ", ".join(uncovered) or "none"))
    sys.exit(1)
print("RESULT: OK (%d checks)" % checks)
' "${install_recipe}"
