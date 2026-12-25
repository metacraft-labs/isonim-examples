## Tier-2 tests of the settings screen's provisional values and failure
## display over `MockRenderer`, on fake time: while the values shown are
## the catalog's defaults (before the stored values arrive, and after a
## failed load) the controls are disabled, take no input and the pane is
## dimmed; they are enabled once the values answer; a failed load shows an
## error with Retry; a failed save shows its message in a line the user
## can dismiss.
##
## No mocks: the ViewModel runs over the stand-in (the real settings
## service over a fixture store) behind the network simulator, as the
## editor's states do. To recover from a failed load, one test replaces the
## failing stand-in's `loadSettings` with a working stand-in's over the
## same store: the service starts to answer, which is what Retry is for.

import std/[strutils, tables, unittest]

import nim_everywhere
import nim_everywhere/async_compat

import isonim/core/owner
import settings_app/main_web
import settings_app/editor_states
import ./helpers/conversation_drive

proc collect(node: MockNode; pred: proc(n: MockNode): bool;
             acc: var seq[MockNode]) =
  if pred(node): acc.add node
  for child in node.children: collect(child, pred, acc)

proc all(root: MockNode; id: string): seq[MockNode] =
  collect(root, proc(n: MockNode): bool =
    n.attributes.getOrDefault("data-testid") == id, result)

proc one(root: MockNode; id: string): MockNode =
  let found = root.all(id)
  doAssert found.len == 1, "expected one " & id & ", found " & $found.len
  found[0]

proc controls(root: MockNode): seq[MockNode] =
  ## Every input and select shown.
  collect(root, proc(n: MockNode): bool = n.tag in ["input", "select"],
    result)

proc groupSection(root: MockNode): MockNode =
  var found: seq[MockNode]
  collect(root, proc(n: MockNode): bool =
    n.tag == "section" and
      n.attributes.getOrDefault("class") == "settings-group", found)
  doAssert found.len == 1
  found[0]

proc control(root: MockNode; label: string; tag: string): MockNode =
  ## The `tag` control of the item labelled `label`.
  var found: seq[MockNode]
  collect(root, proc(n: MockNode): bool =
    n.attributes.getOrDefault("class") == "settings-item" and
      n.children.len > 0 and n.children[0].textContent == label, found)
  doAssert found.len == 1, label
  var inner: seq[MockNode]
  collect(found[0], proc(n: MockNode): bool = n.tag == tag, inner)
  doAssert inner.len == 1, label & " " & tag
  inner[0]

proc disabled(n: MockNode): bool = n.attributes.hasKey("disabled")

proc visible(node: MockNode): bool =
  var n = node
  while n != nil:
    if n.styles.getOrDefault("display") == "none": return false
    n = n.parent
  true

proc stateNamed(name: string): SettingsEditorState =
  doAssert findSettingsEditorState(SettingsPagesGroup, name, result), name

template mount(services: SettingsServices; body: untyped) {.dirty.} =
  ## The whole settings screen over `services`, in its own root, on fake
  ## time.
  let ctx = newFakeAsyncContext()
  ctx.install()
  try:
    createRoot proc(disposeRoot: proc()) =
      let catalog = buildDemoSettingsCatalog()
      let vm = newSettingsVM(services, catalog)
      let root = buildSettingsApp(MockRenderer(), vm)
      body
      vm.dispose()
      disposeRoot()
  finally:
    ctx.uninstall()

template mountState(name: string; body: untyped) {.dirty.} =
  ## The whole settings screen of the editor state `name`.
  mount(newSettingsStandIn(stateNamed(name).params).withNetwork(
    stateNamed(name).profile, 1), body)

suite "settings screen: provisional values and failures":
  test "slow 3G: the defaults are shown dimmed and cannot be edited":
    mountState("Customised (slow 3G)"):
      check vm.valuesState.val == SettingsLoadState.loading
      check vm.provisional
      let cs = root.controls
      check cs.len > 0
      for c in cs:
        check c.disabled
      let section = root.groupSection
      check section.attributes.getOrDefault("aria-busy") == "true"
      check section.styles.getOrDefault("opacity") == "0.55"
      # A click on a disabled control sends nothing.
      root.control("Dark mode", "input").fireEvent("click")
      check vm.pendingOps.val == 0
      check not root.one("load-error").visible
      check not root.one("write-error").visible

  test "slow 3G: a number or a choice changed meanwhile sends nothing":
    mountState("Customised (slow 3G)"):
      check vm.provisional
      let size = root.control("Font size", "input")
      size.attributes["value"] = "20"
      size.fireEvent("change")
      check vm.pendingOps.val == 0
      let theme = root.control("Theme", "select")
      theme.attributes["value"] = "Solarized"
      theme.fireEvent("change")
      check vm.pendingOps.val == 0
      check vm.numberValue("appearance.font_size") == 14
      check vm.choiceValue("appearance.theme") == "Default"
      # The stored values arrive untouched by the changes.
      discard ctx.stepUntil(30_000, proc(): bool =
        vm.valuesState.val == SettingsLoadState.ready)
      check vm.numberValue("appearance.font_size") == 18
      check vm.choiceValue("appearance.theme") == "Dracula"

  test "once the values answer, the controls are enabled and show them":
    mountState("Customised (slow 3G)"):
      discard ctx.stepUntil(30_000, proc(): bool =
        vm.valuesState.val == SettingsLoadState.ready)
      check not vm.provisional
      for c in root.controls:
        check not c.disabled
      let section = root.groupSection
      check not section.attributes.hasKey("aria-busy")
      check section.styles.getOrDefault("opacity") == "1"
      check root.control("Dark mode", "input").attributes.
        getOrDefault("data-value") == "true"
      # A group opened later is enabled from the start.
      vm.setActiveGroup("editor")
      for c in root.controls:
        check not c.disabled
      check not root.groupSection.attributes.hasKey("aria-busy")

  test "a failed save shows its message in a line that can be dismissed":
    mountState("Save fails (4G)"):
      discard ctx.stepUntil(30_000, proc(): bool =
        vm.valuesState.val == SettingsLoadState.ready)
      check not root.one("write-error").visible
      root.control("Dark mode", "input").fireEvent("click")
      check vm.pendingOps.val == 1
      discard ctx.stepUntil(30_000, proc(): bool = vm.pendingOps.val == 0)
      let line = root.one("write-error")
      check line.visible
      check DefaultFailure in line.textContent
      check not root.one("load-error").visible
      # The value stays as stored.
      check not vm.toggleValue("appearance.dark_mode")
      root.one("dismiss-write-error").fireEvent("click")
      check vm.lastError.val.isNone
      check not root.one("write-error").visible

  test "a failed load shows the error, keeps the defaults disabled, and Retry recovers":
    let state = stateNamed("Customised (slow 3G)")
    let store = fixtureStore(state.params)
    let services = newSettingsStandIn(store, {SettingsServiceOp.load})
    mount(services):
      ctx.step(5)
      check vm.valuesState.val == SettingsLoadState.failed
      let error = root.one("load-error")
      check error.visible
      check DefaultFailure in error.textContent
      check error.attributes.getOrDefault("data-error-kind") == "load"
      check "Could not load the settings" in error.textContent
      check vm.provisional
      for c in root.controls:
        check c.disabled
      # The service answers again; Retry reads the values again.
      services.loadSettings = newSettingsStandIn(store).loadSettings
      root.one("retry").fireEvent("click")
      check vm.readiness.loads == 2
      ctx.step(5)
      check vm.valuesState.val == SettingsLoadState.ready
      check not root.one("load-error").visible
      for c in root.controls:
        check not c.disabled
      check root.control("Dark mode", "input").attributes.
        getOrDefault("data-value") == "true"

  test "Load fails: Retry asks again, and the error stays while it fails":
    mountState("Load fails (4G)"):
      discard ctx.stepUntil(30_000, proc(): bool =
        vm.valuesState.val == SettingsLoadState.failed)
      check root.one("load-error").visible
      root.one("retry").fireEvent("click")
      check vm.loading
      discard ctx.stepUntil(30_000, proc(): bool = not vm.loading)
      check vm.valuesState.val == SettingsLoadState.failed
      check root.one("load-error").visible
      for c in root.controls:
        check c.disabled

  test "a failed re-read once the values are shown is a failed refresh":
    let state = stateNamed("Customised (slow 3G)")
    let store = fixtureStore(state.params)
    let services = newSettingsStandIn(store)
    mount(services):
      ctx.step(5)
      check vm.valuesState.val == SettingsLoadState.ready
      check not root.one("load-error").visible
      # The service stops answering; a quiet re-read fails.
      services.loadSettings =
        newSettingsStandIn(store, {SettingsServiceOp.load}).loadSettings
      vm.refreshSnapshot()
      ctx.step(5)
      check vm.valuesState.val == SettingsLoadState.failed
      check not vm.provisional
      let line = root.one("load-error")
      check line.visible
      check line.attributes.getOrDefault("data-error-kind") == "refresh"
      check "Could not refresh the settings" in line.textContent
      check "Could not load" notin line.textContent
      check DefaultFailure in line.textContent
      # The stored values stay shown and editable.
      check root.control("Dark mode", "input").attributes.
        getOrDefault("data-value") == "true"
      for c in root.controls:
        check not c.disabled
      check not root.groupSection.attributes.hasKey("aria-busy")
      # Retry over a service that answers again clears the line.
      services.loadSettings = newSettingsStandIn(store).loadSettings
      root.one("retry").fireEvent("click")
      ctx.step(5)
      check vm.valuesState.val == SettingsLoadState.ready
      check not root.one("load-error").visible
