## Tier-2 tests of the task list's loading and failure display over
## `MockRenderer`, on fake time: while the list has not arrived the list
## shows loading rows (not the empty-state row), the rows replace them once
## it answers, a write and its quiet re-read keep the list as it is, a
## failed load shows an error with Retry, and a failed write shows its
## message in a line the user can dismiss.
##
## No mocks: the ViewModel runs over the stand-in (the real task service
## over a fixture store) behind the network simulator, as the editor's
## states do. To recover from a failed load, one test replaces the failing
## stand-in's `loadTasks` with a working stand-in's over the same store:
## the service starts to answer, which is what Retry is for.

import std/[strutils, tables, unittest]

import nim_everywhere
import nim_everywhere/async_compat

import isonim/core/owner
import task_app/main_web
import task_app/editor_states
import ./helpers/conversation_drive

proc collect(node: MockNode; attr, value: string; acc: var seq[MockNode]) =
  if node.attributes.getOrDefault(attr) == value: acc.add node
  for child in node.children: collect(child, attr, value, acc)

proc all(root: MockNode; id: string): seq[MockNode] =
  collect(root, "data-testid", id, result)

proc one(root: MockNode; id: string): MockNode =
  let found = root.all(id)
  doAssert found.len == 1, "expected one " & id & ", found " & $found.len
  found[0]

proc rows(root: MockNode): seq[MockNode] =
  ## The task rows shown.
  proc walk(n: MockNode; acc: var seq[MockNode]) =
    if n.tag == "li" and n.attributes.hasKey("data-task-id"): acc.add n
    for c in n.children: walk(c, acc)
  walk(root, result)

proc visible(node: MockNode): bool =
  var n = node
  while n != nil:
    if n.styles.getOrDefault("display") == "none": return false
    n = n.parent
  true

proc inTree(node, root: MockNode): bool =
  var n = node
  while n != nil:
    if n == root: return true
    n = n.parent
  false

proc stateNamed(name: string): TaskEditorState =
  doAssert findTaskEditorState(TaskPagesGroup, name, result), name

template mount(services: TaskServices; body: untyped) {.dirty.} =
  ## The whole task screen over `services`, in its own root, on fake time.
  let ctx = newFakeAsyncContext()
  ctx.install()
  try:
    createRoot proc(disposeRoot: proc()) =
      let vm = newTaskAppVM(services)
      let root = buildTaskApp(MockRenderer(), vm)
      body
      forgetLeaves(vm)
      vm.dispose()
      disposeRoot()
  finally:
    ctx.uninstall()

template mountState(name: string; body: untyped) {.dirty.} =
  ## The whole task screen of the editor state `name`.
  mount(newTaskStandIn(stateNamed(name).params).withNetwork(
    stateNamed(name).profile, 1), body)

suite "task list: loading and failure":
  test "slow 3G: loading rows while the list loads, not the empty-state row":
    mountState("Inbox (slow 3G)"):
      check vm.listState.val == TaskListState.loading
      check "(no tasks yet)" notin root.textContent
      check root.rows.len == 0
      check root.all("load-error").len == 0
      check root.all("task-list-loading").len == 1
      check root.one("task-list-loading").visible

  test "once the list answers, its rows replace the loading rows":
    mountState("Inbox (slow 3G)"):
      discard ctx.stepUntil(30_000, proc(): bool =
        vm.listState.val == TaskListState.ready)
      check root.rows.len == InboxTasks.len
      check root.all("task-list-loading").len == 0
      check "(no tasks yet)" notin root.textContent
      check root.rows[0].textContent.contains(InboxTasks[0].name)

  test "an empty list that has answered shows the empty-state row":
    mountState("Empty (4G)"):
      check root.all("task-list-loading").len == 1
      discard ctx.stepUntil(30_000, proc(): bool =
        vm.listState.val == TaskListState.ready)
      check root.all("task-list-loading").len == 0
      check "(no tasks yet)" in root.textContent

  test "a write and its quiet re-read keep the list node, with no loading rows":
    mountState("Empty (4G)"):
      discard ctx.stepUntil(30_000, proc(): bool =
        vm.listState.val == TaskListState.ready)
      let list = leavesFor(vm).listNode
      check list.inTree(root)
      vm.addTask("Water the plants")
      var sawLoadingRows = false
      var sawReread = false
      discard ctx.stepUntil(30_000, proc(): bool =
        if root.all("task-list-loading").len > 0: sawLoadingRows = true
        if vm.listState.val == TaskListState.refreshing: sawReread = true
        vm.pendingOps.val == 0 and not vm.loading)
      check sawReread
      check not sawLoadingRows
      check root.rows.len == 1
      check leavesFor(vm).listNode == list
      check list.inTree(root)
      # A refresh asked for directly behaves the same.
      vm.refreshTasks()
      check root.all("task-list-loading").len == 0
      discard ctx.stepUntil(30_000, proc(): bool = not vm.loading)
      check root.all("task-list-loading").len == 0
      check leavesFor(vm).listNode == list
      check root.rows.len == 1

  test "a failed load shows the error, and Retry recovers":
    let store = fixtureStore(InboxTasks)
    let services = newTaskStandIn(store, {TaskServiceOp.load})
    mount(services):
      ctx.step(5)
      check vm.listState.val == TaskListState.failed
      let error = root.one("load-error")
      check error.visible
      check DefaultFailure in error.textContent
      check root.rows.len == 0
      check root.all("task-list-loading").len == 0
      check "(no tasks yet)" notin root.textContent
      # The service answers again; Retry reads the list again.
      services.loadTasks = newTaskStandIn(store).loadTasks
      root.one("retry").fireEvent("click")
      check vm.readiness.loads == 2
      ctx.step(5)
      check vm.listState.val == TaskListState.ready
      check root.all("load-error").len == 0
      check root.rows.len == InboxTasks.len

  test "Load fails: Retry asks again, and the error stays while it fails":
    mountState("Load fails (4G)"):
      discard ctx.stepUntil(30_000, proc(): bool =
        vm.listState.val == TaskListState.failed)
      check root.one("load-error").visible
      root.one("retry").fireEvent("click")
      check vm.loading
      discard ctx.stepUntil(30_000, proc(): bool = not vm.loading)
      check vm.listState.val == TaskListState.failed
      check root.one("load-error").visible
      check root.rows.len == 0

  test "a failed write shows its message in a line that can be dismissed":
    mountState("Save fails (4G)"):
      discard ctx.stepUntil(30_000, proc(): bool =
        vm.listState.val == TaskListState.ready)
      check not root.one("write-error").visible
      vm.addTask("Never saved")
      discard ctx.stepUntil(30_000, proc(): bool = vm.pendingOps.val == 0)
      let line = root.one("write-error")
      check line.visible
      check DefaultFailure in line.textContent
      # The list stays as it was.
      check root.rows.len == InboxTasks.len
      check root.all("load-error").len == 0
      root.one("dismiss-write-error").fireEvent("click")
      check vm.lastError.val.isNone
      check not root.one("write-error").visible
