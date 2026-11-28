## A worked example of actions on a lane (`isonim/services/actions`): a
## document editor whose ViewModel saves on every edit and builds on
## request. Both writes share one lane, so they never overlap:
##
## - `save` coalesces. Typing fast asks for a save on every keystroke; the
##   save that is running finishes, and only the newest text is saved after
##   it. Every edit's caller is answered by the save that carried it.
## - `build` refuses while the lane is busy. Pressing Build while a save is
##   running (or waiting) does nothing but tell the user why, because a
##   build of the half-saved document would be wrong; pressing it again when
##   the lane is free runs it, and an edit made during the build is saved
##   after it.
##
## The ViewModel holds no in-flight flags, no waiter list and no "newest
## pending text" slot: `saving`, `canBuild` and the status line come from
## `inFlight`, `busy` and the settle hooks.
##
## This is a test of the pattern, not a feature of the examples: nothing
## else in the repository uses this ViewModel.
##
## The outcome of `call` travels through a platform future, which on JS is
## a promise whose callbacks run on a microtask a synchronous `unittest`
## case cannot wait for, so the cases are asynchronous scenarios on both
## backends (the shape of isonim's `tests/test_actions.nim`): each reports
## its own `[OK]` / `[FAILED]` line, and the process fails unless every
## scenario reported success.
##
## MOCK POLICY (workspace rule: every mock justified in the header). One
## stand-in document service, `StandInDocuments`: its save and build answer
## with real futures (`Deferred`) settled by timers on the nim-everywhere
## clock, driven by `FakeAsyncContext`, after fixed latencies, and its save
## fails on cue. It records every save and build it received and how many
## ran at once, which a real service would not report and which are the
## assertions ("the newest text was saved", "never a build during a save").
## The ViewModel, the action module, its lane, signals, effects and owners
## are the real ones.

import std/strutils

import nim_everywhere
import nim_everywhere/async_compat

import isonim/core/[signals, owner, computation]
import isonim/services/[actions, deferred]
import isonim/viewmodel

type
  DocumentServices = ref object of RootObj
    ## What the ViewModel is given: a save that answers with the revision
    ## written, and a build that answers with a report.
    save: proc(text: string): PlatformFuture[int]
    build: proc(target: string): PlatformFuture[string]

  StandInDocuments = ref object
    saveMs, buildMs: int
    failSaveOf: string        ## A text whose save fails.
    revision: int
    saves: seq[string]        ## Every text saved, in order.
    builds: seq[string]       ## Every build, with the revision it saw.
    running, maxRunning: int

  EditorVM = ref object of ViewModel
    text: Signal[string]
    status: Signal[string]
    workspace: Lane
    save: Action[string, int]
    build: Action[string, string]

proc start(s: StandInDocuments) =
  inc s.running
  s.maxRunning = max(s.maxRunning, s.running)

proc services(s: StandInDocuments): DocumentServices =
  DocumentServices(
    save: proc(text: string): PlatformFuture[int] =
      s.start()
      s.saves.add text
      let d = newDeferred[int]("save")
      let failing = text == s.failSaveOf
      discard scheduleAt(s.saveMs, proc() =
        dec s.running
        if failing: d.reject("the disk is full")
        else:
          inc s.revision
          d.resolve(s.revision))
      d.future,
    build: proc(target: string): PlatformFuture[string] =
      s.start()
      s.builds.add target & "@r" & $s.revision
      let d = newDeferred[string]("build")
      let seen = s.revision
      discard scheduleAt(s.buildMs, proc() =
        dec s.running
        d.resolve(target & " built from r" & $seen))
      d.future)

proc newEditorVM(services: DocumentServices): EditorVM =
  withViewModel proc(dispose: proc()): EditorVM =
    let vm = EditorVM(text: createSignal(""), status: createSignal(""))
    vm.workspace = newLane()
    vm.save = createAction(services.save, lane = vm.workspace,
      whenBusy = WhenBusy.coalesce,
      onSettled = proc(text: string; o: Outcome[int]) =
        case o.kind
        of OutcomeKind.answered: vm.status.val = "saved r" & $o.value
        of OutcomeKind.failed: vm.status.val = "not saved: " & o.error
        else: discard)
    vm.build = createAction(services.build, lane = vm.workspace,
      whenBusy = WhenBusy.refuse,
      onSettled = proc(target: string; o: Outcome[string]) =
        case o.kind
        of OutcomeKind.answered: vm.status.val = o.value
        of OutcomeKind.refused: vm.status.val = "wait: a save or a build is running"
        else: discard)
    vm

proc edit(vm: EditorVM; text: string): PlatformFuture[Outcome[int]] =
  ## The user typed: show the text and ask for a save of it.
  vm.text.val = text
  vm.save.call(text)

proc pressBuild(vm: EditorVM): PlatformFuture[Outcome[string]] =
  vm.build.call("app")

proc saving(vm: EditorVM): bool = vm.save.inFlight
proc canBuild(vm: EditorVM): bool = not vm.workspace.busy

type Scenario = ref object
  name: string
  failures: seq[string]

proc expect(s: Scenario; ok: bool; what: string) =
  if not ok: s.failures.add what

proc report(s: Scenario): bool =
  if s.failures.len == 0:
    echo "  [OK] ", s.name
  else:
    echo "  [FAILED] ", s.name
    for f in s.failures: echo "    Check failed: ", f
  s.failures.len == 0

when defined(js):
  proc microtaskTurn(): Future[void] =
    ## A promise that is already resolved: awaiting it lets the promise
    ## callbacks queued before it run first.
    newPromise(proc(resolve: proc()) = resolve())

proc step(ctx: FakeAsyncContext; ms: int) {.async.} =
  ## Advance one millisecond at a time, delivering future callbacks too: on
  ## C they run at the next drain, on JS after the awaited microtask turns.
  for _ in 0 ..< ms:
    ctx.advance(1)
    ctx.runPending()
    drainPlatformCallbacks()
    when defined(js):
      for _ in 0 ..< 3:
        await microtaskTurn()
      drainPlatformCallbacks()
    ctx.runPending()

proc describe[T](o: Outcome[T]): string =
  case o.kind
  of OutcomeKind.answered: "answered " & $o.value
  of OutcomeKind.failed: "failed " & o.error
  of OutcomeKind.interrupted: "interrupted"
  of OutcomeKind.refused: "refused"

proc record[T](f: PlatformFuture[Outcome[T]]; into: ref seq[string]) =
  f.onComplete(
    proc(o: Outcome[T]) = into[].add(o.describe),
    proc(m: string) = into[].add("the future failed: " & m))

proc typingSavesTheRunningTextThenTheNewest(s: Scenario) {.async.} =
  let ctx = newFakeAsyncContext()
  ctx.install()
  defer: ctx.uninstall()
  let docs = StandInDocuments(saveMs: 20, buildMs: 30)
  let vm = newEditorVM(docs.services)
  defer: vm.dispose()
  let answers = new seq[string]
  vm.edit("H").record(answers)
  s.expect(vm.saving, "saving after the first edit")
  await ctx.step(5)
  vm.edit("He").record(answers)
  vm.edit("Hel").record(answers)
  await ctx.step(5)
  vm.edit("Hello").record(answers)
  await ctx.step(60)
  # The running save finished; one save of the newest text followed.
  s.expect(docs.saves == @["H", "Hello"], "saves: " & $docs.saves)
  # Every edit was answered by the save that carried it.
  s.expect(answers[] == @["answered 1", "answered 2", "answered 2",
                          "answered 2"], "answers: " & $answers[])
  s.expect(vm.status.val == "saved r2", "status: " & vm.status.val)
  s.expect(not vm.saving, "not saving at the end")
  s.expect(docs.maxRunning == 1, "maxRunning: " & $docs.maxRunning)

proc buildRefusedWhileASaveRuns(s: Scenario) {.async.} =
  let ctx = newFakeAsyncContext()
  ctx.install()
  defer: ctx.uninstall()
  let docs = StandInDocuments(saveMs: 20, buildMs: 30)
  let vm = newEditorVM(docs.services)
  defer: vm.dispose()
  let frames = new seq[string]
  var stopView: proc()
  createRoot proc(d: proc()) =
    stopView = d
    createEffect proc() =
      frames[].add "saving=" & $vm.saving & " canBuild=" & $vm.canBuild &
        " status=" & vm.status.val
  defer: stopView()
  let builds = new seq[string]
  discard vm.edit("draft")
  vm.pressBuild().record(builds)
  s.expect(vm.status.val == "wait: a save or a build is running",
           "status after the refused press: " & vm.status.val)
  s.expect(docs.builds.len == 0, "no build ran: " & $docs.builds)
  await ctx.step(25)
  s.expect(builds[] == @["refused"], "builds: " & $builds[])
  s.expect(vm.status.val == "saved r1", "status: " & vm.status.val)
  s.expect(vm.canBuild, "can build once the save settled")
  # Now the build runs. An edit made while it runs waits for it, and a
  # second press is refused.
  vm.pressBuild().record(builds)
  s.expect(not vm.canBuild, "cannot build while the build runs")
  await ctx.step(5)
  discard vm.edit("draft, edited")
  vm.pressBuild().record(builds)
  # The edit waits for the build.
  s.expect(docs.saves == @["draft"], "saves during the build: " & $docs.saves)
  await ctx.step(60)
  # Built from the saved document.
  s.expect(docs.builds == @["app@r1"], "builds run: " & $docs.builds)
  s.expect(docs.saves == @["draft", "draft, edited"], "saves: " & $docs.saves)
  # The second press was refused at once, before the build answered.
  s.expect(builds[] == @["refused", "refused", "answered app built from r1"],
           "builds: " & $builds[])
  s.expect(vm.status.val == "saved r2", "status: " & vm.status.val)
  s.expect(docs.maxRunning == 1, "maxRunning: " & $docs.maxRunning)
  # The View never saw "can build" while a write was running or waiting,
  # and the status changed in the frame where the state did.
  for f in frames[]:
    if "saving=true" in f:
      s.expect("canBuild=false" in f, "a frame showed can build: " & f)
  s.expect(frames[].len > 0 and
           frames[][^1] == "saving=false canBuild=true status=saved r2",
           "last frame: " & $frames[])

proc failedSaveLeavesTheNextUsable(s: Scenario) {.async.} =
  let ctx = newFakeAsyncContext()
  ctx.install()
  defer: ctx.uninstall()
  let docs = StandInDocuments(saveMs: 20, buildMs: 30,
                              failSaveOf: "bad")
  let vm = newEditorVM(docs.services)
  defer: vm.dispose()
  let answers = new seq[string]
  vm.edit("bad").record(answers)
  vm.edit("good").record(answers)
  await ctx.step(50)
  s.expect(answers[] == @["failed the disk is full", "answered 1"],
           "answers: " & $answers[])
  s.expect(vm.status.val == "saved r1", "status: " & vm.status.val)
  let builds = new seq[string]
  vm.pressBuild().record(builds)
  await ctx.step(40)
  s.expect(builds[] == @["answered app built from r1"], "builds: " & $builds[])

proc closingDropsTheWaitingSave(s: Scenario) {.async.} =
  let ctx = newFakeAsyncContext()
  ctx.install()
  defer: ctx.uninstall()
  let docs = StandInDocuments(saveMs: 20, buildMs: 30)
  let vm = newEditorVM(docs.services)
  let answers = new seq[string]
  vm.edit("one").record(answers)
  vm.edit("two").record(answers)
  await ctx.step(5)
  vm.dispose()
  await ctx.step(40)
  # The running save reached the service and reports its outcome to its
  # caller; the waiting one never ran; the status line was not written.
  s.expect(docs.saves == @["one"], "saves: " & $docs.saves)
  s.expect(answers[] == @["interrupted", "answered 1"],
           "answers: " & $answers[])
  s.expect(vm.status.val == "", "status: " & vm.status.val)

when defined(js):
  # Failing until `main` reaches its end: a scenario that never finishes
  # (a promise that never settles) must not pass.
  {.emit: "process.exitCode = 1;".}

proc main() {.async.} =
  var ok = true
  proc run(name: string; body: proc(s: Scenario): Future[void]) {.async.} =
    let s = Scenario(name: name)
    await body(s)
    if not s.report(): ok = false
  echo "[Suite] actions: a save that coalesces and a build that refuses"
  await run("typing saves the running text and then only the newest",
    proc(s: Scenario): Future[void] = typingSavesTheRunningTextThenTheNewest(s))
  await run("build is refused while a save runs, and runs once the lane is free",
    proc(s: Scenario): Future[void] = buildRefusedWhileASaveRuns(s))
  await run("a failed save leaves the next one and the build usable",
    proc(s: Scenario): Future[void] = failedSaveLeavesTheNextUsable(s))
  await run("closing the editor drops the waiting save and silences the hooks",
    proc(s: Scenario): Future[void] = closingDropsTheWaitingSave(s))
  when defined(js):
    if ok:
      {.emit: "process.exitCode = 0;".}
  else:
    if not ok: quit(1)

when defined(js):
  discard main()
else:
  waitFor main()
