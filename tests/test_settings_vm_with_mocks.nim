## The settings app's ViewModel over injected services: what it asks the
## services, when, and what reaches the screen — including the answers it
## must not show.
##
## MOCK POLICY (workspace rule: every mock justified in the header). One
## recording mock of `SettingsServices`, `ScriptedSettings`: every call is
## recorded, and its answer is a real future (`Deferred`) that the test
## settles by hand, in the order the case needs. The cases are about
## ordering — an answer that arrives after a newer read, writes answered
## out of order while the values are being read again, an answer after
## dispose — which a store behind a network cannot be made to produce on
## cue. The ViewModel, its async value, signals, effects and owner are the
## real ones; the real service and the stand-in are covered by
## `test_settings_app_async_vm`, `test_settings_vm_round_trip` and
## `test_settings_editor_states`.
##
## Every case runs on a `FakeAsyncContext`, so nothing waits on a real
## clock; the clock never moves here, because every answer arrives when
## the test settles it.

import std/[json, options, tables, unittest]

import nim_everywhere
import nim_everywhere/async_compat

import isonim/core/owner
import isonim/services/deferred
import settings_app/core/vm
import settings_app/core/demo_catalog

type
  ScriptedSettings = ref object
    calls: seq[string]                ## "load", "save <id> <json>"
    loads: seq[Deferred[SettingsValues]]
    saves: seq[Deferred[JsonNode]]
    raiseOnSave: bool

proc services(m: ScriptedSettings): SettingsServices =
  SettingsServices(
    loadSettings: proc(): PlatformFuture[SettingsValues] =
      m.calls.add "load"
      let d = newDeferred[SettingsValues]()
      m.loads.add d
      d.future,
    saveSetting: proc(id: string; value: JsonNode): PlatformFuture[JsonNode] =
      if m.raiseOnSave:
        raise newException(IOError, "the connection is closed")
      m.calls.add "save " & id & " " & $value
      let d = newDeferred[JsonNode]()
      m.saves.add d
      d.future)

proc turn() =
  ## Run the event loop's turn that delivers settled futures' callbacks.
  drainPlatformCallbacks()

let catalog = buildDemoSettingsCatalog()

proc withDark(dark: bool; font = 14): SettingsValues =
  result = catalog.defaultValues
  result.toggles["appearance.dark_mode"] = dark
  result.numbers["appearance.font_size"] = font

suite "SettingsVM over injected services":
  var ctx: FakeAsyncContext
  setup:
    ctx = newFakeAsyncContext()
    ctx.install()
  teardown:
    ctx.uninstall()

  test "the ViewModel reaches the store only through its services":
    let m = ScriptedSettings()
    let vm = newSettingsVM(m.services, catalog)
    check m.calls == @["load"]
    m.loads[0].resolve(withDark(false)); turn()
    check vm.valuesState.val == SettingsLoadState.ready

    check vm.setToggle("appearance.dark_mode", true)
    check m.calls[^1] == "save appearance.dark_mode true"
    m.saves[0].resolve(%true); turn()
    # The saved write reads the values again.
    check m.calls[^1] == "load"
    m.loads[1].resolve(withDark(true)); turn()
    check vm.toggleValue("appearance.dark_mode")

    check vm.setNumber("appearance.font_size", 99)
    check m.calls[^1] == "save appearance.font_size 32"   # clamped
    check vm.setChoice("appearance.theme", "Solarized")
    check m.calls[^1] == "save appearance.theme \"Solarized\""
    let before = m.calls.len
    # Rejected before any call: an unknown option, an unknown id, a kind
    # mismatch; and the group is local state.
    check not vm.setChoice("appearance.theme", "Neon")
    check not vm.setToggle("appearance.nope", true)
    check not vm.setToggle("appearance.font_size", true)
    check vm.setActiveGroup("editor")
    check m.calls.len == before
    check vm.pendingOps.val == 2
    vm.dispose()

  test "typed number text is parsed, refused or clamped by the ViewModel":
    let m = ScriptedSettings()
    let vm = newSettingsVM(m.services, catalog)
    m.loads[0].resolve(withDark(false)); turn()
    let before = m.calls.len
    # Not integers: nothing is sent.
    for text in ["", "  ", "abc", "1x", "+", "-", "1.5",
                 "99999999999999999999999"]:
      check not vm.submitNumberText("appearance.font_size", text)
    # An integer for an item that is not a number: nothing is sent.
    check not vm.submitNumberText("appearance.dark_mode", "12")
    check not vm.submitNumberText("appearance.nope", "12")
    check m.calls.len == before
    # Above the maximum: clamped, sent once.
    check vm.submitNumberText("appearance.font_size", " 99 ")
    check m.calls.len == before + 1
    check m.calls[^1] == "save appearance.font_size 32"
    # A sign is accepted; below the minimum clamps to it.
    check vm.submitNumberText("appearance.font_size", "+18")
    check m.calls[^1] == "save appearance.font_size 18"
    check vm.submitNumberText("appearance.font_size", "-3")
    check m.calls[^1] == "save appearance.font_size 10"
    check m.calls.len == before + 3
    vm.dispose()

  test "a number field accepts only an integer in the making":
    for text in ["", "7", "-", "+", "-12", "+0", "0042"]:
      check isNumberDraft(text) == (text notin ["-", "+"])
    for text in ["a", "1a", "1 ", " 1", "--1", "1-", "1.0"]:
      check not isNumberDraft(text)

  test "the defaults show until the first answer":
    let m = ScriptedSettings()
    let vm = newSettingsVM(m.services, catalog, activeGroup = "notifications")
    check vm.activeGroupId.val == "notifications"
    check vm.valuesState.val == SettingsLoadState.loading
    check vm.loading
    check vm.toggleValue("editor.tabs_to_spaces") == true
    check vm.numberValue("notifications.poll_interval_ms") == 5000
    m.loads[0].resolve(withDark(true, font = 20)); turn()
    check vm.valuesState.val == SettingsLoadState.ready
    check not vm.loading
    check vm.toggleValue("appearance.dark_mode")
    check vm.numberValue("appearance.font_size") == 20
    vm.dispose()

  test "a read replaced by a newer one never shows its late answer":
    let m = ScriptedSettings()
    let vm = newSettingsVM(m.services, catalog)
    vm.refreshSnapshot()
    check m.loads.len == 2
    # The newer read answers first, the replaced one after it.
    m.loads[1].resolve(withDark(true)); turn()
    check vm.toggleValue("appearance.dark_mode")
    m.loads[0].resolve(withDark(false)); turn()
    check vm.toggleValue("appearance.dark_mode")
    check vm.valuesState.val == SettingsLoadState.ready
    vm.dispose()

  test "a settled write changes the screen in one frame":
    let m = ScriptedSettings()
    let vm = newSettingsVM(m.services, catalog)
    m.loads[0].resolve(withDark(false)); turn()
    discard vm.setToggle("appearance.dark_mode", true)
    m.saves[0].reject("disk full"); turn()
    check vm.lastError.val == some("disk full")
    var seen: seq[(int, bool)]
    createRoot proc(dispose: proc()) =
      createRenderEffect proc() =
        seen.add (vm.pendingOps.val, vm.lastError.val.isSome)
    discard vm.setToggle("appearance.dark_mode", true)
    m.saves[1].resolve(%true); turn()
    # One frame per change: the write starting, the write settled.
    check seen == @[(0, true), (1, true), (0, false)]
    vm.dispose()

  test "writes run side by side; each settles on its own":
    let m = ScriptedSettings()
    let vm = newSettingsVM(m.services, catalog)
    m.loads[0].resolve(withDark(false)); turn()
    vm.resetDefaults()
    let n = m.saves.len
    check n == 9
    check vm.pendingOps.val == 9
    # Answered out of order; one fails, a later one succeeds.
    m.saves[8].resolve(%5000); turn()
    check vm.pendingOps.val == 8
    m.saves[0].reject("busy"); turn()
    check vm.lastError.val == some("busy")
    for i in 1 .. 7:
      m.saves[i].resolve(%true); turn()
    check vm.pendingOps.val == 0
    check vm.lastError.val.isNone
    # Every answered write read the values again; the newest read wins.
    check m.loads.len == 1 + 8
    vm.dispose()

  test "after dispose no answer changes the ViewModel":
    let m = ScriptedSettings()
    let vm = newSettingsVM(m.services, catalog)
    m.loads[0].resolve(withDark(false)); turn()
    discard vm.setToggle("appearance.dark_mode", true)
    vm.refreshSnapshot()
    vm.dispose()
    m.saves[0].resolve(%true); turn()
    m.loads[1].resolve(withDark(true)); turn()
    check vm.pendingOps.val == 1
    check vm.lastError.val.isNone
    check not vm.toggleValue("appearance.dark_mode")
    # The saved write did not read the values again.
    check m.loads.len == 2

  test "a service that raises fails the write, not the screen":
    let m = ScriptedSettings(raiseOnSave: true)
    let vm = newSettingsVM(m.services, catalog)
    m.loads[0].resolve(withDark(false)); turn()
    check vm.setToggle("appearance.dark_mode", true)
    check vm.pendingOps.val == 0
    check vm.lastError.val == some("the connection is closed")
    check vm.valuesState.val == SettingsLoadState.ready
    check not vm.toggleValue("appearance.dark_mode")
    vm.dispose()

  test "a failed read shows failed with the defaults; reading again recovers":
    let m = ScriptedSettings()
    let vm = newSettingsVM(m.services, catalog)
    m.loads[0].reject("offline"); turn()
    check vm.valuesState.val == SettingsLoadState.failed
    check vm.values.error == "offline"
    check not vm.loading
    check vm.numberValue("appearance.font_size") == 14
    vm.refreshSnapshot()
    check vm.loading
    m.loads[1].resolve(withDark(true)); turn()
    check vm.valuesState.val == SettingsLoadState.ready
    check vm.toggleValue("appearance.dark_mode")
    vm.dispose()
