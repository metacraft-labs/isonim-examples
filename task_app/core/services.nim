## task_app/core/services.nim — the services the task app's ViewModel is
## given.
##
## The ViewModel calls these operations and nothing else. Which
## implementation it gets decides where it runs:
##
## - in the product: `real_service.newTaskService`, the app's own service
##   logic over its `TaskStore`;
## - in tests: the real service over a store the test fills, behind the
##   network simulator, with failures scripted by the test where it needs
##   them;
## - in the IsoNim Editor and the demo launchers: `standin.newTaskStandIn`,
##   the one stand-in implementation, tuned by parameters for each editor
##   state.
##
## Any of them can be put behind `network_services.withNetwork` to see the
## UI under a slower connection.
##
## Every write answers with a value (the stored task, whether a task was
## removed, how many were cleared) rather than with nothing, so a write
## can be put behind the network simulator, which sizes each answer, and
## so the caller learns what the store did.

import nim_everywhere/async_compat

import ./types

export types, async_compat

type
  TaskServices* = ref object
    loadTasks*: proc(): PlatformFuture[seq[Task]] {.closure.}
      ## Every task in the store, in insertion order.
    saveTask*: proc(task: Task): PlatformFuture[Task] {.closure.}
      ## Insert (`task.id == 0`, a fresh id is assigned) or replace the
      ## task with that id. Answers with the stored task.
    deleteTask*: proc(id: int): PlatformFuture[bool] {.closure.}
      ## Remove the task with `id`. Answers whether it existed; an unknown
      ## id is not an error.
    clearCompleted*: proc(): PlatformFuture[int] {.closure.}
      ## Remove every completed task. Answers how many were removed.

  TaskServiceOp* {.pure.} = enum
    ## The operations, by name — for stand-in failure switches and reports.
    load = "loadTasks"
    save = "saveTask"
    delete = "deleteTask"
    clear = "clearCompletedTasks"

# Sizes on the wire, for simulating transfer time. Rough JSON sizes: the
# text plus a fixed overhead per record.

const RecordOverhead = 24

proc wireSize*(t: Task): int = t.name.len + RecordOverhead
proc wireSize*(ts: seq[Task]): int =
  result = RecordOverhead
  for t in ts: result += t.wireSize
