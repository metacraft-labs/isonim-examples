## The demo apps use no removed or deprecated reactive API, and their
## ViewModels keep no hand-written async state that IsoNim's async values
## replace.
##
## WHAT IS GONE. IsoNim replaces its resource, suspense and transition APIs
## (`isonim/core/resource`, `isonim/core/suspense`, `isonim/core/transition`,
## `isonim/server/data_loading`) with `createAsync` / `createAsyncStream`,
## the `AsyncValue` they return and the loading boundary. The suspense
## context and the transition procs were removed too: they kept a count that
## no boundary read, and a transition's pending state was never visible.
## An async value's `loading`, `pending`, `inFlight` and `done` say what a
## hand-kept pending flag said, and an answer to a replaced question is
## dropped by the async value itself, so no ViewModel counts generations to
## recognise a stale one. The streaming renderer's hand-filled slot
## (`ssrSuspense`, `resolveBoundary`, `renderToStringAsync` and the exported
## `SuspenseBoundary`) was removed from `isonim/ssr/streaming`: content sent
## after the shell is a loading boundary, `streamLoading`. This
## repository's own in-memory store `fake_db` was replaced by each app's
## real service over a store.
##
## WHAT THIS CHECKS, over every `*.nim`, `*.nims`, `*.ts` and `*.mjs` file
## of the app, service, editor and tool directories and of `tests/`
## (build outputs and `node_modules` left out):
##   A. no file names a removed or deprecated identifier, or imports a
##      removed module. Comments count: a mention is a mention.
##   B. no ViewModel module (a file that declares `ref object of ViewModel`,
##      and every `*/core/vm.nim`) and no shared service a ViewModel uses
##      (`services/*.nim`) keeps, in its code:
##      - a generation counter: a field, signal or variable named
##        `*generation`, `*gen`, `*epoch`, `*requestId`, `*seqNo`, `*token`
##        or `*stale`, or an increment of one;
##      - a hand-written pending state: a `Signal[int]` / `Signal[bool]` or
##        a `createSignal` named for loading, pending, busy, in-flight or
##        refreshing, or a count of them kept by hand (`x.val = x.value + 1`,
##        `inc x`);
##      - the old hand-written operation helpers `beginOp`, `endOpOk`,
##        `endOpFail` and `onCompleteVoid`.
##
## Markdown is not scanned: prose such as "async values instead of
## generation counters" is about the practice, not a use. `briefs/` and
## `campaigns/` are design-review data.
##
## THE ALLOW-LIST (`Allowed`): each entry names a file, the identifier it
## covers and why. The test fails if an entry no longer matches anything,
## so a stale entry cannot later cover something new.
##
## WHY THE GATE CANNOT PASS VACUOUSLY. Before the tree is trusted, every
## removed name and every rule-B shape is planted in a line built at run
## time and must be reported; lines that only look alike (a CSS
## `transition`, a counter in a file that is not a ViewModel) must not be;
## a copy of a real ViewModel with one `createResource` added must report
## exactly that one use; and an allow-list entry removed must make its site
## reported. The scan of the tree asserts that it read the files it is
## about.
##
## NO MOCKS: the real files of this checkout, read from the filesystem. It
## does not shell out to git, so it runs in any tree that holds the sources
## (a sandboxed build, an exported tree).

import std/[os, strutils, unittest]

const RepoRoot = currentSourcePath().parentDir.parentDir
  ## `tests/<this file>` -> the checkout root.

const ThisFile = "tests/test_no_legacy_apis.nim"
  ## Names every identifier it looks for, so it is the one file not
  ## scanned.

const
  ScannedDirs = ["task_app", "settings_app", "conversation_app", "services",
                 "editor", "editor_chrome", "tests", "tools"]
  ScannedExts = [".nim", ".nims", ".ts", ".mjs"]
  SkippedDirs = ["build", "nimcache", "node_modules", "result", "test-logs",
                 "test-results"]
    ## Build and test outputs (hidden directories are skipped too).
  RemovedIdents = [
    # isonim/core/resource and isonim/server/data_loading (removed)
    "createResource", "createDeferredResource", "createServerResource",
    "DeferredResource", "ResourceState", "ResourceFetcherInfo",
    "ownedResourceStates", "rsUnresolved", "rsPending", "rsReady",
    "rsRefreshing", "rsErrored",
    # isonim/core/suspense (removed)
    "SuspenseContext", "newSuspenseContext", "registerPending",
    "resolvePending", "inSuspense",
    # isonim/core/transition (removed)
    "startTransition", "useTransition", "TransitionState",
    # isonim/ssr/streaming's hand-filled slot (removed; `streamLoading`
    # streams content after the shell)
    "ssrSuspense", "resolveBoundary", "renderToStringAsync",
    "SuspenseBoundary",
    # this repository's removed in-memory store
    "fake_db", "FakeDb"]
    ## Matched as whole words.
  RemovedModules = ["isonim/core/resource", "isonim/core/suspense",
                    "isonim/core/transition", "isonim/server/data_loading"]
  GenSuffixes = ["generation", "gen", "epoch", "requestid", "seqno", "token",
                 "stale"]
  PendingWords = ["pending", "loading", "busy", "inflight", "in_flight",
                  "refreshing"]
  OldHelpers = ["beginOp", "endOpOk", "endOpFail", "onCompleteVoid"]

type
  Finding = object
    file: string
    line: int     ## 1-based
    rule: string  ## "removed", "generation", "pending" or "helper"
    subject: string
      ## The identifier reported; the allow-list matches on it.
    text: string

  AllowEntry = tuple[file, ident, reason: string]

const Allowed: seq[AllowEntry] = @[
  ("services/tracked_writes.nim", "pendingOps",
   "the shared helper for writes that run side by side: it counts the " &
   "writes in flight from each one's outcome. IsoNim's actions run their " &
   "calls one at a time per lane and tell only whether they are busy, so " &
   "they cannot keep this count"),
  ("task_app/core/vm.nim", "pendingOps",
   "the count of writes in flight, written only by `trackWrite` " &
   "(services/tracked_writes.nim), for the same reason"),
  ("settings_app/core/vm.nim", "pendingOps",
   "the count of writes in flight, written only by `trackWrite` " &
   "(services/tracked_writes.nim), for the same reason")]

# ---------------------------------------------------------------------------
# Lexing a line
# ---------------------------------------------------------------------------

proc isWordChar(c: char): bool = c.isAlphaNumeric or c == '_'

proc findWord(hay, needle: string; start = 0): int =
  ## The index of the first occurrence of `needle` at or after `start` that
  ## is not part of a longer identifier, or -1. A `needle` that ends in a
  ## non-word character (`Resource[`) is anchored on its left only.
  var start = start
  while true:
    let at = hay.find(needle, start)
    if at < 0: return -1
    let before = if at == 0: ' ' else: hay[at - 1]
    let after = if at + needle.len >= hay.len: ' ' else: hay[at + needle.len]
    if not before.isWordChar and
        (not needle[^1].isWordChar or not after.isWordChar):
      return at
    start = at + needle.len

proc hasWord(hay, needle: string): bool = hay.findWord(needle) >= 0

proc codeOnly(line: string): string =
  ## The line with its `#` comment dropped and the contents of its string
  ## and character literals blanked, so that rule B reads code only.
  var inStr = false
  var i = 0
  while i < line.len:
    let c = line[i]
    if inStr:
      if c == '\\' and i + 1 < line.len:
        result.add "  "
        i += 2
        continue
      if c == '"':
        inStr = false
        result.add c
      else:
        result.add ' '
    elif c == '"':
      inStr = true
      result.add c
    elif c == '\'' and i + 2 < line.len and line[i + 2] == '\'':
      result.add "' '"
      i += 3
      continue
    elif c == '\'' and i + 3 < line.len and line[i + 1] == '\\' and
        line[i + 3] == '\'':
      result.add "'  '"
      i += 4
      continue
    elif c == '#':
      break
    else:
      result.add c
    i += 1

proc identifiers(code: string): seq[tuple[id: string; at: int]] =
  ## The identifier tokens of `code`, with their offsets.
  var i = 0
  while i < code.len:
    if code[i].isWordChar and (i == 0 or not code[i - 1].isWordChar):
      var j = i
      while j < code.len and code[j].isWordChar: j += 1
      if not code[i].isDigit: result.add (code[i ..< j], i)
      i = j
    else:
      i += 1

proc isGenName(id: string): bool =
  let l = id.toLowerAscii
  for s in GenSuffixes:
    if l.endsWith(s): return true

proc isPendingName(id: string): bool =
  let l = id.toLowerAscii
  for w in PendingWords:
    if w in l: return true

proc skipSpaces(s: string; at: int): int =
  result = at
  while result < s.len and s[result] == ' ': result += 1

# ---------------------------------------------------------------------------
# The rules
# ---------------------------------------------------------------------------

proc removedUse(line: string): string =
  ## Rule A: the removed or deprecated identifier or module `line` names
  ## (comments and strings included), or "".
  for id in RemovedIdents:
    if line.hasWord(id): return id
  if line.hasWord("Resource["): return "Resource["
  for m in RemovedModules:
    if m in line: return m

proc declaration(code: string; id: tuple[id: string; at: int]): string =
  ## What follows `id` when `code` declares it, or "". A declaration is a
  ## field or an object-constructor entry at the start of the line
  ## (`name*: T`, `name: value`), a parameter (`(name: T`, `; name: T`,
  ## `, name: T`), or a variable (`let name = value`, or `name = value`
  ## at the start of a line in a `let` / `var` section). A `:` after a
  ## condition (`if stale: return`) or one that ends the line declares
  ## nothing.
  let before = code[0 ..< id.at].strip
  var k = id.at + id.id.len
  if k < code.len and code[k] == '*': k += 1
  k = code.skipSpaces(k)
  if k >= code.len: return ""
  if code[k] == ':' and not (k + 1 < code.len and code[k + 1] == '='):
    if before.len == 0 or before.endsWith("(") or before.endsWith(";") or
        before.endsWith(","):
      return code[k + 1 .. ^1].strip
  elif code[k] == '=' and not (k + 1 < code.len and code[k + 1] == '='):
    if before.len == 0 or before == "let" or before == "var" or
        before.endsWith(" let") or before.endsWith(" var"):
      return code[k + 1 .. ^1].strip

proc isCountedSignalType(rest: string): bool =
  rest.startsWith("Signal[int]") or rest.startsWith("Signal[bool]") or
    rest.startsWith("createSignal")

proc incremented(code: string; ids: seq[tuple[id: string; at: int]];
                 n: int): bool =
  ## Whether the identifier `ids[n]` is counted by hand here: the operand
  ## of `inc` / `dec` (`inc vm.x`, `inc(x)`), or written from itself
  ## (`x.inc()`, `x += 1`, `x.val = x.value + 1`, `x = x + 1`).
  let id = ids[n]
  proc gap(a, b: int): string =
    ## The text between identifier `a`'s end and identifier `b`'s start.
    code[ids[a].at + ids[a].id.len ..< ids[b].at].strip
  # `inc` / `dec` whose operand is the dotted path ending at this
  # identifier (`inc vm.x`, `inc(x)`, `dec vm.state.x`).
  var k = n
  while k > 0 and gap(k - 1, k) == ".": k -= 1
  if k > 0 and ids[k - 1].id in ["inc", "dec"] and gap(k - 1, k) in ["", "("]:
    return true
  var rest = code[id.at + id.id.len .. ^1]
  for accessor in [".val", ".value"]:
    if rest.startsWith(accessor) and
        (rest.len == accessor.len or not rest[accessor.len].isWordChar):
      rest = rest[accessor.len .. ^1]
      break
  if rest.startsWith(".inc") or rest.startsWith(".dec"): return true
  rest = rest.strip(trailing = false)
  if rest.startsWith("+=") or rest.startsWith("-="): return true
  if rest.startsWith("=") and not rest.startsWith("=="):
    let rhs = rest[1 .. ^1]
    if rhs.hasWord(id.id) and ("+" in rhs or "-" in rhs): return true

proc handWrittenState(line: string): seq[tuple[rule, subject: string]] =
  ## Rule B over one line of a ViewModel module or shared service.
  let code = line.codeOnly
  let ids = code.identifiers
  for n, id in ids:
    if id.id in OldHelpers:
      result.add ("helper", id.id)
      continue
    let decl = code.declaration(id)
    if id.id.isGenName and (decl.len > 0 or code.incremented(ids, n)):
      result.add ("generation", id.id)
    elif id.id.isPendingName and
        ((decl.len > 0 and decl.isCountedSignalType) or
         code.incremented(ids, n)):
      result.add ("pending", id.id)

proc isViewModelModule(rel, content: string): bool =
  if rel.endsWith("/core/vm.nim"): return true
  for line in content.splitLines:
    if "ref object of ViewModel" in line.codeOnly: return true

proc inRuleBScope(rel, content: string): bool =
  rel.endsWith(".nim") and
    (rel.startsWith("services/") or isViewModelModule(rel, content))

proc scanFile(rel, content: string): seq[Finding] =
  ## Every finding in `content`, read as the checkout file `rel`, before
  ## the allow-list.
  let ruleB = inRuleBScope(rel, content)
  let lines = content.splitLines
  for n, line in lines:
    let use = line.removedUse
    if use.len > 0:
      result.add Finding(file: rel, line: n + 1, rule: "removed",
                         subject: use, text: line.strip)
    if ruleB:
      for (rule, subject) in line.handWrittenState:
        result.add Finding(file: rel, line: n + 1, rule: rule,
                           subject: subject, text: line.strip)

proc allowedBy(f: Finding; allowed: openArray[AllowEntry]): int =
  ## The index of the allow-list entry that covers `f`, or -1. Only rule-B
  ## findings can be allowed: a removed name has no excuse.
  if f.rule == "removed": return -1
  for i, e in allowed:
    if e.file == f.file and e.ident == f.subject: return i
  -1

proc report(findings: openArray[Finding]; allowed: openArray[AllowEntry];
            uses: var seq[int]): seq[Finding] =
  ## The findings no allow-list entry covers; `uses[i]` counts what entry
  ## `i` covered.
  uses = newSeq[int](allowed.len)
  for f in findings:
    let i = f.allowedBy(allowed)
    if i >= 0: inc uses[i]
    else: result.add f

# ---------------------------------------------------------------------------
# The checkout
# ---------------------------------------------------------------------------

proc scanned(rel: string): bool =
  if rel == ThisFile: return false
  var inDir = false
  for d in ScannedDirs:
    if rel.startsWith(d & "/"): inDir = true
  if not inDir: return false
  for e in ScannedExts:
    if rel.endsWith(e): return true

proc walk(dir, rel: string; acc: var seq[string]) =
  for kind, name in walkDir(dir, relative = true, skipSpecial = true):
    let r = if rel.len == 0: name else: rel & "/" & name
    case kind
    of pcDir:
      if not (name.startsWith(".") or name in SkippedDirs):
        walk(dir / name, r, acc)
    of pcFile:
      if r.scanned: acc.add r
    else: discard

proc checkoutFiles(): seq[string] =
  ## The files to scan: every matching file under the scanned directories.
  ## Symbolic links are not followed.
  for d in ScannedDirs:
    if dirExists(RepoRoot / d): walk(RepoRoot / d, d, result)

proc scanTree(files: openArray[string]): seq[Finding] =
  for rel in files:
    result.add scanFile(rel, readFile(RepoRoot / rel))

proc describe(f: Finding): string =
  f.file & ":" & $f.line & ": " & f.rule & " " & f.subject & ": " & f.text

# ---------------------------------------------------------------------------
# Tests
# ---------------------------------------------------------------------------

suite "the scanner reports a planted use":
  # Positive controls first: a scanner that cannot see these lines would
  # report every tree clean.
  test "every removed or deprecated identifier, in code and in a comment":
    for id in RemovedIdents:
      # Built at run time, so this file's source does not hold the lines.
      check removedUse("  let x = " & id & "(fetch)") == id
      check removedUse("  # replaced " & id & " here") == id
      check removedUse("  let x = " & id & "Like(fetch)") == ""
    check removedUse("  var r: " & "Resource" & "[int]") == "Resource["
    check removedUse("  var r: My" & "Resource" & "[int]") == ""

  test "every removed module":
    for m in RemovedModules:
      check removedUse("import " & m) == m
      check removedUse("import " & m.replace("/", "/ ")) == ""

  test "the current API is not reported":
    check removedUse("  let x = createAsync(ask, answer)") == ""
    check removedUse("  raw ctx.streamLoading(body, fallback)") == ""
    check removedUse("  .row { transition: opacity 0.2s; }") == ""
    check removedUse("  el.style.transition = \"none\"") == ""

  test "every rule-B shape in a ViewModel module":
    let vmFile = "task_app/core/vm.nim"
    let planted = [
      ("    loadGeneration: int", "generation", "loadGeneration"),
      ("    loadGen*: Signal[int]", "generation", "loadGen"),
      ("  let requestId = createSignal(0)", "generation", "requestId"),
      ("      epoch: createSignal(0),", "generation", "epoch"),
      ("    isStale*: bool", "generation", "isStale"),
      ("    seqNo: int", "generation", "seqNo"),
      ("    replyToken: int", "generation", "replyToken"),
      ("  inc vm.answerGen", "generation", "answerGen"),
      ("  inc(vm.epoch)", "generation", "epoch"),
      ("  vm.gen.val = vm.gen.value + 1", "generation", "gen"),
      ("  vm.generation.inc()", "generation", "generation"),
      ("  vm.seqNo += 1", "generation", "seqNo"),
      ("    loading*: Signal[bool]", "pending", "loading"),
      ("    busy: Signal[bool]", "pending", "busy"),
      ("    inflightCount*: Signal[int]", "pending", "inflightCount"),
      ("  let refreshing = createSignal(false)", "pending", "refreshing"),
      ("  isLoading = createSignal(false)", "pending", "isLoading"),
      ("      pendingCount: createSignal(0),", "pending", "pendingCount"),
      ("  vm.busyCount.val = vm.busyCount.value + 1", "pending", "busyCount"),
      ("  inc vm.pendingSaves", "pending", "pendingSaves"),
      ("  dec(vm.loadingCount)", "pending", "loadingCount"),
      ("  beginOp(vm)", "helper", "beginOp"),
      ("  endOpOk(vm)", "helper", "endOpOk"),
      ("  endOpFail(vm, e.msg)", "helper", "endOpFail"),
      ("  fut.onCompleteVoid(proc() = discard)", "helper", "onCompleteVoid")]
    for (line, rule, subject) in planted:
      let found = scanFile(vmFile, line)
      checkpoint line
      check found.len == 1
      if found.len == 1:
        check found[0].rule == rule
        check found[0].subject == subject
        check found[0].line == 1

  test "lines that only look alike are not reported":
    let vmFile = "task_app/core/vm.nim"
    for line in ["    count*: Signal[int]",
                 "  let n = vm.pendingOps.value",
                 "  if stale: return",
                 "  if vm.loading: return",
                 "  proc loading*(vm: TaskAppVM): bool =",
                 "  echo \"inc vm.loadGeneration\"",
                 "  # a hand-kept loadGeneration is what this avoids",
                 "  check vm.pendingOps.val == 0",
                 "  let sum = vm.activeTotal.val + 1",
                 "  vm.screen.refresh(pending = true)",
                 "      whenBusy = WhenBusy.coalesce,",
                 "    transcriptLoading*: Memo[bool]"]:
      checkpoint line
      check scanFile(vmFile, line).len == 0

  test "rule B reads only ViewModel modules and shared services":
    let lines = "  var storyGeneration = 0\n  inc storyGeneration\n" &
      "  bumpStoryGeneration(id)"
    check scanFile("editor/backends/gpui.nim", lines).len == 0
    check scanFile("task_app/web/leaves_body.nim", lines).len == 0
    check scanFile("task_app/core/vm.nim", lines).len == 2
    check scanFile("services/answers.nim", lines).len == 2
    let declared = "type\n  ScratchVM = ref object of ViewModel\n" & lines
    check scanFile("tests/test_scratch.nim", declared).len == 2
    # A removed name is reported in any scanned file.
    check scanFile("editor/backends/gpui.nim",
                   "  let r = create" & "Resource(f)").len == 1

  test "a ViewModel with one createResource added reports exactly that use":
    let source = readFile(RepoRoot / "task_app/core/vm.nim")
    let copy = getTempDir() / "isonim_examples_no_legacy_apis_vm_copy.nim"
    writeFile(copy, source & "\ndiscard create" & "Resource\n")
    defer: removeFile(copy)
    var uses: seq[int]
    let left = scanFile("task_app/core/vm.nim", readFile(copy)).report(
      Allowed, uses)
    check left.len == 1
    if left.len == 1:
      check left[0].rule == "removed"
      check left[0].subject == "create" & "Resource"
      check left[0].line == source.splitLines.len + 1
    # The unchanged copy reports nothing outside the allow-list.
    check scanFile("task_app/core/vm.nim", source).report(Allowed,
        uses).len == 0

  test "an allow-list entry removed makes its site reported":
    for i, e in Allowed:
      var fewer = Allowed
      fewer.delete(i)
      var uses: seq[int]
      let left = scanFile(e.file, readFile(RepoRoot / e.file)).report(
        fewer, uses)
      checkpoint e.file & " " & e.ident
      check left.len > 0
      for f in left:
        check f.file == e.file
        check f.subject == e.ident

suite "the checkout":
  let files = checkoutFiles()
  var vmModules, ruleBFiles: seq[string]
  for rel in files:
    let content = readFile(RepoRoot / rel)
    if rel.endsWith(".nim") and isViewModelModule(rel, content):
      vmModules.add rel
    if inRuleBScope(rel, content): ruleBFiles.add rel
  echo "  scanned ", files.len, " files, rule B over ", ruleBFiles.len,
    " of them"

  test "the gate read the right tree":
    check files.len >= 150
    for vm in ["task_app/core/vm.nim", "settings_app/core/vm.nim",
               "conversation_app/core/vm.nim", "editor_chrome/core/vm.nim"]:
      check vm in vmModules
    check "services/tracked_writes.nim" in ruleBFiles
    check "tests/helpers/async_drive.nim" in files
    check ThisFile notin files

  test "no removed or deprecated API, and no hand-written async state":
    var uses: seq[int]
    for f in scanTree(files).report(Allowed, uses):
      checkpoint f.describe
      fail()
    # A stale entry (the field renamed, moved or gone) fails, so it
    # cannot later cover something else.
    for i, e in Allowed:
      checkpoint "allow-list entry matches nothing: " & e.file & " " & e.ident
      check uses[i] > 0
