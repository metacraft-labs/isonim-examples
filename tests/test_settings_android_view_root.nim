## The Android host's View root: building the settings screen again
## disposes of the previous build, so only the current View observes the
## ViewModel, and the ViewModel survives every rebuild.
##
## The Android library (`settings_app/main_android_entry.nim`) runs only on
## a device; the root it keeps (`settings_app/android/view_root`) is plain
## Nim, so it is tested here with the settings app's web View over the
## mock DOM standing in for the Android View (both are the same shared
## components over a renderer). No mocks of the ViewModel or the reactive
## core. Every case runs on a `FakeAsyncContext`.

import std/unittest

import nim_everywhere
import nim_everywhere/async_compat

import isonim/core/computation
import isonim/testing/mock_dom

import settings_app/core/vm
import settings_app/core/demo_catalog
import settings_app/main_web as web_app
import settings_app/android/view_root

suite "the Android host's settings View root":
  var ctx: FakeAsyncContext
  setup:
    ctx = newFakeAsyncContext()
    ctx.install()
  teardown:
    ctx.uninstall()

  test "a rebuild disposes of the previous View":
    let vm = newSettingsVM(buildDemoSettingsCatalog())
    let root = newViewRoot()
    var runs = 0
    proc build() =
      discard web_app.buildSettingsApp(MockRenderer(), vm)
      createRenderEffect proc() =
        discard vm.activeGroupId.val
        inc runs
    root.mount(build)
    root.mount(build)
    root.mount(build)
    check root.mounted
    runs = 0
    discard vm.setActiveGroup("editor")
    # Only the View built last observes the ViewModel.
    check runs == 1
    root.dispose()
    check not root.mounted
    runs = 0
    discard vm.setActiveGroup("notifications")
    check runs == 0
    vm.dispose()

  test "the ViewModel outlives every rebuild":
    let vm = newSettingsVM(buildDemoSettingsCatalog())
    let root = newViewRoot()
    var shown: seq[bool]
    proc build() =
      let r = MockRenderer()
      discard web_app.buildSettingsApp(r, vm)
      createRenderEffect proc() =
        shown.add vm.toggleValue("appearance.dark_mode")
    root.mount(build)
    drainPlatformCallbacks()
    discard vm.setToggle("appearance.dark_mode", true)
    root.mount(build)
    # The write started before the rebuild settles after it.
    for _ in 0 ..< 3: drainPlatformCallbacks()
    check not vm.isDisposed
    check vm.pendingOps.val == 0
    check vm.toggleValue("appearance.dark_mode") == true
    check shown[^1] == true
    root.dispose()
    vm.dispose()
