## The task app's editor states: each is the stand-in with parameters and a
## network profile, opens on its filter and draft, reaches its expected
## list state, keeps every control working, and is reachable in the
## examples editor as a mounted story and in the native launchers' story
## dispatch.
##
## No mocks: the ViewModel runs over the stand-in (the real task service
## over a fixture store) behind the network simulator, on fake time.

import std/[strutils, unittest]

import nim_everywhere
import nim_everywhere/async_compat

import isonim/editor/types
import task_app/editor_states
import task_app/core/story_ids as task_ids
import editor/stories
import editor/workspace as demo_workspace
import editor/backends/story_dispatch_demo
import ./helpers/conversation_drive

proc names(ts: seq[Task]): seq[string] =
  for t in ts: result.add t.name

proc fixtureNames(state: TaskEditorState; filter: FilterMode): seq[string] =
  for t in state.params.tasks:
    case filter
    of fmAll: result.add t.name
    of fmActive:
      if not t.completed: result.add t.name
    of fmCompleted:
      if t.completed: result.add t.name

suite "task editor states":
  test "every state's ViewModel opens on its parameters and first load":
    for state in taskEditorStates():
      checkpoint state.group & " / " & state.name
      let ctx = newFakeAsyncContext()
      ctx.install()
      let vm = newTaskVMFor(state)
      check vm.listState.val == TaskListState.loading
      check vm.filter.val == state.filter
      check vm.inputText.val == state.draft
      discard ctx.stepUntil(30_000, proc(): bool =
        vm.listState.val != TaskListState.loading)
      check vm.listState.val == state.expected
      if state.expected == TaskListState.ready:
        check vm.totalCount == state.params.tasks.len
        check vm.visibleTasks.names == state.fixtureNames(state.filter)
      vm.dispose()
      ctx.uninstall()

  test "the network profile shapes the first load, not the stand-in":
    var took: seq[int]
    for name in ["Inbox", "Inbox (slow 3G)"]:
      var state: TaskEditorState
      check findTaskEditorState(TaskPagesGroup, name, state)
      let ctx = newFakeAsyncContext()
      ctx.install()
      let vm = newTaskVMFor(state)
      took.add ctx.stepUntil(30_000, proc(): bool =
        vm.listState.val == TaskListState.ready)
      check vm.totalCount == InboxTasks.len
      vm.dispose()
      ctx.uninstall()
    check took[0] < took[1]

  test "readiness: the list is marked complete when its one answer arrives":
    # One answer is first content and completion at once, one response
    # after the load began: the profile's latency, its jitter (the same
    # seeded draw the state's simulator makes) and the payload's transfer.
    for state in taskEditorStates():
      checkpoint state.group & " / " & state.name
      let ctx = newFakeAsyncContext()
      ctx.install()
      let vm = newTaskVMFor(state)
      check vm.readiness.loads == 1
      check vm.readiness.marks.val.len == 0
      discard ctx.stepUntil(30_000, proc(): bool =
        vm.listState.val != TaskListState.loading)
      if state.expected == TaskListState.ready:
        let payload = fixtureStore(state.params.tasks).tasks.wireSize
        let expected = newNetworkSimulator(state.profile, 1).
          responseDelayMs(payload)
        check vm.readiness.completeAt("tasks") == expected
        check vm.readiness.firstAt("tasks") == expected
        check vm.readiness.marks.val.len == 2
      else:
        # A load that fails shows no real data: nothing is marked.
        check not vm.readiness.has("tasks")
        check not vm.readiness.has("tasks:first")
      vm.dispose()
      ctx.uninstall()

  test "readiness: a slower connection marks the list later":
    proc completeAt(name: string): int64 =
      var state: TaskEditorState
      doAssert findTaskEditorState(TaskPagesGroup, name, state)
      let ctx = newFakeAsyncContext()
      ctx.install()
      defer: ctx.uninstall()
      let vm = newTaskVMFor(state)
      discard ctx.stepUntil(30_000, proc(): bool =
        vm.listState.val == TaskListState.ready)
      result = vm.readiness.completeAt("tasks")
      vm.dispose()
    # The same inbox under instant, 4G and slow-3G connections.
    let instant = completeAt("Inbox")
    let fourG = completeAt("Save fails (4G)")
    let slow = completeAt("Inbox (slow 3G)")
    check instant == 0
    check instant < fourG
    check fourG < slow

  test "readiness: a write's quiet re-read is not a new load":
    var state: TaskEditorState
    check findTaskEditorState(TaskPagesGroup, "Empty (4G)", state)
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let vm = newTaskVMFor(state)
    proc settled(): bool = vm.pendingOps.val == 0 and not vm.loading
    discard ctx.stepUntil(5000, settled)
    let first = vm.readiness.completeAt("tasks")
    check first >= FourGNetwork.latencyMs
    vm.addTask("Water the plants")
    discard ctx.stepUntil(5000, settled)
    check vm.totalCount == 1
    check vm.readiness.loads == 1
    check vm.readiness.completeAt("tasks") == first
    vm.dispose()

  test "readiness: reload starts a new load and marks it again":
    var state: TaskEditorState
    check findTaskEditorState(TaskPagesGroup, "Empty (4G)", state)
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let vm = newTaskVMFor(state)
    discard ctx.stepUntil(5000, proc(): bool = not vm.loading)
    check vm.readiness.has("tasks")
    vm.reload()
    # The previous load's marks are gone; the list stays shown meanwhile.
    check vm.readiness.loads == 2
    check vm.readiness.marks.val.len == 0
    check vm.listState.val == TaskListState.refreshing
    let took = ctx.stepUntil(5000, proc(): bool = not vm.loading)
    check vm.listState.val == TaskListState.ready
    check vm.readiness.completeAt("tasks") == took
    check took >= FourGNetwork.latencyMs
    vm.dispose()

  test "readiness: Retry after a failed load reads the list again":
    var state: TaskEditorState
    check findTaskEditorState(TaskPagesGroup, "Load fails (4G)", state)
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let vm = newTaskVMFor(state)
    discard ctx.stepUntil(5000, proc(): bool = not vm.loading)
    check vm.listState.val == TaskListState.failed
    vm.reload()
    check vm.loading
    check vm.readiness.loads == 2
    discard ctx.stepUntil(5000, proc(): bool = not vm.loading)
    # The stand-in still fails the read: still nothing marked.
    check vm.listState.val == TaskListState.failed
    check vm.readiness.marks.val.len == 0
    vm.dispose()

  test "every control works in a state, over the stand-in's own store":
    var state: TaskEditorState
    check findTaskEditorState(TaskPagesGroup, "Inbox", state)
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let vm = newTaskVMFor(state)
    proc settled(): bool = vm.pendingOps.val == 0 and not vm.loading
    discard ctx.stepUntil(5000, settled)
    vm.addTask("Water the plants")
    discard ctx.stepUntil(5000, settled)
    check vm.totalCount == 4
    vm.toggleTask(vm.tasks.val[0].id)
    discard ctx.stepUntil(5000, settled)
    check vm.completedCount == 1
    vm.removeTask(vm.tasks.val[1].id)
    discard ctx.stepUntil(5000, settled)
    check vm.totalCount == 3
    vm.clearCompleted()
    discard ctx.stepUntil(5000, settled)
    check vm.tasks.val.names == @["Ship the release", "Water the plants"]
    check vm.lastError.val.isNone
    vm.dispose()

  test "a write in the failing-save state reports the failure":
    var state: TaskEditorState
    check findTaskEditorState(TaskPagesGroup, "Save fails (4G)", state)
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let vm = newTaskVMFor(state)
    discard ctx.stepUntil(5000, proc(): bool =
      vm.listState.val == TaskListState.ready)
    vm.addTask("Never saved")
    discard ctx.stepUntil(5000, proc(): bool = vm.pendingOps.val == 0)
    check vm.lastError.val.get == DefaultFailure
    check vm.totalCount == InboxTasks.len
    vm.dispose()

  test "two states never share data":
    var state: TaskEditorState
    check findTaskEditorState(TaskPagesGroup, "Inbox", state)
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let a = newTaskVMFor(state)
    let b = newTaskVMFor(state)
    discard ctx.stepUntil(5000, proc(): bool =
      a.listState.val == TaskListState.ready and
        b.listState.val == TaskListState.ready)
    a.addTask("Only in a")
    discard ctx.stepUntil(5000, proc(): bool =
      a.pendingOps.val == 0 and not a.loading)
    b.refreshTasks()
    discard ctx.stepUntil(5000, proc(): bool = not b.loading)
    check a.totalCount == InboxTasks.len + 1
    check b.totalCount == InboxTasks.len
    a.dispose()
    b.dispose()

  test "the editor catalog lists every state as a mounted story":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let ws = newDemoEditorWorkspace()
    var listed: seq[string]
    for g in ws.storyGroups:
      if g.name in TaskStoryGroups:
        for item in g.items: listed.add g.name & " / " & item.name
    check listed.len == taskEditorStates().len
    for state in taskEditorStates():
      checkpoint state.name
      check state.group & " / " & state.name in listed
      let kind = if state.group == TaskPagesGroup: skPage else: skComponent
      let preview = ws.previewHook(StoryRef(group: state.group,
        name: state.name, kind: kind), pbWeb)
      check preview.status == ppsRendered
      check "data-mounted-story=\"true\"" in preview.documentHtml
      check preview.metadata.sourceFile == TaskAppViewsSource

  test "the native launchers' dispatch shows a story's state":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let vm = newLauncherTaskVM()
    check vm.tasks.val.names == @["Buy groceries", "Walk the dog",
                                  "Ship the release"]
    applyTaskStory(vm, task_ids.TaskAppPagesCompleted)
    check vm.filter.val == fmCompleted
    check vm.completedCount == 3
    check vm.visibleTasks.len == 3
    applyTaskStory(vm, task_ids.TaskAppTaskListMixedCompletion)
    check vm.filter.val == fmAll
    check vm.tasks.val.names == @["Pick up groceries",
                                  "Reply to design feedback"]
    check vm.completedCount == 1
    applyTaskStory(vm, task_ids.TaskAppTaskInputEmpty)
    check vm.totalCount == 0
    # A story without a state falls back to the inbox.
    applyTaskStory(vm, task_ids.TaskAppFlowPressesEnter)
    check vm.totalCount == 3
    check vm.filter.val == fmAll
    vm.dispose()

  test "the native launchers' dispatch applies a story's failures and network":
    # The launcher keeps one ViewModel across stories, but each story puts
    # it over that state's whole stand-in: its failing operations and its
    # connection, not only its tasks.
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let vm = newLauncherTaskVM()
    check vm.totalCount == InboxTasks.len
    applyTaskStory(vm, TaskPagesGroup & " / Load fails (4G)")
    discard ctx.stepUntil(5000, proc(): bool = not vm.loading)
    check vm.listState.val == TaskListState.failed
    check vm.tasks.error == DefaultFailure

    applyTaskStory(vm, TaskPagesGroup & " / Save fails (4G)")
    discard ctx.stepUntil(5000, proc(): bool = not vm.loading)
    check vm.listState.val == TaskListState.ready
    check vm.totalCount == InboxTasks.len
    vm.addTask("Never saved")
    discard ctx.stepUntil(5000, proc(): bool = vm.pendingOps.val == 0)
    check vm.lastError.val == some(DefaultFailure)
    check vm.totalCount == InboxTasks.len

    applyTaskStory(vm, TaskPagesGroup & " / Inbox (slow 3G)")
    # Behind the slow connection the answer is not there after one turn.
    check vm.loading
    let took = ctx.stepUntil(30_000, proc(): bool = not vm.loading)
    check took > 0
    check vm.listState.val == TaskListState.ready
    check vm.totalCount == InboxTasks.len
    vm.dispose()
