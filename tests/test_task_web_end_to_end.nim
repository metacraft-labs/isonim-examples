## Web task input over `MockRenderer`: Enter in the field adds the task
## the same way a click on "Add Task" does.
##
## `task_app/core/views.nim` describes `taskInput` as "single-line text +
## Enter to submit", and the TUI leaves add the task on Enter. The web
## leaves used to listen only for a click on the button, so Enter did
## nothing. These tests mount `buildTaskApp`, type into the input, and
## dispatch `keydown` / `click` through the mock renderer.

import std/unittest

import task_app/main_web
import ./helpers/async_drive
import ./helpers/tree_dump

proc addButton(root: MockNode): MockNode =
  ## The "Add Task" button in the mounted tree.
  result = findFirst(root, "button")
  doAssert result != nil
  doAssert result.textContent == "Add Task"

proc setInput(r: MockRenderer; input: MockNode; text: string) =
  r.setAttribute(input, "value", text)

proc pressKey(input: MockNode; key: string) =
  input.fireEventWith("keydown", MockEvent(`type`: "keydown", key: key,
    target: input, currentTarget: input))

proc inputValue(input: MockNode): string =
  input.attributes.getOrDefault("value")

proc taskNames(vm: TaskAppVM): seq[string] =
  for t in vm.visibleTasks: result.add t.name

suite "web task input: Enter submits like Add Task":
  test "Enter adds the typed task":
    let drv = newAsyncDriver()
    defer: drv.shutdown()
    let vm = newTaskAppVM(drv.taskServices)
    let r = MockRenderer()
    let root = buildTaskApp(r, vm)
    drv.flush()
    check vm.totalCount == 0

    let input = leavesFor(vm).inputNode
    check input != nil
    r.setInput(input, "buy milk")
    input.pressKey("Enter")
    drv.flush()

    check vm.totalCount == 1
    check vm.taskNames == @["buy milk"]
    check vm.inputText.val == ""
    check input.inputValue == ""
    check root.addButton.textContent == "Add Task"
    resetWebLeaves()

  test "another key does not add a task":
    let drv = newAsyncDriver()
    defer: drv.shutdown()
    let vm = newTaskAppVM(drv.taskServices)
    let r = MockRenderer()
    discard buildTaskApp(r, vm)
    drv.flush()

    let input = leavesFor(vm).inputNode
    r.setInput(input, "buy milk")
    input.pressKey("a")
    drv.flush()

    check vm.totalCount == 0
    check input.inputValue == "buy milk"
    resetWebLeaves()

  test "Enter on an empty field adds nothing, as the button does":
    let drv = newAsyncDriver()
    defer: drv.shutdown()
    let vm = newTaskAppVM(drv.taskServices)
    let r = MockRenderer()
    let root = buildTaskApp(r, vm)
    drv.flush()

    let input = leavesFor(vm).inputNode
    r.setInput(input, "")
    input.pressKey("Enter")
    drv.flush()
    check vm.totalCount == 0
    check input.inputValue == ""

    r.setInput(input, "")
    root.addButton.fireEvent("click")
    drv.flush()
    check vm.totalCount == 0
    check input.inputValue == ""
    resetWebLeaves()

  test "Enter then a click give two tasks for two texts":
    let drv = newAsyncDriver()
    defer: drv.shutdown()
    let vm = newTaskAppVM(drv.taskServices)
    let r = MockRenderer()
    let root = buildTaskApp(r, vm)
    drv.flush()

    let input = leavesFor(vm).inputNode
    r.setInput(input, "buy milk")
    input.pressKey("Enter")
    drv.flush()
    check vm.totalCount == 1
    check vm.taskNames == @["buy milk"]
    check input.inputValue == ""

    r.setInput(input, "write specs")
    root.addButton.fireEvent("click")
    drv.flush()
    check vm.totalCount == 2
    check vm.taskNames == @["buy milk", "write specs"]
    check input.inputValue == ""
    resetWebLeaves()

  test "a click on Add Task still adds the typed task":
    let drv = newAsyncDriver()
    defer: drv.shutdown()
    let vm = newTaskAppVM(drv.taskServices)
    let r = MockRenderer()
    let root = buildTaskApp(r, vm)
    drv.flush()

    let input = leavesFor(vm).inputNode
    r.setInput(input, "buy milk")
    root.addButton.fireEvent("click")
    drv.flush()

    check vm.totalCount == 1
    check vm.taskNames == @["buy milk"]
    check vm.inputText.val == ""
    check input.inputValue == ""
    resetWebLeaves()
