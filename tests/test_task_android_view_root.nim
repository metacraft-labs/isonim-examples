## The Android host's View root for the task app: building the screen again
## disposes of the previous build, so only the current View observes the
## ViewModel, and the ViewModel survives every rebuild.
##
## The Android library (`task_app/main_android.nim`, `-d:androidGui`) runs
## only on a device; the root it keeps (`services/view_root`) is plain Nim,
## so it is tested here with the task app's web View over the mock DOM
## standing in for the Android View (both are the same shared view template
## over a renderer). No mocks: the ViewModel runs over the task stand-in.
## Every case runs on a `FakeAsyncContext`.

import std/unittest

import nim_everywhere
import nim_everywhere/async_compat

import isonim/core/computation
import isonim/testing/mock_dom

import task_app/core/vm
import task_app/main_web as web_app
import services/view_root

proc text(node: MockNode): string =
  ## The text of `node` and its descendants, in order.
  if node.kind == mnkText: return node.text
  for c in node.children: result.add text(c)

proc settle() =
  for _ in 0 ..< 3: drainPlatformCallbacks()

suite "the Android host's task View root":
  var ctx: FakeAsyncContext
  setup:
    ctx = newFakeAsyncContext()
    ctx.install()
  teardown:
    ctx.uninstall()

  test "a rebuild disposes of the previous View":
    let vm = newTaskAppVM(newTaskStandIn(taskStandInParams()))
    settle()
    let root = newViewRoot()
    var trees: seq[MockNode]
    var runs = 0
    proc build() =
      trees.add web_app.buildTaskApp(MockRenderer(), vm)
      createRenderEffect proc() =
        discard vm.tasks.val
        inc runs
    root.mount(build)
    root.mount(build)
    root.mount(build)
    check root.mounted
    check trees.len == 3
    let shownBefore = text(trees[0])
    runs = 0
    vm.setInputText("water the plants")
    vm.submitDraft()
    settle()
    check vm.totalCount == 4
    # Only the View built last observes the ViewModel.
    check runs == 1
    check text(trees[2]) != shownBefore
    check text(trees[0]) == shownBefore
    check text(trees[1]) == shownBefore
    root.dispose()
    check not root.mounted
    let shownLast = text(trees[2])
    runs = 0
    vm.removeTask(1)
    settle()
    check vm.totalCount == 3
    check runs == 0
    check text(trees[2]) == shownLast
    vm.dispose()

  test "the ViewModel outlives every rebuild":
    let vm = newTaskAppVM(newTaskStandIn(taskStandInParams()))
    let root = newViewRoot()
    var shown: seq[int]
    proc build() =
      discard web_app.buildTaskApp(MockRenderer(), vm)
      createRenderEffect proc() =
        shown.add vm.totalCount
    root.mount(build)
    settle()
    vm.addTask("water the plants")
    root.mount(build)
    # The write started before the rebuild settles after it.
    settle()
    check not vm.isDisposed
    check vm.pendingOps.val == 0
    check vm.totalCount == 4
    check shown[^1] == 4
    root.dispose()
    vm.dispose()
