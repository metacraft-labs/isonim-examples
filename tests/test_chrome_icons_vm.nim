## The editor-chrome showcase's ViewModel: a `ViewModel` made with
## `withViewModel`, so it owns a reactive root that `dispose` releases and
## that an owner it is created under releases with itself; and its
## constructor and setters keep the schema in range, as before.
##
## No mocks: the ViewModel has no services.

import std/unittest

import isonim/core/[computation, owner]

import editor_chrome/core/vm

suite "editor chrome ViewModel":
  test "it is a ViewModel, and dispose releases it once":
    let vm = createChromeIconsVM()
    check vm of ViewModel
    check not vm.isDisposed
    check vm.disposeProc != nil
    vm.dispose()
    check vm.isDisposed
    check vm.disposeProc == nil
    vm.dispose()
    check vm.isDisposed

  test "created under an owner, it is disposed with that owner":
    var vm: ChromeIconsReactiveVM
    createRoot proc(disposeRoot: proc()) =
      vm = createChromeIconsVM()
      check not vm.isDisposed
      disposeRoot()
    check vm.isDisposed

  test "a View effect reading it follows its signals":
    let vm = createChromeIconsVM()
    var seen: seq[string]
    createRoot proc(disposeRoot: proc()) =
      createRenderEffect proc() =
        seen.add vm.iconSetId.val & "/" & $vm.chatCount.val
      check vm.setIconSet("lucide")
      check vm.setChatCount(5)
      disposeRoot()
    check seen == @["in-house/3", "lucide/3", "lucide/5"]
    vm.dispose()

  test "the constructor and setters keep the schema in range":
    var schema = defaultChromeIconsSchema()
    schema.iconSet = "no-such-set"
    schema.chatCount = 40
    schema.activeIndex = 39
    let vm = createChromeIconsVM(schema)
    check vm.currentSchema == ChromeIconsSchema(iconSet: "in-house",
      chatCount: ChromeIconsMaxChatCount,
      activeIndex: ChromeIconsMaxChatCount - 1, showStatus: true)
    check not vm.setIconSet("no-such-set")
    check vm.iconSetId.val == "in-house"
    vm.setChatCount(2)
    check vm.chatCount.val == 2
    check vm.activeIndex.val == 1
    vm.setActiveIndex(-3)
    check vm.activeIndex.val == 0
    vm.setShowStatus(false)
    check not vm.showStatus.val
    vm.dispose()
