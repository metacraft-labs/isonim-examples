## helpers/async_drive.nim — test helpers for driving the demo apps' async
## ViewModels on fake time.
##
## Every write of `TaskAppVM` / `SettingsVM` is async: the action calls a
## service, and the state changes once the answer arrives (for the task
## app, the list is then read again). Tests advance simulated time after
## each action and drain platform callbacks before observing.
##
## The pattern:
##
##   let drv = newAsyncDriver()
##   defer: drv.shutdown()
##   let vm = newTaskAppVM(drv.taskServices)
##   drv.flush()          # initial load
##   vm.addTask("foo")
##   drv.flush()
##   check vm.totalCount == 1
##
## `flush` advances the fake clock by a fixed window (large enough to fire
## every scheduled callback under the default 30-50 ms latency) and drains
## platform callbacks. Tests that exercise the *loading* state explicitly
## call `drv.ctx.advance(small)` themselves and skip `flush`.
##
## What the driver gives each app:
##
## - the task app: the real task service (`task_app/core/real_service`)
##   over `drv.store`, behind the network simulator with the demo
##   connection (30-50 ms per answer, seeded by `seed`). `scriptFailure`
##   wraps it with a countdown of failures per operation. That wrapper is
##   the one stand-in this file adds, and it is justified: the tests drive
##   the error path of a write *between* two successful writes against the
##   same store ("fails once, then succeeds"), which a stand-in with a fixed
##   set of failing operations cannot express. It replaces only the
##   service's answer (the store is not touched by a failing call), so the
##   ViewModel, the store and the network simulator under test are real.
## - the settings app: `db`, a seeded `FakeDb` (store, latency and failure
##   script in one object), which the settings ViewModel still uses.

import std/tables

import nim_everywhere
import nim_everywhere/async_compat

import services/fake_db
import task_app/core/[services, real_service, standin, network_services]

export fake_db, services, real_service, standin, network_services

type
  AsyncDriver* = ref object
    ## Bundles a `FakeAsyncContext` with the apps' backing stores so tests
    ## don't need to import them individually.
    ctx*: FakeAsyncContext
    db*: FakeDb
      ## The settings app's store (and a FakeDb for tests that use it
      ## directly).
    store*: TaskStore
      ## The task app's store: tests fill it before constructing the VM.
    taskFailures: TableRef[string, int]
      ## Operation name -> how many of its next calls fail.
    taskServices*: TaskServices
      ## The task services the VM under test is given.

proc withScriptedFailures(s: TaskServices;
                          script: TableRef[string, int]): TaskServices =
  ## `s`, except that the next calls of an operation named in `script`
  ## fail, as many times as it says, without reaching `s`.
  proc failsNow(op: TaskServiceOp): bool =
    let name = $op
    let remaining = script.getOrDefault(name, 0)
    if remaining <= 0: return false
    if remaining == 1: script.del(name)
    else: script[name] = remaining - 1
    true
  proc failure(op: TaskServiceOp): string =
    "scripted failure for " & $op
  TaskServices(
    loadTasks: proc(): PlatformFuture[seq[Task]] =
      if failsNow(TaskServiceOp.load):
        answerError[seq[Task]](failure(TaskServiceOp.load))
      else: s.loadTasks(),
    saveTask: proc(task: Task): PlatformFuture[Task] =
      if failsNow(TaskServiceOp.save):
        answerError[Task](failure(TaskServiceOp.save))
      else: s.saveTask(task),
    deleteTask: proc(id: int): PlatformFuture[bool] =
      if failsNow(TaskServiceOp.delete):
        answerError[bool](failure(TaskServiceOp.delete))
      else: s.deleteTask(id),
    clearCompleted: proc(): PlatformFuture[int] =
      if failsNow(TaskServiceOp.clear):
        answerError[int](failure(TaskServiceOp.clear))
      else: s.clearCompleted())

proc newAsyncDriver*(seed: int64 = 42;
                     latencyMin = 30; latencyMax = 50): AsyncDriver =
  ## Install a fresh `FakeAsyncContext` on the current thread and build
  ## the apps' stores. Answers take `latencyMin .. latencyMax` ms of
  ## simulated time (the demo connection by default), drawn from an RNG
  ## seeded by `seed`, so a run is reproducible.
  let ctx = newFakeAsyncContext()
  ctx.install()
  let store = newTaskStore()
  let failures = newTable[string, int]()
  var profile = DemoNetwork
  profile.latencyMs = latencyMin
  profile.jitterMs = max(0, latencyMax - latencyMin)
  AsyncDriver(
    ctx: ctx,
    db: newFakeDb(seed = seed, latencyMin = latencyMin, latencyMax = latencyMax),
    store: store,
    taskFailures: failures,
    taskServices: newTaskService(store).withScriptedFailures(failures)
      .withNetwork(profile, seed))

proc scriptFailure*(drv: AsyncDriver; opName: string; times = 1) =
  ## Make the next `times` calls of the task operation `opName`
  ## (`"saveTask"`, `"deleteTask"`, `"clearCompletedTasks"`, `"loadTasks"`)
  ## fail with "scripted failure for <opName>".
  drv.taskFailures[opName] = times

proc shutdown*(drv: AsyncDriver) =
  ## Restore the previous fake context (or nil). Tests that own the
  ## driver should `defer drv.shutdown()` to keep thread-local state
  ## clean across test cases.
  drv.ctx.uninstall()

proc flush*(drv: AsyncDriver; ms = 100) =
  ## Hand every answer already produced to whoever awaits it, then advance
  ## simulated time by `ms` and drain platform callbacks, twice. The first
  ## drain matters for services that answer at once (the task store): the
  ## network simulator schedules a response's delivery only when it hears
  ## the answer, which happens on the next turn of the event loop. The
  ## default `ms = 100` is large enough to resolve any op under the
  ## 30-50 ms latency window; tests that launch multiple ops in sequence
  ## may need to call `flush` once per op or pass a larger `ms`.
  drainPlatformCallbacks()
  drv.ctx.advance(ms)
  drv.ctx.runPending()
  drainPlatformCallbacks()
  # A second round catches cascaded ops queued from the first round's
  # answers (a settled write reads the list again, which schedules
  # another response).
  drv.ctx.advance(ms)
  drv.ctx.runPending()
  drainPlatformCallbacks()
