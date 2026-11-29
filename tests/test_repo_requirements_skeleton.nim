## EX-M0 smoke test - asserts the repo-requirements scaffold is in place.
##
## This is the only test in the repo until EX-M1 brings real demo
## content. It verifies that every artefact listed in the EX-M0
## deliverables exists at the expected path, and that the AGENTS.md
## file documents the layered-demo forward pointer (Layer 3 + Layer 2
## shared, Layer 1 + Layer 4 per-platform).

import std/[os, strutils, unittest]

const repoRoot = currentSourcePath().parentDir().parentDir()

proc repoPath(rel: string): string =
  repoRoot / rel

suite "repo-requirements skeleton":
  test "flake.nix exists at repo root":
    check fileExists(repoPath("flake.nix"))

  test "Justfile exists at repo root":
    check fileExists(repoPath("Justfile"))

  test "AGENTS.md exists at repo root":
    check fileExists(repoPath("AGENTS.md"))

  test "CLAUDE.md is absent (per repo-requirements §7)":
    # Claude Code reads AGENTS.md itself and a CLAUDE.md shadows it.
    # `symlinkExists` also catches a dangling symlink.
    let p = repoPath("CLAUDE.md")
    check not fileExists(p)
    check not symlinkExists(p)

  test "README.md is a symlink to AGENTS.md (matches isonim-tui-serve)":
    let p = repoPath("README.md")
    check fileExists(p)
    check symlinkExists(p)

  test ".envrc exists at repo root":
    check fileExists(repoPath(".envrc"))

  test ".envrc invokes the flake":
    let envrc = readFile(repoPath(".envrc"))
    check envrc.contains("use flake")

  test "LICENSE exists at repo root":
    check fileExists(repoPath("LICENSE"))

  test "LICENSE is the MIT Metacraft Labs wording":
    let lic = readFile(repoPath("LICENSE"))
    check lic.contains("MIT License")
    check lic.contains("Metacraft Labs")

  test ".gitignore exists at repo root":
    check fileExists(repoPath(".gitignore"))

  test ".github/workflows/ci.yml exists":
    check fileExists(repoPath(".github/workflows/ci.yml"))

  test "isonim_examples.nimble exists at repo root":
    check fileExists(repoPath("isonim_examples.nimble"))

  test "AGENTS.md explains the layered demos and links no private spec":
    let agents = readFile(repoPath("AGENTS.md"))
    # Must explain the four-layer split every demo follows.
    check agents.contains("Layer 3")
    check agents.contains("Layer 2")
    check agents.contains("Layer 1")
    check agents.contains("Layer 4")
    check agents.contains("ViewModel")
    check agents.contains("core/")
    # A public repository explains its architecture in place. Every
    # relative link resolves inside this checkout, so none points into a
    # sibling repository that a reader outside the organisation may not
    # be able to open; web links are left to review.
    var links = 0
    var at = agents.find("](")
    while at >= 0:
      let close = agents.find(')', at + 2)
      check close > at
      if close < 0: break
      let target = agents[at + 2 ..< close].split('#')[0]
      inc links
      checkpoint "link target: " & target
      if not (target.startsWith("https://") or target.startsWith("http://") or
          target.len == 0):
        check not target.startsWith("/")
        check not target.startsWith("~")
        check not isAbsolute(target)
        check not normalizedPath(target).startsWith("..")
        check fileExists(repoPath(target)) or dirExists(repoPath(target))
      at = agents.find("](", close)
    check links > 0
    # Nor does the text name a file in a specification or planning
    # repository, linked or not (`<name>-specs/...`, `<name>-pm/...`).
    for suffix in ["-specs/", "-pm/"]:
      checkpoint suffix
      check not agents.contains(suffix)
