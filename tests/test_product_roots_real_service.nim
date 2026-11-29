## The demo apps' product entry points (`task_app/main_*.nim`,
## `settings_app/main_*.nim`) build their ViewModel over the real service
## over a store, the way a product runs, not over the editor's stand-in.
##
## No mocks: the ViewModels run over the real services on fake time. The
## last case reads the entry points' source, because most of them build
## their ViewModel inside a platform's start-up code that cannot run on
## this host (a device, a window system); what it checks is which
## constructor each one calls.

import std/[os, strutils, unittest]

import task_app/core/vm as task_vm
import settings_app/core/vm as settings_vm
import settings_app/core/demo_catalog
import ./helpers/conversation_drive

proc names(ts: seq[Task]): seq[string] =
  for t in ts: result.add t.name

suite "product entry points run the real services":
  test "a task ViewModel over a store reads and writes that store":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let store = fixtureStore(InboxTasks)
    let vm = newTaskAppVM(store)
    proc settled(): bool = vm.pendingOps.val == 0 and not vm.loading
    discard ctx.stepUntil(1000, settled)
    check vm.listState.val == TaskListState.ready
    check vm.tasks.val.names == store.tasks.names
    vm.addTask("Water the plants")
    discard ctx.stepUntil(1000, settled)
    # The write reached the store, and a new read returns it.
    check "Water the plants" in store.tasks.names
    let again = newTaskAppVM(store)
    discard ctx.stepUntil(1000, proc(): bool = not again.loading)
    check again.tasks.val.names == store.tasks.names
    check again.totalCount == InboxTasks.len + 1
    again.dispose()
    vm.dispose()

  test "a settings ViewModel over a store reads and writes that store":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let catalog = buildDemoSettingsCatalog()
    let store = newSettingsStore(catalog)
    let vm = newSettingsVM(store, catalog)
    proc settled(): bool = vm.pendingOps.val == 0 and not vm.loading
    discard ctx.stepUntil(1000, settled)
    check vm.valuesState.val == SettingsLoadState.ready
    check not vm.toggleValue("appearance.dark_mode")
    check vm.setToggle("appearance.dark_mode", true)
    discard ctx.stepUntil(1000, settled)
    check store.values.toggles["appearance.dark_mode"]
    let again = newSettingsVM(store, catalog)
    discard ctx.stepUntil(1000, proc(): bool = not again.loading)
    check again.toggleValue("appearance.dark_mode")
    again.dispose()
    vm.dispose()

  test "every entry point builds its ViewModel over a store":
    let root = currentSourcePath().parentDir.parentDir
    var calls = 0
    for app in ["task_app", "settings_app"]:
      for path in walkFiles(root / app / "main_*.nim"):
        let lines = readFile(path).splitLines()
        for n, line in lines:
          let code = line.strip
          if code.startsWith("#"): continue
          let at = path.extractFilename & ":" & $(n + 1)
          if "StandIn(" in code:
            checkpoint at & ": " & code
            fail()
          if "newTaskAppVM(" in code or "newSettingsVM(" in code:
            inc calls
            if "Store(" notin code:
              checkpoint at & ": " & code
              fail()
    # Every entry point found above was read (a moved directory would
    # otherwise pass with nothing checked).
    check calls >= 20
