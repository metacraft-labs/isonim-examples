## The trees the settings app's web leaves and shell produce, in every
## editor state, compared with the recorded ones
## (`tests/leaf_trees/settings_web.txt`).
##
## For each editor state the screen part it shows (the whole shell, one
## group or one item) is built on `MockRenderer` over the state's
## ViewModel: while the values are still the catalog's defaults, once the
## first load has ended, and, where the state has one, after an
## interaction (a group switch, a save that fails). Every tag, attribute,
## style, text and listener of every tree must be the recorded one, so a
## change to how the leaves are written is shown to leave the trees
## alone. The goldens were recorded from the leaves as they were before
## they were written with the `ui` DSL.
##
## No mocks: the ViewModel runs over the stand-in behind the network
## simulator, on fake time.

import std/[strutils, unittest]

import nim_everywhere
import nim_everywhere/async_compat

import isonim/core/owner
import isonim/viewmodel

import settings_app/main_web
import settings_app/editor_states
import ./helpers/tree_dump

proc settle(ctx: FakeAsyncContext) =
  ## Long enough for the slowest profile's answer (slow 3G).
  for _ in 0 ..< 60:
    ctx.advance(500)
    ctx.runPending()
    drainPlatformCallbacks()

proc renderPart(r: MockRenderer; vm: SettingsVM;
                state: SettingsEditorState): MockNode =
  ## The part of the screen a story shows, as `editor/settings_mount.nim`
  ## builds it.
  case state.part
  of SettingsViewPart.app: renderSettingsShell(r, vm)
  of SettingsViewPart.group:
    let g = vm.catalog.findGroup(state.target)
    renderSettingsGroup(r, vm, g)
  of SettingsViewPart.item:
    let it = vm.catalog.findItem(state.target)
    case it.kind
    of sikToggle: renderToggleItem(r, vm, it)
    of sikNumber: renderNumberItem(r, vm, it)
    of sikChoice: renderChoiceItem(r, vm, it)

proc recordStates(): TreeRecord =
  var rec: TreeRecord
  for each in settingsEditorStates():
    let state = each
    let ctx = newFakeAsyncContext()
    ctx.install()
    let id = state.group & " / " & state.name
    createRoot proc(disposeRoot: proc()) =
      let vm = newSettingsVMFor(state)
      let r = MockRenderer()
      let root = renderPart(r, vm, state)
      rec.add id & " / before the values", root
      settle(ctx)
      rec.add id & " / settled", root
      if state.part == SettingsViewPart.app:
        if state.name == "Preferences":
          discard vm.setActiveGroup("notifications")
          settle(ctx)
          rec.add id & " / notifications group", root
        if state.name.startsWith("Save fails"):
          let box = findFirst(root, "input", "type", "checkbox")
          doAssert box != nil
          box.fireEvent("click")
          settle(ctx)
          rec.add id & " / after a failed save", root
          vm.dismissError()
          settle(ctx)
          rec.add id & " / dismissed", root
      vm.dispose()
      disposeRoot()
    ctx.uninstall()
  rec

suite "settings web leaf trees":
  test "every state's trees are the recorded ones":
    let rec = recordStates()
    check rec.count >= settingsEditorStates().len * 2
    let difference = compareWithGolden(rec, "settings_web")
    if difference.len > 0: checkpoint difference
    check difference.len == 0

  test "the comparison sees a changed style, attribute or listener":
    # A tree that differs from another by one style, one attribute or one
    # listener has a different text form, so the comparison above cannot
    # pass over such a change.
    let r = MockRenderer()
    let a = r.createElement("div")
    let before = dumpTree(a)
    r.setStyle(a, "gap", "12px")
    let withStyle = dumpTree(a)
    check withStyle != before
    r.setAttribute(a, "class", "x")
    let withAttr = dumpTree(a)
    check withAttr != withStyle
    r.addEventListener(a, "click", proc() = discard)
    check dumpTree(a) != withAttr
    check firstDifference(withStyle, withAttr).len > 0
