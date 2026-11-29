## task_app/core/real_service.nim — the task app's own service logic.
##
## Tasks live in a `TaskStore`; `newTaskService` answers the operations of
## `TaskServices` over it. This is what the product runs (with the store
## backed by its database) and what tests and the stand-in run over a
## store filled with fixture data.
##
## The service has no latency of its own: each answer is settled before
## the operation returns and is delivered on the next turn of the event
## loop, as any future's callbacks are. Delays belong to the connection,
## not to the store, so a slower network is simulated by wrapping the
## services in `network_services.withNetwork`.

import isonim/services/deferred

import ./services

export services

type
  TaskStore* = ref object
    ## The tasks, in insertion order, and the next id to assign.
    tasks*: seq[Task]
    nextTaskId*: int

proc newTaskStore*(): TaskStore =
  TaskStore(nextTaskId: 1)

proc allocTaskId*(store: TaskStore): int =
  ## A fresh id, for code that fills the store directly.
  result = store.nextTaskId
  inc store.nextTaskId

proc addTask*(store: TaskStore; name: string; completed = false): Task =
  ## Append a task with a fresh id and return it.
  result = Task(id: store.allocTaskId(), name: name, completed: completed)
  store.tasks.add result

proc find(store: TaskStore; id: int): int =
  for i, t in store.tasks:
    if t.id == id: return i
  -1

proc save*(store: TaskStore; task: Task): Task =
  ## Insert `task` with a fresh id when its id is 0, otherwise replace the
  ## task with its id (appending it when there is none).
  result = task
  if result.id == 0:
    result.id = store.allocTaskId()
  elif result.id >= store.nextTaskId:
    store.nextTaskId = result.id + 1
  let i = store.find(result.id)
  if i >= 0: store.tasks[i] = result
  else: store.tasks.add result

proc delete*(store: TaskStore; id: int): bool =
  let i = store.find(id)
  if i < 0: return false
  store.tasks.delete(i)
  true

proc clearCompleted*(store: TaskStore): int =
  var kept: seq[Task]
  for t in store.tasks:
    if not t.completed: kept.add t
  result = store.tasks.len - kept.len
  store.tasks = kept

proc answer*[T](value: T): PlatformFuture[T] =
  ## A future already settled with `value`. Its callbacks run on the next
  ## turn of the event loop (a promise's on the JS backend), so callers
  ## see the same order of events as over a network.
  let d = newDeferred[T]()
  d.resolve(value)
  d.future

proc answerError*[T](message: string): PlatformFuture[T] =
  ## A future already failed with `message`.
  let d = newDeferred[T]()
  d.reject(message)
  d.future

proc newTaskService*(store: TaskStore): TaskServices =
  ## The service the product runs, over `store`.
  TaskServices(
    loadTasks: proc(): PlatformFuture[seq[Task]] =
      # A copy: the caller cannot change the store through the answer.
      answer(store.tasks),
    saveTask: proc(task: Task): PlatformFuture[Task] =
      answer(store.save(task)),
    deleteTask: proc(id: int): PlatformFuture[bool] =
      answer(store.delete(id)),
    clearCompleted: proc(): PlatformFuture[int] =
      answer(store.clearCompleted()))
