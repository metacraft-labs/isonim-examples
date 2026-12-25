## The settings app's editor states: each is the stand-in with parameters
## and a network profile, opens on its group, reaches its expected state
## with its stored values, keeps every control working, and is reachable
## in the examples editor as a mounted story and in the native launchers'
## story dispatch.
##
## No mocks: the ViewModel runs over the stand-in (the real settings
## service over a fixture store) behind the network simulator, on fake
## time.

import std/[json, options, strutils, tables, unittest]

import nim_everywhere
import nim_everywhere/async_compat

import isonim/editor/types
import settings_app/editor_states as settings_states
import settings_app/core/story_ids as settings_ids
import editor/stories
import editor/workspace as demo_workspace
import editor/backends/story_dispatch_demo
import ./helpers/conversation_drive

proc stored(state: SettingsEditorState): SettingsValues =
  ## What the state's store holds: the defaults, then the overrides.
  state.params.fixtureStore.values

suite "settings editor states":
  test "every state's ViewModel opens on its group and first load":
    for state in settingsEditorStates():
      checkpoint state.group & " / " & state.name
      let ctx = newFakeAsyncContext()
      ctx.install()
      let vm = newSettingsVMFor(state)
      check vm.valuesState.val == SettingsLoadState.loading
      check vm.activeGroupId.val == state.activeGroup
      # The catalog's defaults show until the values arrive.
      check vm.values.val == state.params.catalog.defaultValues
      discard ctx.stepUntil(30_000, proc(): bool =
        vm.valuesState.val != SettingsLoadState.loading)
      check vm.valuesState.val == state.expected
      if state.expected == SettingsLoadState.ready:
        check vm.values.val == state.stored
      else:
        check vm.values.val == state.params.catalog.defaultValues
      case state.part
      of SettingsViewPart.group: check state.params.catalog.hasGroup(state.target)
      of SettingsViewPart.item: check state.params.catalog.hasItem(state.target)
      of SettingsViewPart.app: check state.target == ""
      vm.dispose()
      ctx.uninstall()

  test "each item story shows its item's stored value":
    proc valueOf(group, name, id: string): JsonNode =
      var state: SettingsEditorState
      doAssert findSettingsEditorState(group, name, state)
      let ctx = newFakeAsyncContext()
      ctx.install()
      defer: ctx.uninstall()
      let vm = newSettingsVMFor(state)
      discard ctx.stepUntil(5000, proc(): bool = not vm.loading)
      result = vm.itemValue(id)
      vm.dispose()
    check valueOf(SettingsToggleItemGroup, "Off", "appearance.dark_mode") == %false
    check valueOf(SettingsToggleItemGroup, "On", "appearance.dark_mode") == %true
    check valueOf(SettingsChoiceItemGroup, "Default", "appearance.theme") == %"Default"
    check valueOf(SettingsChoiceItemGroup, "Alternate", "appearance.theme") == %"Solarized"
    check valueOf(SettingsNumberItemGroup, "Default", "appearance.font_size") == %14
    check valueOf(SettingsNumberItemGroup, "Clamped", "appearance.font_size") == %10

  test "the network profile shapes the first load, not the stand-in":
    var took: seq[int]
    for name in ["Preferences", "Customised (slow 3G)"]:
      var state: SettingsEditorState
      check findSettingsEditorState(SettingsPagesGroup, name, state)
      let ctx = newFakeAsyncContext()
      ctx.install()
      let vm = newSettingsVMFor(state)
      took.add ctx.stepUntil(30_000, proc(): bool =
        vm.valuesState.val == SettingsLoadState.ready)
      check vm.values.val == state.stored
      vm.dispose()
      ctx.uninstall()
    check took[0] < took[1]

  test "readiness: the values are marked complete when their answer arrives":
    # The catalog's defaults shown meanwhile are a placeholder, not real
    # data: only the answer is marked, first and complete at once, one
    # response after the load began (latency, the seeded jitter draw, the
    # payload's transfer).
    for state in settingsEditorStates():
      checkpoint state.group & " / " & state.name
      let ctx = newFakeAsyncContext()
      ctx.install()
      let vm = newSettingsVMFor(state)
      check vm.readiness.loads == 1
      check vm.readiness.marks.val.len == 0
      discard ctx.stepUntil(30_000, proc(): bool =
        vm.valuesState.val != SettingsLoadState.loading)
      if state.expected == SettingsLoadState.ready:
        let expected = newNetworkSimulator(state.profile, 1).
          responseDelayMs(state.stored.wireSize)
        check vm.readiness.completeAt("values") == expected
        check vm.readiness.firstAt("values") == expected
        check vm.readiness.marks.val.len == 2
      else:
        check not vm.readiness.has("values")
        check not vm.readiness.has("values:first")
      vm.dispose()
      ctx.uninstall()

  test "readiness: a slower connection marks the values later":
    proc completeAt(name: string): int64 =
      var state: SettingsEditorState
      doAssert findSettingsEditorState(SettingsPagesGroup, name, state)
      let ctx = newFakeAsyncContext()
      ctx.install()
      defer: ctx.uninstall()
      let vm = newSettingsVMFor(state)
      discard ctx.stepUntil(30_000, proc(): bool =
        vm.valuesState.val == SettingsLoadState.ready)
      result = vm.readiness.completeAt("values")
      vm.dispose()
    let instant = completeAt("Preferences")
    let fourG = completeAt("Save fails (4G)")
    let slow = completeAt("Customised (slow 3G)")
    check instant == 0
    check instant < fourG
    check fourG < slow

  test "readiness: a write's quiet re-read is not a new load":
    var state: SettingsEditorState
    check findSettingsEditorState(SettingsPagesGroup, "Customised (slow 3G)",
                                  state)
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let vm = newSettingsVMFor(state)
    proc settled(): bool = vm.pendingOps.val == 0 and not vm.loading
    discard ctx.stepUntil(30_000, settled)
    let first = vm.readiness.completeAt("values")
    check first >= Slow3GNetwork.latencyMs
    check vm.setToggle("appearance.dark_mode", false)
    discard ctx.stepUntil(30_000, settled)
    check vm.readiness.loads == 1
    check vm.readiness.completeAt("values") == first
    vm.dispose()

  test "readiness: reload starts a new load and marks it again":
    var state: SettingsEditorState
    check findSettingsEditorState(SettingsPagesGroup, "Save fails (4G)", state)
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let vm = newSettingsVMFor(state)
    discard ctx.stepUntil(5000, proc(): bool = not vm.loading)
    check vm.readiness.has("values")
    vm.reload()
    check vm.readiness.loads == 2
    check vm.readiness.marks.val.len == 0
    check vm.valuesState.val == SettingsLoadState.refreshing
    let took = ctx.stepUntil(5000, proc(): bool = not vm.loading)
    check vm.valuesState.val == SettingsLoadState.ready
    check vm.readiness.completeAt("values") == took
    check took >= FourGNetwork.latencyMs
    vm.dispose()

  test "readiness: Retry after a failed load reads the values again":
    var state: SettingsEditorState
    check findSettingsEditorState(SettingsPagesGroup, "Load fails (4G)", state)
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let vm = newSettingsVMFor(state)
    discard ctx.stepUntil(5000, proc(): bool = not vm.loading)
    check vm.valuesState.val == SettingsLoadState.failed
    vm.reload()
    check vm.loading
    check vm.readiness.loads == 2
    discard ctx.stepUntil(5000, proc(): bool = not vm.loading)
    check vm.valuesState.val == SettingsLoadState.failed
    check vm.readiness.marks.val.len == 0
    vm.dispose()

  test "every control works in a state, over the stand-in's own store":
    var state: SettingsEditorState
    check findSettingsEditorState(SettingsPagesGroup, "Preferences", state)
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let vm = newSettingsVMFor(state)
    proc settled(): bool = vm.pendingOps.val == 0 and not vm.loading
    discard ctx.stepUntil(5000, settled)
    check vm.setToggle("appearance.dark_mode", true)
    check vm.setNumber("appearance.font_size", 3)
    check vm.setChoice("editor.line_endings", "CRLF")
    discard ctx.stepUntil(5000, settled)
    check vm.toggleValue("appearance.dark_mode")
    check vm.numberValue("appearance.font_size") == 10
    check vm.choiceValue("editor.line_endings") == "CRLF"
    check vm.setActiveGroup("notifications")
    vm.resetDefaults()
    discard ctx.stepUntil(5000, settled)
    check vm.values.val == state.params.catalog.defaultValues
    check vm.lastError.val.isNone
    vm.dispose()

  test "a write in the failing-save state reports the failure":
    var state: SettingsEditorState
    check findSettingsEditorState(SettingsPagesGroup, "Save fails (4G)", state)
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let vm = newSettingsVMFor(state)
    discard ctx.stepUntil(5000, proc(): bool =
      vm.valuesState.val == SettingsLoadState.ready)
    check vm.setToggle("appearance.dark_mode", true)
    discard ctx.stepUntil(5000, proc(): bool = vm.pendingOps.val == 0)
    check vm.lastError.val.get == settings_states.DefaultFailure
    check not vm.toggleValue("appearance.dark_mode")
    vm.dispose()

  test "two states never share data":
    var state: SettingsEditorState
    check findSettingsEditorState(SettingsPagesGroup, "Preferences", state)
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let a = newSettingsVMFor(state)
    let b = newSettingsVMFor(state)
    discard ctx.stepUntil(5000, proc(): bool =
      not a.loading and not b.loading)
    check a.setToggle("appearance.dark_mode", true)
    discard ctx.stepUntil(5000, proc(): bool =
      a.pendingOps.val == 0 and not a.loading)
    b.refreshSnapshot()
    discard ctx.stepUntil(5000, proc(): bool = not b.loading)
    check a.toggleValue("appearance.dark_mode")
    check not b.toggleValue("appearance.dark_mode")
    a.dispose()
    b.dispose()

  test "the editor catalog lists every state as a mounted story":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let ws = newDemoEditorWorkspace()
    var listed: seq[string]
    for g in ws.storyGroups:
      if g.name in SettingsStoryGroups:
        for item in g.items: listed.add g.name & " / " & item.name
    check listed.len == settingsEditorStates().len
    for state in settingsEditorStates():
      checkpoint state.name
      check state.group & " / " & state.name in listed
      let kind = if state.group == SettingsPagesGroup: skPage else: skComponent
      let preview = ws.previewHook(StoryRef(group: state.group,
        name: state.name, kind: kind), pbWeb)
      check preview.status == ppsRendered
      check "data-mounted-story=\"true\"" in preview.documentHtml
      check ".settings-item" in preview.documentHtml   # the app's styles
      check preview.metadata.sourceFile == sourceFileFor(state.group,
        state.name, kind)

  test "the native launchers' dispatch shows a story's stored values":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let vm = newLauncherSettingsVM()
    check vm.activeGroupId.val == "appearance"
    check not vm.toggleValue("appearance.dark_mode")
    applySettingsStory(vm, settings_ids.SettingsAppToggleItemOn)
    check vm.toggleValue("appearance.dark_mode")
    applySettingsStory(vm, settings_ids.SettingsAppChoiceItemAlternate)
    check vm.choiceValue("appearance.theme") == "Solarized"
    check not vm.toggleValue("appearance.dark_mode")
    applySettingsStory(vm, settings_ids.SettingsAppNumberItemClamped)
    check vm.numberValue("appearance.font_size") == 10
    applySettingsStory(vm, settings_ids.SettingsAppGroupEditor)
    check vm.activeGroupId.val == "editor"
    applySettingsStory(vm, settings_ids.SettingsAppGroupNotifications)
    check vm.activeGroupId.val == "notifications"
    check vm.numberValue("appearance.font_size") == 14
    # A story without a state keeps the current one.
    applySettingsStory(vm, settings_ids.SettingsAppFlowTogglesDark)
    check vm.activeGroupId.val == "notifications"
    vm.dispose()

  test "the native launchers' dispatch applies a story's failures and network":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let vm = newLauncherSettingsVM()
    applySettingsStory(vm, SettingsPagesGroup & " / Load fails (4G)")
    discard ctx.stepUntil(5000, proc(): bool = not vm.loading)
    check vm.valuesState.val == SettingsLoadState.failed
    check vm.values.error == settings_states.DefaultFailure

    applySettingsStory(vm, SettingsPagesGroup & " / Save fails (4G)")
    discard ctx.stepUntil(5000, proc(): bool = not vm.loading)
    check vm.valuesState.val == SettingsLoadState.ready
    check vm.setToggle("appearance.dark_mode", true)
    discard ctx.stepUntil(5000, proc(): bool = vm.pendingOps.val == 0)
    check vm.lastError.val == some(settings_states.DefaultFailure)
    check not vm.toggleValue("appearance.dark_mode")

    applySettingsStory(vm, SettingsPagesGroup & " / Customised (slow 3G)")
    # Behind the slow connection the answer is not there after one turn.
    check vm.loading
    let took = ctx.stepUntil(30_000, proc(): bool = not vm.loading)
    check took > 0
    check vm.valuesState.val == SettingsLoadState.ready
    check vm.toggleValue("appearance.dark_mode")
    check vm.choiceValue("appearance.theme") == "Dracula"
    vm.dispose()
