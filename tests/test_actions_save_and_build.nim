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
## MOCK POLICY (workspace rule: every mock justified in the header). One
## stand-in document service, `StandInDocuments`: its save and build answer
## with real futures (`Deferred`) settled by timers on the nim-everywhere
## clock, driven by `FakeAsyncContext`, after fixed latencies, and its save
## fails on cue. It records every save and build it received and how many
## ran at once, which a real service would not report and which are the
## assertions ("the newest text was saved", "never a build during a save").
## The ViewModel, the action module, its lane, signals, effects and owners
## are the real ones.

import std/[strutils, unittest]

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

proc step(ctx: FakeAsyncContext; ms: int) =
  ## Advance one millisecond at a time, delivering future callbacks too.
  for _ in 0 ..< ms:
    ctx.advance(1)
    ctx.runPending()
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

suite "actions: a save that coalesces and a build that refuses":
  test "typing saves the running text and then only the newest":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let docs = StandInDocuments(saveMs: 20, buildMs: 30)
    let vm = newEditorVM(docs.services)
    defer: vm.dispose()
    let answers = new seq[string]
    vm.edit("H").record(answers)
    check vm.saving
    ctx.step(5)
    vm.edit("He").record(answers)
    vm.edit("Hel").record(answers)
    ctx.step(5)
    vm.edit("Hello").record(answers)
    ctx.step(60)
    # The running save finished; one save of the newest text followed.
    check docs.saves == @["H", "Hello"]
    # Every edit was answered by the save that carried it.
    check answers[] == @["answered 1", "answered 2", "answered 2",
                         "answered 2"]
    check vm.status.val == "saved r2"
    check not vm.saving
    check docs.maxRunning == 1

  test "build is refused while a save runs, and runs once the lane is free":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let docs = StandInDocuments(saveMs: 20, buildMs: 30)
    let vm = newEditorVM(docs.services)
    defer: vm.dispose()
    var frames: seq[string]
    var stopView: proc()
    createRoot proc(d: proc()) =
      stopView = d
      createEffect proc() =
        frames.add "saving=" & $vm.saving & " canBuild=" & $vm.canBuild &
          " status=" & vm.status.val
    defer: stopView()
    let builds = new seq[string]
    discard vm.edit("draft")
    vm.pressBuild().record(builds)
    check vm.status.val == "wait: a save or a build is running"
    check docs.builds.len == 0
    ctx.step(25)
    check builds[] == @["refused"]
    check vm.status.val == "saved r1"
    check vm.canBuild
    # Now the build runs. An edit made while it runs waits for it, and a
    # second press is refused.
    vm.pressBuild().record(builds)
    check not vm.canBuild
    ctx.step(5)
    discard vm.edit("draft, edited")
    vm.pressBuild().record(builds)
    check docs.saves == @["draft"]          # the edit waits for the build
    ctx.step(60)
    check docs.builds == @["app@r1"]        # built from the saved document
    check docs.saves == @["draft", "draft, edited"]
    # The second press was refused at once, before the build answered.
    check builds[] == @["refused", "refused", "answered app built from r1"]
    check vm.status.val == "saved r2"
    check docs.maxRunning == 1
    # The View never saw "can build" while a write was running or waiting,
    # and the status changed in the frame where the state did.
    for f in frames:
      if "saving=true" in f: check "canBuild=false" in f
    check frames[^1] == "saving=false canBuild=true status=saved r2"

  test "a failed save leaves the next one and the build usable":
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
    ctx.step(50)
    check answers[] == @["failed the disk is full", "answered 1"]
    check vm.status.val == "saved r1"
    let builds = new seq[string]
    vm.pressBuild().record(builds)
    ctx.step(40)
    check builds[] == @["answered app built from r1"]

  test "closing the editor drops the waiting save and silences the hooks":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let docs = StandInDocuments(saveMs: 20, buildMs: 30)
    let vm = newEditorVM(docs.services)
    let answers = new seq[string]
    vm.edit("one").record(answers)
    vm.edit("two").record(answers)
    ctx.step(5)
    vm.dispose()
    ctx.step(40)
    # The running save reached the service and reports its outcome to its
    # caller; the waiting one never ran; the status line was not written.
    check docs.saves == @["one"]
    check answers[] == @["interrupted", "answered 1"]
    check vm.status.val == ""
