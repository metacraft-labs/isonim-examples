## editor/backends/story_dispatch_demo.nim — shared RS-M12 mount /
## mutation logic for the four native launchers (TUI / GPUI / Freya /
## Cocoa) and the Android host-side launcher.
##
## The renderer-specific launchers each mount one live `TaskAppVM` /
## `SettingsVM` and keep it across `select-story` events, so the rendered
## surface and the bridge's manifestKey-driven cadence stay intact.
##
## Task app: the launcher's ViewModel runs over the task stand-in
## (`newLauncherTaskVM`). A task story is one of the app's editor states
## (`task_app/editor_states.nim`); selecting it puts the ViewModel over
## that state's stand-in — its tasks, its failing operations and its
## network profile, as the editor's web preview does — opens the state's
## filter and draft, and reads the list again. The ViewModel's signals
## are never written from here.
##
## Settings app: the same, over the settings stand-in
## (`newLauncherSettingsVM`). A settings story is one of the app's editor
## states (`settings_app/editor_states.nim`); selecting it puts the
## ViewModel over that state's stand-in — its stored values, failing
## operations and network profile — opens the state's group and reads the
## values again, so "Toggle / On" shows the toggle on.

import std/[json, strutils]

import isonim/core/signals

import nim_everywhere/async_compat

import isonim_render_serve

import task_app/core/vm as task_vm
import task_app/core/story_ids as task_ids
import task_app/editor_states as task_states
import settings_app/core/vm as settings_vm
import settings_app/core/story_ids as settings_ids
import settings_app/editor_states as settings_states

# ---------------------------------------------------------------------------
# Task app story dispatch.
# ---------------------------------------------------------------------------

type
  LauncherTaskBackend = ref object
    ## The services behind one launcher ViewModel: the stand-in of the
    ## story shown now. A launcher keeps one ViewModel across stories (the
    ## bridge's cadence depends on it), so the ViewModel is given services
    ## that forward to `current`, and a story replaces `current`.
    current: TaskServices

var launcherBackends {.threadvar.}:
  seq[tuple[vm: TaskAppVM, backend: LauncherTaskBackend]]
  ## The backend behind each launcher ViewModel.

proc backendOf(vm: TaskAppVM): LauncherTaskBackend =
  for entry in launcherBackends:
    if entry.vm == vm: return entry.backend

proc forwarding(b: LauncherTaskBackend): TaskServices =
  ## Services that call whichever stand-in `b` holds at the time of the call.
  TaskServices(
    loadTasks: proc(): PlatformFuture[seq[Task]] = b.current.loadTasks(),
    saveTask: proc(task: Task): PlatformFuture[Task] = b.current.saveTask(task),
    deleteTask: proc(id: int): PlatformFuture[bool] = b.current.deleteTask(id),
    clearCompleted: proc(): PlatformFuture[int] = b.current.clearCompleted())

proc standInFor(state: TaskEditorState): TaskServices =
  ## The stand-in of `state`, behind its network profile. With no network
  ## to simulate, the stand-in answers directly, so one turn of the event
  ## loop shows its answer.
  result = newTaskStandIn(state.params)
  if state.profile != InstantNetwork:
    result = result.withNetwork(state.profile)

proc settle() =
  ## An instant stand-in answers on the next turn of the event loop; run
  ## that turn now, so the launcher's next frame shows the answer. Answers
  ## behind a simulated network arrive later, through the launcher's own
  ## event loop.
  drainPlatformCallbacks()

proc newLauncherTaskVM*(): TaskAppVM =
  ## The ViewModel a launcher mounts: over the Inbox state's stand-in
  ## (`InboxTasks`, instant), which is read before the first frame.
  var inbox: TaskEditorState
  doAssert findTaskEditorState(task_ids.TaskAppPagesInbox, inbox),
    "the task app's editor states have no Inbox page"
  let backend = LauncherTaskBackend(current: standInFor(inbox))
  result = newTaskAppVM(backend.forwarding, inbox.filter, inbox.draft)
  launcherBackends.add (vm: result, backend: backend)
  settle()

proc showTaskState(vm: TaskAppVM; state: TaskEditorState) =
  let backend = vm.backendOf
  if backend == nil:
    stderr.writeLine "launcher: task ViewModel not built by newLauncherTaskVM"
    return
  backend.current = standInFor(state)
  vm.setFilter(state.filter)
  vm.setInputText(state.draft)
  vm.refreshTasks()
  settle()

proc applyTaskStory*(vm: TaskAppVM; storyId: string) =
  ## Show the editor state of `storyId`. Story ids without a state (flows,
  ## foundations) fall back to the Inbox with a stderr warning so the user
  ## can observe which ids need explicit handling.
  if vm == nil: return
  var state: TaskEditorState
  if not findTaskEditorState(storyId, state):
    stderr.writeLine "launcher: unknown task_app storyId \"" &
                      storyId & "\" — falling back to Inbox defaults"
    discard findTaskEditorState(task_ids.TaskAppPagesInbox, state)
  vm.showTaskState(state)

# ---------------------------------------------------------------------------
# Settings app story dispatch.
# ---------------------------------------------------------------------------

type
  LauncherSettingsBackend = ref object
    ## The services behind one launcher settings ViewModel: the stand-in of
    ## the story shown now (see `LauncherTaskBackend`).
    current: SettingsServices

var launcherSettingsBackends {.threadvar.}:
  seq[tuple[vm: SettingsVM, backend: LauncherSettingsBackend]]
  ## The backend behind each launcher settings ViewModel.

proc backendOf(vm: SettingsVM): LauncherSettingsBackend =
  for entry in launcherSettingsBackends:
    if entry.vm == vm: return entry.backend

proc forwarding(b: LauncherSettingsBackend): SettingsServices =
  ## Services that call whichever stand-in `b` holds at the time of the call.
  SettingsServices(
    loadSettings: proc(): PlatformFuture[SettingsValues] =
      b.current.loadSettings(),
    saveSetting: proc(id: string; value: JsonNode): PlatformFuture[JsonNode] =
      b.current.saveSetting(id, value))

proc standInFor(state: SettingsEditorState): SettingsServices =
  ## The stand-in of `state`, behind its network profile (none for the
  ## instant profile, so one turn of the event loop shows its answer).
  result = newSettingsStandIn(state.params)
  if state.profile != InstantNetwork:
    result = result.withNetwork(state.profile)

proc newLauncherSettingsVM*(): SettingsVM =
  ## The settings ViewModel a launcher mounts: over the Preferences state's
  ## stand-in (the catalog's defaults, instant), read before the first
  ## frame.
  var prefs: SettingsEditorState
  doAssert findSettingsEditorState(
    settings_ids.SettingsAppPagesPreferences, prefs),
    "the settings app's editor states have no Preferences page"
  let backend = LauncherSettingsBackend(current: standInFor(prefs))
  result = newSettingsVM(backend.forwarding, prefs.params.catalog,
                         prefs.activeGroup)
  launcherSettingsBackends.add (vm: result, backend: backend)
  settle()

proc applySettingsStory*(vm: SettingsVM; storyId: string) =
  ## Show the editor state of `storyId`: its stand-in (stored values,
  ## failing operations, connection) and its group. Story ids without a
  ## state (flows, foundations) keep the current state, with a stderr
  ## warning. A ViewModel not built by `newLauncherSettingsVM` only
  ## switches group.
  if vm == nil: return
  var state: SettingsEditorState
  if not findSettingsEditorState(storyId, state):
    stderr.writeLine "launcher: unknown settings_app storyId \"" &
                      storyId & "\" — keeping current active group"
    return
  let backend = vm.backendOf
  if backend != nil:
    backend.current = standInFor(state)
  discard vm.setActiveGroup(state.activeGroup)
  if backend != nil:
    vm.refreshSnapshot()
    settle()

# ---------------------------------------------------------------------------
# Mutation dispatch — small, conservative table; per-renderer follow-up
# work expands the mapping. Unhandled mutations are logged so the
# editor's inspector commits are observable in launcher stderr.
# ---------------------------------------------------------------------------

proc applyTaskMutation*(vm: TaskAppVM; target, key: string;
                        value: JsonNode; scope: MutationScope) =
  if vm == nil: return
  if value == nil:
    stderr.writeLine "launcher: apply-mutation \"" & target &
                      "\".\"" & key & "\" has nil value"
    return
  const TaskRowPrefix = "task_app/views/TaskRow#"
  if key == "completed" and target.startsWith(TaskRowPrefix):
    try:
      let idStr = target[TaskRowPrefix.len .. ^1]
      let id = parseInt(idStr)
      vm.toggleTask(id)
      settle()
    except ValueError:
      discard
  else:
    stderr.writeLine "launcher: apply-mutation logged: " &
                      target & "." & key & " (scope=" & $scope & ")"

proc applySettingsMutation*(vm: SettingsVM; target, key: string;
                            value: JsonNode; scope: MutationScope) =
  if vm == nil or value == nil: return
  stderr.writeLine "launcher: settings apply-mutation logged: " &
                    target & "." & key & " (scope=" & $scope & ")"
