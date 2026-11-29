## task_app/core/network_services.nim — the task services behind a
## simulated connection.
##
## One wrapper for the whole interface: every operation goes through the
## same `NetworkSimulator`, so a profile applies uniformly to whichever
## implementation is wrapped (the stand-in in the editor, the real service
## in a test) and no implementation carries delays of its own.

import isonim/services/network

import ./services

export network, services

const
  DemoNetwork* = NetworkProfile(name: "demo", label: "Demo",
    latencyMs: 30, jitterMs: 20)
    ## The connection the demo apps assume by default: every answer arrives
    ## 30 to 50 ms after the request.

proc boolSize(v: bool): int = 8
proc intSize(v: int): int = 8

proc withNetwork*(s: TaskServices; sim: NetworkSimulator): TaskServices =
  TaskServices(
    loadTasks: proc(): PlatformFuture[seq[Task]] =
      sim.simulate[:seq[Task]]("loadTasks",
        proc(): PlatformFuture[seq[Task]] = s.loadTasks(),
        proc(v: seq[Task]): int = v.wireSize),
    saveTask: proc(task: Task): PlatformFuture[Task] =
      sim.simulate[:Task]("saveTask",
        proc(): PlatformFuture[Task] = s.saveTask(task),
        proc(v: Task): int = v.wireSize),
    deleteTask: proc(id: int): PlatformFuture[bool] =
      sim.simulate[:bool]("deleteTask",
        proc(): PlatformFuture[bool] = s.deleteTask(id), boolSize),
    clearCompleted: proc(): PlatformFuture[int] =
      sim.simulate[:int]("clearCompletedTasks",
        proc(): PlatformFuture[int] = s.clearCompleted(), intSize))

proc withNetwork*(s: TaskServices; profile: NetworkProfile;
                  seed: int64 = 1): TaskServices =
  s.withNetwork(newNetworkSimulator(profile, seed))
