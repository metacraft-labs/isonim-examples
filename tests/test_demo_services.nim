## The demo apps' services as the tests and the ViewModels get them: the
## task and settings services over their stores, behind the network
## simulator with the demo connection, with failures scripted by the test
## (`helpers/async_drive`).
##
## These are the services' own guarantees, checked without a ViewModel:
## an answer arrives only after the connection's delay, concurrent calls
## each get their answer, a scripted failure fails that call only and
## leaves the store alone, new tasks get increasing ids, a delete drops
## exactly its task, a saved setting is stored, a seed fixes the delays,
## and a connection without delay answers on the next turn of the event
## loop.
##
## No mocks: the real services, stores and network simulator, on a
## `FakeAsyncContext` that the driver installs, so the clock only moves
## when a case advances it.

import std/[json, strutils, tables, unittest]

import nim_everywhere
import nim_everywhere/async_compat

import settings_app/core/demo_catalog
import ./helpers/async_drive

proc turn(drv: AsyncDriver; ms: int) =
  ## Deliver the answers already produced, move the clock by `ms`, run
  ## what came due and deliver again.
  drainPlatformCallbacks()
  drv.ctx.advance(ms)
  drv.ctx.runPending()
  drainPlatformCallbacks()

suite "the demo apps' services":

  test "loadTasks answers with the store's tasks after the connection's delay":
    let drv = newAsyncDriver(seed = 42)
    defer: drv.shutdown()
    drv.store.tasks = @[
      Task(id: 1, name: "one", completed: false),
      Task(id: 2, name: "two", completed: true)]
    drv.store.nextTaskId = 3
    var got: seq[Task] = @[]
    var resolved = false
    drv.taskServices.loadTasks().onComplete(
      onSuccess = proc(v: seq[Task]) =
        got = v
        resolved = true,
      onError = proc(m: string) = discard)
    # The demo connection takes 30-50 ms; the clock has not moved.
    drainPlatformCallbacks()
    check not resolved
    drv.turn(60)
    check resolved
    check got.len == 2
    check got[0].name == "one"
    check got[1].completed

  test "a scripted failure fails the next call only, and leaves the store":
    let drv = newAsyncDriver(seed = 42)
    defer: drv.shutdown()
    drv.scriptFailure("saveTask", times = 1)
    var saw = ""
    drv.taskServices.saveTask(Task(id: 0, name: "x", completed: false)).onComplete(
      onSuccess = proc(t: Task) = saw = "ok",
      onError = proc(m: string) = saw = m)
    drv.turn(60)
    check saw.len > 0
    check saw != "ok"
    check "scripted failure" in saw
    check drv.store.tasks.len == 0
    # The countdown was 1: the next call reaches the store.
    saw = ""
    drv.taskServices.saveTask(Task(id: 0, name: "y", completed: false)).onComplete(
      onSuccess = proc(t: Task) = saw = "ok",
      onError = proc(m: string) = saw = m)
    drv.turn(60)
    check saw == "ok"
    check drv.store.tasks.len == 1
    check drv.store.tasks[0].name == "y"

  test "concurrent loads each get their answer":
    let drv = newAsyncDriver(seed = 42)
    defer: drv.shutdown()
    drv.store.tasks = @[Task(id: 1, name: "alpha", completed: false)]
    drv.store.nextTaskId = 2
    var resolutions = 0
    var seenLens: seq[int] = @[]
    proc onLoad(v: seq[Task]) =
      seenLens.add v.len
      inc resolutions
    proc onLoadFail(m: string) = discard
    for i in 0 ..< 3:
      drv.taskServices.loadTasks().onComplete(
        onSuccess = onLoad, onError = onLoadFail)
    drainPlatformCallbacks()
    check resolutions == 0
    # Each answer is delayed on its own, by 30-50 ms.
    drv.turn(60)
    check resolutions == 3
    check seenLens == @[1, 1, 1]

  test "saveTask gives a new task the next id":
    let drv = newAsyncDriver(seed = 42)
    defer: drv.shutdown()
    var ids: seq[int] = @[]
    for name in ["first", "second"]:
      drv.taskServices.saveTask(Task(id: 0, name: name, completed: false)).onComplete(
        onSuccess = proc(t: Task) = ids.add(t.id),
        onError = proc(m: string) = discard)
      drv.turn(60)
    check ids == @[1, 2]
    check drv.store.tasks.len == 2
    check drv.store.tasks[0].id == 1
    check drv.store.tasks[1].id == 2
    check drv.store.tasks[0].name == "first"
    check drv.store.tasks[1].name == "second"

  test "deleteTask drops the matching task only":
    let drv = newAsyncDriver(seed = 42)
    defer: drv.shutdown()
    drv.store.tasks = @[
      Task(id: 1, name: "a", completed: false),
      Task(id: 2, name: "b", completed: false),
      Task(id: 3, name: "c", completed: false)]
    drv.store.nextTaskId = 4
    var deleted: seq[bool] = @[]
    for id in [2, 2]:
      drv.taskServices.deleteTask(id).onComplete(
        onSuccess = proc(found: bool) = deleted.add(found),
        onError = proc(m: string) = discard)
      drv.turn(60)
    # The second delete finds nothing to drop.
    check deleted == @[true, false]
    check drv.store.tasks.len == 2
    check drv.store.tasks[0].id == 1
    check drv.store.tasks[1].id == 3

  test "loadSettings and saveSetting round-trip through the store":
    let drv = newAsyncDriver(seed = 42)
    defer: drv.shutdown()
    drv.seedSettings(buildDemoSettingsCatalog())
    var values: SettingsValues
    drv.settingsServices.loadSettings().onComplete(
      onSuccess = proc(v: SettingsValues) = values = v,
      onError = proc(m: string) = discard)
    drv.turn(60)
    check values.toggles["appearance.dark_mode"] == false
    var stored: JsonNode
    drv.settingsServices.saveSetting("appearance.dark_mode", %true).onComplete(
      onSuccess = proc(v: JsonNode) = stored = v,
      onError = proc(m: string) = discard)
    drv.turn(60)
    check stored == %true
    check drv.settingsStore.values.toggles["appearance.dark_mode"] == true
    # A value of no storable kind is refused, and the store keeps its value.
    var refused = ""
    drv.settingsServices.saveSetting("appearance.dark_mode", %*[1]).onComplete(
      onSuccess = proc(v: JsonNode) = discard,
      onError = proc(m: string) = refused = m)
    drv.turn(60)
    check "cannot be stored" in refused
    check drv.settingsStore.values.toggles["appearance.dark_mode"] == true

  test "the delays are the same for the same seed":
    proc firstAnswerAt(seed: int64): int =
      ## The fake time at which the first load answers, found in 1 ms steps.
      let drv = newAsyncDriver(seed = seed)
      defer: drv.shutdown()
      let start = drv.ctx.nowMs.int
      var doneAt = -1
      drv.taskServices.loadTasks().onComplete(
        onSuccess = proc(v: seq[Task]) = doneAt = drv.ctx.nowMs.int - start,
        onError = proc(m: string) = discard)
      for _ in 0 ..< 100:
        if doneAt >= 0: break
        drv.turn(1)
      doneAt
    let a = firstAnswerAt(7)
    let b = firstAnswerAt(7)
    check a > 0
    check a == b

  test "a connection without delay answers on the next turn":
    let drv = newAsyncDriver(seed = 1, latencyMin = 0, latencyMax = 0)
    defer: drv.shutdown()
    let start = drv.ctx.nowMs
    var resolved = false
    drv.taskServices.loadTasks().onComplete(
      onSuccess = proc(v: seq[Task]) = resolved = true,
      onError = proc(m: string) = discard)
    # The clock does not move.
    drv.turn(0)
    check resolved
    check drv.ctx.nowMs == start
