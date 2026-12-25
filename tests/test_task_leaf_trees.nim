## The trees the task app's web leaves produce, in every editor state,
## compared with the recorded ones (`tests/leaf_trees/task_web.txt`).
##
## For each editor state the screen part it shows (the whole screen or one
## component) is built on `MockRenderer` over the state's ViewModel: while
## the list is loading, once the first load has ended, and, where the state
## has one, after interactions (a filter change, a toggle, a draft, a save
## that fails). Every tag, attribute, style, text and listener of every
## tree must be the recorded one, so a change to how the leaves are written
## is shown to leave the trees alone. The goldens were recorded from the
## leaves as they were before their styles were written as DSL attributes.
##
## "Large (4G)" is left out: its 500 rows have the shape of the rows the
## other states show, and its tree would make the golden file 500 rows
## longer for nothing.
##
## No mocks: the ViewModel runs over the stand-in behind the network
## simulator, on fake time.

import std/[strutils, unittest]

import nim_everywhere
import nim_everywhere/async_compat

import isonim/core/owner
import isonim/viewmodel

import task_app/main_web
import task_app/editor_states
import ./helpers/tree_dump

proc settle(ctx: FakeAsyncContext) =
  ## Long enough for the slowest profile's answer (slow 3G).
  for _ in 0 ..< 60:
    ctx.advance(500)
    ctx.runPending()
    drainPlatformCallbacks()

proc renderPart(r: MockRenderer; vm: TaskAppVM;
                part: TaskViewPart): MockNode =
  ## The part of the screen a story shows, as `editor/task_mount.nim`
  ## builds it.
  case part
  of TaskViewPart.app: renderTaskApp(r, vm)
  of TaskViewPart.input: taskInput(r, vm)
  of TaskViewPart.filterBar: filterBar(r, vm)
  of TaskViewPart.list: taskList(r, vm)
  of TaskViewPart.summary: summaryBar(r, vm)

proc recordStates(): TreeRecord =
  var rec: TreeRecord
  for each in taskEditorStates():
    let state = each
    if state.name.startsWith("Large"): continue
    let ctx = newFakeAsyncContext()
    ctx.install()
    let id = state.group & " / " & state.name
    createRoot proc(disposeRoot: proc()) =
      let vm = newTaskVMFor(state)
      let r = MockRenderer()
      let root = renderPart(r, vm, state.part)
      rec.add id & " / loading", root
      settle(ctx)
      rec.add id & " / settled", root
      if state.part == TaskViewPart.app and state.name == "Inbox":
        vm.setFilter(fmCompleted)
        settle(ctx)
        rec.add id & " / completed filter", root
        vm.setFilter(fmAll)
        let row = findFirst(root, "li")
        doAssert row != nil
        row.children[0].fireEvent("click")
        settle(ctx)
        rec.add id & " / first task toggled", root
        vm.setInputText("buy milk")
        settle(ctx)
        rec.add id & " / with a draft", root
      if state.part == TaskViewPart.app and state.name.startsWith("Save fails"):
        let row = findFirst(root, "li")
        doAssert row != nil
        row.children[2].fireEvent("click")
        settle(ctx)
        rec.add id & " / after a failed remove", root
        vm.dismissError()
        settle(ctx)
        rec.add id & " / dismissed", root
      forgetLeaves(vm)
      vm.dispose()
      disposeRoot()
    ctx.uninstall()
  rec

suite "task web leaf trees":
  test "every state's trees are the recorded ones":
    let rec = recordStates()
    check rec.count >= (taskEditorStates().len - 1) * 2
    let difference = compareWithGolden(rec, "task_web")
    if difference.len > 0: checkpoint difference
    check difference.len == 0
