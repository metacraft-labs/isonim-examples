## test_task_app_async_vm — strong integration test for the TaskAppVM
## async lifecycle.
##
## Drives the VM through a `FakeAsyncContext` so the full async
## pipeline (vm.addTask → saveTask → the list read again → loadTasks →
## tasks update) is exercised end to end, over the real task service and
## the network simulator (see `helpers/async_drive.nim`). Asserts the
## loading → ready transition, the pendingOps counter, and the lastError
## surface.

import std/[options, strutils, unittest]

import nim_everywhere
import nim_everywhere/async_compat

import isonim/core/signals
import task_app/core/vm
import ./helpers/async_drive

suite "TaskAppVM over the task services":

  test "initial load transitions loading to ready":
    let drv = newAsyncDriver()
    defer: drv.shutdown()
    drv.store.tasks = @[Task(id: 1, name: "one", completed: false)]
    drv.store.nextTaskId = 2
    let vm = newTaskAppVM(drv.taskServices)
    # Before the clock advances we should be pending.
    check vm.listState.val == TaskListState.loading
    check vm.tasks.val.len == 0
    drv.flush()
    check vm.listState.val == TaskListState.ready
    check vm.tasks.val.len == 1
    check vm.tasks.val[0].name == "one"

  test "addTask marks pending and resolves":
    let drv = newAsyncDriver()
    defer: drv.shutdown()
    let vm = newTaskAppVM(drv.taskServices)
    drv.flush()
    check vm.pendingOps.val == 0
    vm.addTask("foo")
    check vm.pendingOps.val == 1
    drv.flush()
    check vm.pendingOps.val == 0
    check vm.tasks.val.len == 1
    check vm.tasks.val[0].name == "foo"
    check vm.lastError.val.isNone

  test "addTask failure sets lastError, leaves tasks unchanged":
    let drv = newAsyncDriver()
    defer: drv.shutdown()
    let vm = newTaskAppVM(drv.taskServices)
    drv.flush()
    # Arm the next saveTask to fail.
    drv.scriptFailure("saveTask", times = 1)
    vm.addTask("doomed")
    check vm.pendingOps.val == 1
    drv.flush()
    check vm.pendingOps.val == 0
    check vm.lastError.val.isSome
    check "scripted failure" in vm.lastError.val.get
    check vm.tasks.val.len == 0  # unchanged

  test "addTask success clears lastError that was previously set":
    let drv = newAsyncDriver()
    defer: drv.shutdown()
    let vm = newTaskAppVM(drv.taskServices)
    drv.flush()
    drv.scriptFailure("saveTask", times = 1)
    vm.addTask("doomed"); drv.flush()
    check vm.lastError.val.isSome
    vm.addTask("survives"); drv.flush()
    check vm.lastError.val.isNone
    check vm.tasks.val.len == 1

  test "loading flag follows the list read":
    let drv = newAsyncDriver()
    defer: drv.shutdown()
    let vm = newTaskAppVM(drv.taskServices)
    check vm.loading
    drv.flush()
    check not vm.loading
    vm.addTask("hello")
    drv.flush()
    check not vm.loading

  test "multiple in-flight writes correctly track pendingOps":
    let drv = newAsyncDriver()
    defer: drv.shutdown()
    let vm = newTaskAppVM(drv.taskServices)
    drv.flush()
    # Fire 3 ops without advancing in between.
    vm.addTask("a")
    vm.addTask("b")
    vm.addTask("c")
    check vm.pendingOps.val == 3
    drv.flush()
    check vm.pendingOps.val == 0
    check vm.tasks.val.len == 3

  test "toggleTask round-trip mutates the stored task":
    let drv = newAsyncDriver()
    defer: drv.shutdown()
    let vm = newTaskAppVM(drv.taskServices)
    drv.flush()
    vm.addTask("toggleable"); drv.flush()
    let id = vm.tasks.val[0].id
    check not vm.tasks.val[0].completed
    vm.toggleTask(id); drv.flush()
    check vm.tasks.val[0].completed
    vm.toggleTask(id); drv.flush()
    check not vm.tasks.val[0].completed

  test "removeTask actually removes":
    let drv = newAsyncDriver()
    defer: drv.shutdown()
    let vm = newTaskAppVM(drv.taskServices)
    drv.flush()
    vm.addTask("a"); drv.flush()
    vm.addTask("b"); drv.flush()
    let aId = vm.tasks.val[0].id
    vm.removeTask(aId); drv.flush()
    check vm.tasks.val.len == 1
    check vm.tasks.val[0].name == "b"

  test "clearCompleted removes only completed via the async path":
    let drv = newAsyncDriver()
    defer: drv.shutdown()
    let vm = newTaskAppVM(drv.taskServices)
    drv.flush()
    vm.addTask("a"); drv.flush()
    vm.addTask("b"); drv.flush()
    vm.addTask("c"); drv.flush()
    vm.toggleTask(vm.tasks.val[0].id); drv.flush()
    vm.toggleTask(vm.tasks.val[2].id); drv.flush()
    check vm.completedCount == 2
    vm.clearCompleted(); drv.flush()
    check vm.tasks.val.len == 1
    check vm.tasks.val[0].name == "b"

  test "newTaskAppVM() zero-latency convenience overload":
    # The no-arg constructor builds a stand-in with no network delay.
    # Its answers still arrive through the event loop — which here means
    # asyncdispatch. We install a fake context and drain synchronously.
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let vm = newTaskAppVM()
    ctx.advance(0); ctx.runPending(); drainPlatformCallbacks()
    check vm.listState.val == TaskListState.ready
    vm.addTask("hi")
    ctx.advance(0); ctx.runPending(); drainPlatformCallbacks()
    ctx.advance(0); ctx.runPending(); drainPlatformCallbacks()
    check vm.tasks.val.len == 1
