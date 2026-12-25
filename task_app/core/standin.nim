## task_app/core/standin.nim — the one stand-in implementation of the task
## services, for the IsoNim Editor, the demo launchers and tests.
##
## Every editor state of the task app is this stand-in with different
## parameters: which tasks the store starts with and which operations fail.
## Nothing else differs between states, and no state reaches into the
## ViewModel.
##
## The stand-in keeps state where the product keeps it: it runs the app's
## own service logic (`real_service`) over a store filled from the
## parameters. A task added in the editor therefore shows up in the list,
## a toggled one stays toggled, and so on — every control works.
##
## The stand-in never sleeps to imitate a network: wrap it in
## `network_services.withNetwork` for that, so the same profile applies to
## every operation and every state.

import ./services
import ./real_service

export services, real_service

type
  TaskFixture* = tuple[name: string, completed: bool]

  TaskStandInParams* = object
    tasks*: seq[TaskFixture]       ## The store's tasks, in order.
    failing*: set[TaskServiceOp]   ## Operations that fail.
    failure*: string               ## The error message of a failing operation.

const
  InboxTasks*: seq[TaskFixture] = @[
    (name: "Buy groceries", completed: false),
    (name: "Walk the dog", completed: false),
    (name: "Ship the release", completed: false)]
    ## The sample inbox every demo launcher opens with.
  DefaultFailure* = "The task service is unavailable"

proc taskStandInParams*(tasks: seq[TaskFixture] = InboxTasks;
                        failing: set[TaskServiceOp] = {};
                        failure = DefaultFailure): TaskStandInParams =
  TaskStandInParams(tasks: tasks, failing: failing, failure: failure)

proc fill*(store: TaskStore; tasks: seq[TaskFixture]) =
  ## Replace the store's contents with `tasks`, numbered from 1.
  store.tasks.setLen(0)
  store.nextTaskId = 1
  for t in tasks:
    discard store.addTask(t.name, t.completed)

proc fixtureStore*(tasks: seq[TaskFixture]): TaskStore =
  result = newTaskStore()
  result.fill(tasks)

proc newTaskStandIn*(store: TaskStore; failing: set[TaskServiceOp] = {};
                     failure = DefaultFailure): TaskServices =
  ## The stand-in over `store`, with the operations in `failing` failing
  ## with `failure`. A failing operation does not touch the store.
  let inner = newTaskService(store)
  TaskServices(
    loadTasks: proc(): PlatformFuture[seq[Task]] =
      if TaskServiceOp.load in failing: answerError[seq[Task]](failure)
      else: inner.loadTasks(),
    saveTask: proc(task: Task): PlatformFuture[Task] =
      if TaskServiceOp.save in failing: answerError[Task](failure)
      else: inner.saveTask(task),
    deleteTask: proc(id: int): PlatformFuture[bool] =
      if TaskServiceOp.delete in failing: answerError[bool](failure)
      else: inner.deleteTask(id),
    clearCompleted: proc(): PlatformFuture[int] =
      if TaskServiceOp.clear in failing: answerError[int](failure)
      else: inner.clearCompleted())

proc newTaskStandIn*(p: TaskStandInParams): TaskServices =
  ## The stand-in for `p`. Each call builds a fresh store, so two editor
  ## states never share data.
  newTaskStandIn(fixtureStore(p.tasks), p.failing, p.failure)
