## task_app/core/vm.nim — the task app's ViewModel (Layer 3, pure logic).
##
## The ViewModel holds the screen's state and reaches the outside world only
## through the `TaskServices` it is given (see `services.nim` for which
## implementation runs where). It never sleeps, never builds fixture data
## and never knows whether a network is simulated.
##
## Reactive surface (what the leaves read):
##
## - `tasks` — the task list, an async value (`isonim/services/async_value`)
##   over `loadTasks`. `tasks.val` is the latest list, `@[]` until the first
##   answer, and stays shown while the list is read again.
## - `listState` — where the list is: `loading` (no answer yet),
##   `refreshing` (shown, and read again after a write), `ready` or
##   `failed`. Derived from `tasks`; no action writes it.
## - `filter`, `inputText` — local state, written by `setFilter` and
##   `setInputText` (and `inputText` cleared when an added task is saved).
## - `pendingOps` — how many writes are in flight; `lastError` — the
##   message of the last write that failed, `none` once a later write
##   succeeds. Both are written in one place, `write` below.
##
## Writes (`addTask`, `toggleTask`, `removeTask`, `clearCompleted`) call
## the service and, once it has answered, read the list again quietly: the
## old list stays shown until the new one arrives, so the screen never
## flashes empty. The answer to a read that was replaced by a newer one is
## never shown. Everything a settled write changes is written in one batch,
## so a View sees it in one frame. Once the ViewModel is disposed, no
## answer writes to it.
##
## The View reads the state with `val`, which subscribes the reading effect
## to it; outside a reactive scope (an action, a test, a tool) `val` reads
## without subscribing.

import std/options

import isonim/viewmodel
import isonim/core/[signals, computation, batch]
import isonim/services/async_value

import task_app/core/services
import task_app/core/standin

export services, standin, options, viewmodel, signals, computation,
  async_value

type
  FilterMode* {.pure.} = enum
    fmAll = "All"
    fmActive = "Active"
    fmCompleted = "Completed"

  TaskListState* {.pure.} = enum
    ## Where the task list is.
    loading     ## Asked, no answer yet: nothing to show but the placeholder.
    refreshing  ## A list is shown, and it is being read again.
    ready       ## The list shown is the store's latest answer.
    failed      ## The last read failed; `tasks.error` says why.

  TaskAppVM* = ref object of ViewModel
    services: TaskServices
    tasks*: AsyncValue[seq[Task]]
    listState*: Memo[TaskListState]
    filter*: Signal[FilterMode]
    inputText*: Signal[string]
    pendingOps*: Signal[int]
      ## Writes in flight. Written only by `write`.
    lastError*: Signal[Option[string]]
      ## The last failed write's message. Written only by `write`.

# ----------------------------------------------------------------------------
# Construction
# ----------------------------------------------------------------------------

proc newTaskAppVM*(services: TaskServices; filter = fmAll;
                   draft = ""): TaskAppVM =
  ## A ViewModel over `services`, showing `filter` with `draft` in the
  ## input. The list is read at once; until it answers `listState` is
  ## `loading` and `tasks.val` is `@[]`.
  result = withViewModel proc(dispose: proc()): TaskAppVM =
    let vm = TaskAppVM(
      services: services,
      filter: createSignal(filter),
      inputText: createSignal(draft),
      pendingOps: createSignal(0),
      lastError: createSignal(none(string)),
      disposeProc: dispose)
    # The list has no parameter: one question, asked again by `refresh`.
    vm.tasks = createAsync(
      proc(): bool = true,
      proc(all: bool): PlatformFuture[seq[Task]] = services.loadTasks(),
      placeholder = some(newSeq[Task]()))
    vm.listState = createMemo(proc(): TaskListState =
      case vm.tasks.status
      of AsyncStatus.idle, AsyncStatus.loading: TaskListState.loading
      of AsyncStatus.pending: TaskListState.refreshing
      of AsyncStatus.ready:
        (if vm.tasks.inFlight: TaskListState.refreshing
         else: TaskListState.ready)
      of AsyncStatus.failed: TaskListState.failed)
    vm

proc newTaskAppVM*(): TaskAppVM =
  ## A ViewModel over the stand-in with an empty store and no network
  ## delay: every answer arrives on the next turn of the event loop, so a
  ## caller drains platform callbacks (or advances a `FakeAsyncContext`)
  ## to see it.
  newTaskAppVM(newTaskStandIn(taskStandInParams(tasks = @[])))

# ----------------------------------------------------------------------------
# Writes
# ----------------------------------------------------------------------------

proc write[T](vm: TaskAppVM; call: proc(): PlatformFuture[T];
              answered: proc(value: T) = nil) =
  ## Run one write and record its progress: `pendingOps` counts it until it
  ## settles; then, in one batch, an answer clears `lastError`, runs
  ## `answered` and reads the list again quietly, and a failure sets
  ## `lastError`. Owned by the ViewModel: after dispose it writes nothing.
  ##
  ## Not an action (`isonim/services/actions`): an action runs its calls
  ## one at a time per lane and tells only whether it is busy, while the
  ## task app lets writes run side by side and shows how many are in
  ## flight. So the count is kept here, from each write's outcome.
  proc settle(outcome: Outcome[T]) =
    batch proc() =
      vm.pendingOps.val = vm.pendingOps.value - 1
      case outcome.kind
      of OutcomeKind.answered:
        vm.lastError.val = none(string)
        if answered != nil: answered(outcome.value)
        vm.tasks.refresh()
      else:
        vm.lastError.val = some(outcome.error)

  vm.pendingOps.val = vm.pendingOps.value + 1
  var future: PlatformFuture[T]
  try:
    future = call()
  except CatchableError as e:
    settle(Outcome[T](kind: OutcomeKind.failed, error: e.msg))
    return
  if future.isNil:
    settle(Outcome[T](kind: OutcomeKind.failed,
                      error: "the service returned no future"))
    return
  vm.own(future,
    proc(value: T) =
      settle(Outcome[T](kind: OutcomeKind.answered, value: value)),
    proc(message: string) =
      settle(Outcome[T](kind: OutcomeKind.failed, error: message)))

# ----------------------------------------------------------------------------
# Actions (change the VM through these — never write its signals from
# outside the VM module).
# ----------------------------------------------------------------------------

proc addTask*(vm: TaskAppVM; name: string) =
  ## Append a new task with the given name. Empty / whitespace-only
  ## names are ignored. Once it is saved, `inputText` is cleared and the
  ## list is read again. On failure, `lastError` is set and the list is
  ## unchanged.
  var trimmed = name
  while trimmed.len > 0 and (trimmed[0] == ' ' or trimmed[0] == '\t'):
    trimmed = trimmed[1 ..< trimmed.len]
  while trimmed.len > 0 and (trimmed[^1] == ' ' or trimmed[^1] == '\t'):
    trimmed = trimmed[0 ..< trimmed.len - 1]
  if trimmed.len == 0: return
  let task = Task(id: 0, name: trimmed, completed: false)
  vm.write(proc(): PlatformFuture[Task] = vm.services.saveTask(task),
    proc(saved: Task) = vm.inputText.val = "")

proc toggleTask*(vm: TaskAppVM; id: int) =
  ## Flip the `completed` flag on the task with the given id, as shown in
  ## the list now. No-op when the id is not shown.
  for t in vm.tasks.value:
    if t.id == id:
      var toSave = t
      toSave.completed = not toSave.completed
      vm.write(proc(): PlatformFuture[Task] = vm.services.saveTask(toSave))
      return

proc removeTask*(vm: TaskAppVM; id: int) =
  ## Drop the task with the given id. An unknown id is not an error.
  vm.write(proc(): PlatformFuture[bool] = vm.services.deleteTask(id))

proc clearCompleted*(vm: TaskAppVM) =
  ## Drop every completed task in one write.
  vm.write(proc(): PlatformFuture[int] = vm.services.clearCompleted())

proc setFilter*(vm: TaskAppVM; m: FilterMode) =
  ## Local-only state — no async involved.
  vm.filter.val = m

proc setInputText*(vm: TaskAppVM; text: string) =
  ## Local-only state.
  vm.inputText.val = text

proc refreshTasks*(vm: TaskAppVM) =
  ## Read the list again, quietly: the current list stays shown until the
  ## new one arrives.
  vm.tasks.refresh()

# ----------------------------------------------------------------------------
# Derived state (read-only views over the list and the filter).
# ----------------------------------------------------------------------------

proc visibleTasks*(vm: TaskAppVM): seq[Task] =
  ## The subset of tasks matching the current filter. Reads `tasks` and
  ## `filter`, so a `createRenderEffect` calling it re-runs when either
  ## changes.
  let f = vm.filter.val
  let ts = vm.tasks.val
  case f
  of fmAll: ts
  of fmActive:
    var keep: seq[Task] = @[]
    for t in ts:
      if not t.completed: keep.add t
    keep
  of fmCompleted:
    var keep: seq[Task] = @[]
    for t in ts:
      if t.completed: keep.add t
    keep

proc activeCount*(vm: TaskAppVM): int =
  var n = 0
  for t in vm.tasks.val:
    if not t.completed: inc n
  n

proc completedCount*(vm: TaskAppVM): int =
  var n = 0
  for t in vm.tasks.val:
    if t.completed: inc n
  n

proc totalCount*(vm: TaskAppVM): int =
  vm.tasks.val.len

proc loading*(vm: TaskAppVM): bool =
  ## True while the list is being read: the first read, or a read again
  ## after a write or `refreshTasks`. Whether a list is shown meanwhile is
  ## `listState`.
  vm.tasks.inFlight

# ----------------------------------------------------------------------------
# Snapshot — used by tests to assert the VM reached an expected state
# without depending on the rendered tree.
# ----------------------------------------------------------------------------

type
  VMSnapshot* = object
    ## Plain-value snapshot of the VM for golden comparisons. Captures
    ## only the *external* state (task list, filter, input text) — the
    ## write bookkeeping (`pendingOps`, `lastError`) is intentionally
    ## excluded so parity tests stay byte-identical when an op's failure
    ## window varies across renderers.
    tasks*: seq[Task]
    filter*: FilterMode
    inputText*: string

proc snapshot*(vm: TaskAppVM): VMSnapshot =
  VMSnapshot(
    tasks: vm.tasks.val,
    filter: vm.filter.val,
    inputText: vm.inputText.val)
