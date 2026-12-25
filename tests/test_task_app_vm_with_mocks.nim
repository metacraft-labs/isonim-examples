## The task app's ViewModel over injected services: what it asks the
## services, when, and what reaches the screen — including the answers it
## must not show.
##
## MOCK POLICY (workspace rule: every mock justified in the header). One
## recording mock of `TaskServices`, `ScriptedTasks`: every call is
## recorded, and its answer is a real future (`Deferred`) that the test
## settles by hand, in the order the case needs. The cases are about
## ordering — an answer that arrives after a newer read, a write answered
## while the list is being read again, an answer after dispose — which a
## store behind a network cannot be made to produce on cue. The ViewModel,
## its async value, signals, effects and owner are the real ones; the real
## service and the stand-in are covered by `test_task_app_async_vm`,
## `test_vm_round_trip` and `test_task_app_editor_states`.
##
## Every case runs on a `FakeAsyncContext`, so nothing waits on a real
## clock; the clock never moves here, because every answer arrives when
## the test settles it.

import std/[options, unittest]

import nim_everywhere
import nim_everywhere/async_compat

import isonim/core/owner
import isonim/services/deferred
import task_app/core/vm

type
  ScriptedTasks = ref object
    calls: seq[string]                 ## "load", "save <name> <id> <done>", ...
    loads: seq[Deferred[seq[Task]]]
    saves: seq[Deferred[Task]]
    deletes: seq[Deferred[bool]]
    clears: seq[Deferred[int]]
    raiseOnSave: bool

proc services(m: ScriptedTasks): TaskServices =
  TaskServices(
    loadTasks: proc(): PlatformFuture[seq[Task]] =
      m.calls.add "load"
      let d = newDeferred[seq[Task]]()
      m.loads.add d
      d.future,
    saveTask: proc(task: Task): PlatformFuture[Task] =
      if m.raiseOnSave:
        raise newException(IOError, "the connection is closed")
      m.calls.add "save " & task.name & " " & $task.id & " " & $task.completed
      let d = newDeferred[Task]()
      m.saves.add d
      d.future,
    deleteTask: proc(id: int): PlatformFuture[bool] =
      m.calls.add "delete " & $id
      let d = newDeferred[bool]()
      m.deletes.add d
      d.future,
    clearCompleted: proc(): PlatformFuture[int] =
      m.calls.add "clear"
      let d = newDeferred[int]()
      m.clears.add d
      d.future)

proc turn() =
  ## Run the event loop's turn that delivers settled futures' callbacks.
  drainPlatformCallbacks()

let one = @[Task(id: 1, name: "one", completed: false)]
let two = one & @[Task(id: 2, name: "two", completed: false)]

suite "TaskAppVM over injected services":
  var ctx: FakeAsyncContext
  setup:
    ctx = newFakeAsyncContext()
    ctx.install()
  teardown:
    ctx.uninstall()

  test "the ViewModel reaches the store only through its services":
    let m = ScriptedTasks()
    let vm = newTaskAppVM(m.services)
    check m.calls == @["load"]
    m.loads[0].resolve(one); turn()
    check vm.tasks.val == one

    vm.setInputText("  two ")
    vm.addTask("  two ")
    check m.calls == @["load", "save two 0 false"]
    m.saves[0].resolve(Task(id: 2, name: "two")); turn()
    # The saved write reads the list again.
    check m.calls[^1] == "load"
    check vm.inputText.val == ""
    m.loads[1].resolve(two); turn()
    check vm.tasks.val == two

    vm.toggleTask(2)
    check m.calls[^1] == "save two 2 true"
    vm.removeTask(1)
    check m.calls[^1] == "delete 1"
    vm.clearCompleted()
    check m.calls[^1] == "clear"
    check vm.pendingOps.val == 3
    vm.dispose()

  test "submitDraft adds the trimmed draft and clears it only once saved":
    let m = ScriptedTasks()
    let vm = newTaskAppVM(m.services)
    m.loads[0].resolve(one); turn()
    # A whitespace-only draft sends nothing and stays as typed.
    vm.setInputText(" \t  ")
    vm.submitDraft()
    check m.calls == @["load"]
    check vm.inputText.val == " \t  "
    # A failed save keeps the draft, so the user can submit it again.
    vm.setInputText("  two ")
    vm.submitDraft()
    check m.calls[^1] == "save two 0 false"
    check vm.inputText.val == "  two "
    m.saves[0].reject("disk full"); turn()
    check vm.lastError.val == some("disk full")
    check vm.inputText.val == "  two "
    vm.submitDraft()
    check m.calls[^1] == "save two 0 false"
    check vm.inputText.val == "  two "
    m.saves[1].resolve(Task(id: 2, name: "two")); turn()
    check vm.inputText.val == ""
    check vm.lastError.val == none(string)
    vm.dispose()

  test "a View reading the visible list re-runs only when that list changes":
    let m = ScriptedTasks()
    let vm = newTaskAppVM(m.services)
    let done = @[Task(id: 1, name: "one", completed: true)]
    m.loads[0].resolve(done); turn()
    vm.setFilter(fmCompleted)
    var runs = 0
    var shown: seq[Task]
    var disposeProbe: proc()
    createRoot proc(dispose: proc()) =
      disposeProbe = dispose
      createRenderEffect proc() =
        shown = vm.visibleTasks
        inc runs
    check runs == 1
    check shown == done
    # A new active task changes the list but not what the filter shows.
    vm.refreshTasks()
    m.loads[1].resolve(done & @[Task(id: 2, name: "two")]); turn()
    check vm.totalCount == 2
    check runs == 1
    # Completing it changes what the filter shows: one re-run.
    vm.refreshTasks()
    let both = @[Task(id: 1, name: "one", completed: true),
                 Task(id: 2, name: "two", completed: true)]
    m.loads[2].resolve(both); turn()
    check runs == 2
    check shown == both
    disposeProbe()
    vm.dispose()

  test "the summary line follows the list, not the filter":
    let m = ScriptedTasks()
    let vm = newTaskAppVM(m.services)
    check vm.summary.val == "0 of 0 remaining"
    m.loads[0].resolve(two); turn()
    check vm.summary.val == "2 of 2 remaining"
    check vm.activeCount == 2
    check vm.completedCount == 0
    var runs = 0
    var disposeProbe: proc()
    createRoot proc(dispose: proc()) =
      disposeProbe = dispose
      createRenderEffect proc() =
        discard vm.summary.val
        inc runs
    for f in [fmActive, fmCompleted, fmAll]:
      vm.setFilter(f)
      check vm.summary.val == "2 of 2 remaining"
    check runs == 1
    vm.toggleTask(1)
    m.saves[0].resolve(Task(id: 1, name: "one", completed: true)); turn()
    m.loads[1].resolve(@[Task(id: 1, name: "one", completed: true),
                         Task(id: 2, name: "two")]); turn()
    check vm.summary.val == "1 of 2 remaining"
    check vm.activeCount == 1
    check vm.completedCount == 1
    check runs == 2
    disposeProbe()
    vm.dispose()

  test "a read replaced by a newer one never shows its late answer":
    let m = ScriptedTasks()
    let vm = newTaskAppVM(m.services)
    vm.refreshTasks()
    check m.loads.len == 2
    # The newer read answers first, the replaced one after it.
    m.loads[1].resolve(two); turn()
    check vm.tasks.val == two
    check vm.listState.val == TaskListState.ready
    m.loads[0].resolve(one); turn()
    check vm.tasks.val == two
    check vm.listState.val == TaskListState.ready
    check not vm.loading
    vm.dispose()

  test "loading follows the read in flight while the list stays shown":
    let m = ScriptedTasks()
    let vm = newTaskAppVM(m.services)
    check vm.loading
    check vm.listState.val == TaskListState.loading
    m.loads[0].resolve(one); turn()
    check not vm.loading
    vm.addTask("two")
    m.saves[0].resolve(Task(id: 2, name: "two")); turn()
    # Saved: the list is read again, quietly.
    check vm.pendingOps.val == 0
    check vm.loading
    check vm.listState.val == TaskListState.refreshing
    check vm.tasks.val == one
    m.loads[1].resolve(two); turn()
    check not vm.loading
    check vm.listState.val == TaskListState.ready
    check vm.tasks.val == two
    vm.dispose()

  test "a settled write changes the screen in one frame":
    let m = ScriptedTasks()
    let vm = newTaskAppVM(m.services)
    m.loads[0].resolve(one); turn()
    vm.addTask("doomed")
    m.saves[0].reject("disk full"); turn()
    check vm.lastError.val == some("disk full")
    var seen: seq[(int, bool, string)]
    createRoot proc(dispose: proc()) =
      createRenderEffect proc() =
        seen.add (vm.pendingOps.val, vm.lastError.val.isSome, vm.inputText.val)
    vm.setInputText("again")
    vm.addTask("again")
    m.saves[1].resolve(Task(id: 2, name: "again")); turn()
    # One frame per change: typing, the write starting, the write settled.
    check seen == @[(0, true, ""), (0, true, "again"), (1, true, "again"),
                    (0, false, "")]
    vm.dispose()

  test "after dispose no answer changes the ViewModel":
    let m = ScriptedTasks()
    let vm = newTaskAppVM(m.services)
    m.loads[0].resolve(one); turn()
    vm.setInputText("late")
    vm.addTask("late")
    vm.refreshTasks()
    vm.dispose()
    m.saves[0].resolve(Task(id: 2, name: "late")); turn()
    m.loads[1].resolve(two); turn()
    check vm.inputText.val == "late"
    check vm.lastError.val.isNone
    check vm.tasks.val == one
    # The saved write did not read the list again.
    check m.loads.len == 2

  test "a service that raises fails the write, not the screen":
    let m = ScriptedTasks(raiseOnSave: true)
    let vm = newTaskAppVM(m.services)
    m.loads[0].resolve(one); turn()
    vm.addTask("x")
    check vm.pendingOps.val == 0
    check vm.lastError.val == some("the connection is closed")
    check vm.tasks.val == one
    check vm.listState.val == TaskListState.ready
    vm.dispose()

  test "a failed read shows failed; reading again recovers":
    let m = ScriptedTasks()
    let vm = newTaskAppVM(m.services)
    m.loads[0].reject("offline"); turn()
    check vm.listState.val == TaskListState.failed
    check vm.tasks.error == "offline"
    check not vm.loading
    vm.refreshTasks()
    check vm.loading
    m.loads[1].resolve(one); turn()
    check vm.listState.val == TaskListState.ready
    check vm.tasks.val == one
    vm.dispose()
