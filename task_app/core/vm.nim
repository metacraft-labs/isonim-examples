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
##   answer, and stays shown while the list is read again. It has no
##   placeholder, so a View under a loading boundary that reads it with
##   `tasks.read` waits while the list has not arrived, instead of showing
##   an empty list that the service never reported.
## - `listState` — where the list is: `loading` (no answer yet),
##   `refreshing` (shown, and read again after a write), `ready` or
##   `failed`. Derived from `tasks`; no action writes it.
## - `filter`, `inputText` — local state, written by `setFilter` and
##   `setInputText` (and `inputText` cleared when an added task is saved).
##   A View's submit calls `submitDraft`, and shows `inputText`.
## - `visible`, `activeTotal`, `completedTotal`, `summary` — memos over
##   `tasks` and `filter` (also read through `visibleTasks`, `activeCount`,
##   `completedCount`).
## - `pendingOps` — how many writes are in flight; `lastError` — the
##   message of the last write that failed, `none` once a later write
##   succeeds or `dismissError` is called. Both are written in one place,
##   `services/tracked_writes` (its `trackWrite`, which `write` below
##   calls, and `dismissWriteError`).
## - `readiness` — readiness marks (`isonim/services/readiness`) of each
##   load: `tasks:first` and `tasks`, in milliseconds since the load
##   began. The list arrives in one answer, so both are marked together.
##   A load starts at construction and on `reload`; the quiet re-reads
##   after writes are not loads and mark nothing new.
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
import std/strutils

import isonim/viewmodel
import isonim/core/[signals, computation, batch]
import isonim/services/[async_value, readiness]
import services/[tracked_writes, load_state]

import task_app/core/services
import task_app/core/standin

export services, standin, options, viewmodel, signals, computation,
  async_value, load_state, readiness

type
  FilterMode* {.pure.} = enum
    fmAll = "All"
    fmActive = "Active"
    fmCompleted = "Completed"

  TaskListState* = LoadState
    ## Where the task list is (`services/load_state`): while `loading`,
    ## `tasks.val` is empty and `tasks.read` waits; a failed read's
    ## message is `tasks.error`.

  TaskAppVM* = ref object of ViewModel
    services: TaskServices
    tasks*: AsyncValue[seq[Task]]
    listState*: Memo[TaskListState]
    filter*: Signal[FilterMode]
    inputText*: Signal[string]
    pendingOps*: Signal[int]
      ## Writes in flight. Written only by `trackWrite`.
    lastError*: Signal[Option[string]]
      ## The last failed write's message. Written only by
      ## `services/tracked_writes`.
    visible*: Memo[seq[Task]]
      ## The tasks the filter shows, in list order.
    activeTotal*: Memo[int]
      ## How many tasks are not completed.
    completedTotal*: Memo[int]
      ## How many tasks are completed.
    summary*: Memo[string]
      ## The list's summary line, "N of M remaining".
    readiness*: ReadinessMarks
      ## Element "tasks", one load at construction and per `reload`.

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
      readiness: newReadinessMarks("task:"),
      disposeProc: dispose)
    # The first load starts with the read below.
    vm.readiness.beginLoad()
    # The list has no parameter: one question, asked again by `refresh`.
    vm.tasks = createAsync(
      proc(): bool = true,
      proc(all: bool): PlatformFuture[seq[Task]] = services.loadTasks(),
      marks = vm.readiness, element = "tasks")
    vm.listState = createMemo(proc(): TaskListState = vm.tasks.loadState)
    # Derived once per change, however many effects read them; a reader
    # re-runs only when the derived value itself changes.
    vm.visible = createMemo(proc(): seq[Task] =
      let f = vm.filter.val
      for t in vm.tasks.val:
        case f
        of fmAll: result.add t
        of fmActive:
          if not t.completed: result.add t
        of fmCompleted:
          if t.completed: result.add t)
    vm.activeTotal = createMemo(proc(): int =
      for t in vm.tasks.val:
        if not t.completed: inc result)
    vm.completedTotal = createMemo(proc(): int =
      vm.tasks.val.len - vm.activeTotal.val)
    vm.summary = createMemo(proc(): string =
      $vm.activeTotal.val & " of " & $vm.tasks.val.len & " remaining")
    vm

proc newTaskAppVM*(store: TaskStore; filter = fmAll;
                   draft = ""): TaskAppVM =
  ## A ViewModel over the real task service (`real_service`) over
  ## `store`: what the demo apps' entry points run. The service answers on
  ## the next turn of the event loop.
  newTaskAppVM(newTaskService(store), filter, draft)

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
  ## Run one write (`services/tracked_writes`): `pendingOps` counts it until
  ## it settles; then, in one batch, an answer clears `lastError`, runs
  ## `answered` and reads the list again quietly, and a failure sets
  ## `lastError`. After dispose it writes nothing.
  trackWrite(vm, vm.pendingOps, vm.lastError, call,
    proc(value: T) =
      if answered != nil: answered(value)
      vm.tasks.refresh())

# ----------------------------------------------------------------------------
# Actions (change the VM through these — never write its signals from
# outside the VM module).
# ----------------------------------------------------------------------------

proc addTask*(vm: TaskAppVM; name: string) =
  ## Append a new task with the given name, without its surrounding
  ## whitespace. Empty / whitespace-only names are ignored. Once it is
  ## saved, `inputText` is cleared and the list is read again. On failure,
  ## `lastError` is set, and the list and `inputText` are unchanged.
  let trimmed = name.strip()
  if trimmed.len == 0: return
  let task = Task(id: 0, name: trimmed, completed: false)
  vm.write(proc(): PlatformFuture[Task] = vm.services.saveTask(task),
    proc(saved: Task) = vm.inputText.val = "")

proc submitDraft*(vm: TaskAppVM) =
  ## Add the draft (`inputText`) as a task: what a View's submit does.
  ## The draft stays in `inputText` until the task is saved, so a failed
  ## save keeps what the user typed. A whitespace-only draft sends nothing.
  vm.addTask(untrack(proc(): string = vm.inputText.val))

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

proc dismissError*(vm: TaskAppVM) =
  ## The user has read the failed write's message: `lastError` becomes
  ## `none` (a View's Dismiss).
  dismissWriteError(vm.lastError)

proc refreshTasks*(vm: TaskAppVM) =
  ## Read the list again, quietly: the current list stays shown until the
  ## new one arrives.
  vm.tasks.refresh()

proc reload*(vm: TaskAppVM) =
  ## Load the list again as a new load (a View's Retry): the readiness
  ## marks start over, and the list shown, if any, stays until the answer.
  vm.readiness.beginLoad()
  vm.tasks.refresh()

# ----------------------------------------------------------------------------
# Derived state (read-only views over the list and the filter).
# ----------------------------------------------------------------------------

proc visibleTasks*(vm: TaskAppVM): seq[Task] =
  ## The subset of tasks matching the current filter (`visible`). A
  ## `createRenderEffect` calling it re-runs when that subset changes.
  vm.visible.val

proc activeCount*(vm: TaskAppVM): int =
  vm.activeTotal.val

proc completedCount*(vm: TaskAppVM): int =
  vm.completedTotal.val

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
