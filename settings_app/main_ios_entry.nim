## settings_app/main_ios_entry.nim — Layer-4 C-ABI library entry for the
## settings-app iOS target.
##
## Mirrors `settings_app/main_android_entry.nim` and the task app's iOS
## entry (`task_app/main_ios.nim`): the Swift host hands a `UIView` pointer
## plus the on-device safe-area metrics, and the Nim side builds the
## `SettingsVM` over the real settings service over a store holding the
## demo catalog's defaults, mounts the settings sheet against the
## `UIKitRenderer` and attaches the resulting `UIView` subtree to the host
## view. The C-ABI symbols are namespaced (`isonim_task_start` vs
## `isonim_settings_start`), so a host that offers both demos links one
## Nim library importing both entries (one Nim runtime per process).
##
## Everything one launch creates is owned by one `SettingsAppMount`: the
## ViewModel, the View's reactive root (`services/view_root`), the Yoga
## layout engine and the main run-loop pump (`isonim_cocoa/run_loop_pump`)
## that delivers service answers, as the task app's mount does.
## `unmountSettingsApp` stops the pump, disposes the View's root and the
## ViewModel and detaches the views.
##
## The whole module body is gated `when defined(macosx)` because
## `isonim_cocoa/uikit_renderer` requires the iOS / macOS SDKs. On
## Linux this module compiles as an empty shell.
##
## Cross-compile (iPhone arm64): isonim-cocoa's `build-nim-ios-stream.sh`
## builds it, with the task app's entry, into the Stream app's library.

when defined(macosx):
  import isonim_cocoa/objc_runtime
  import isonim_cocoa/uikit_renderer
  import isonim_cocoa/uikit/views
  import isonim_cocoa/run_loop_pump
  import isonim_cocoa/library_init
  import isonim/layout/layout_engine
  import isonim/core/[owner, signals, computation]
  import nim_everywhere/async_compat

  import settings_app/core/vm
  import settings_app/core/demo_catalog
  import settings_app/main_ios as settings_app
  import services/view_root

  export uikit_renderer, vm, demo_catalog, settings_app

  type
    SettingsAppMount* = ref object
      ## One mounted settings sheet: what `mountSettingsApp` created, owned
      ## until `unmountSettingsApp`.
      vm*: SettingsVM
        ## The sheet's ViewModel, disposed by `unmountSettingsApp`.
      root*: UIKitElement
        ## The sheet's view, a subview of the host view while mounted.
      engine: LayoutEngine
      view: ViewRoot
        ## The View's reactive root. The ViewModel is built outside it, as
        ## `services/view_root` prescribes; `unmountSettingsApp` disposes
        ## both.
      pump: RunLoopPump
        ## Delivers service answers from the main run loop; nil without
        ## `pumpOnMainRunLoop`.
      width, height, safeTop, safeBottom: float

  proc newDemoSettingsVM*(): SettingsVM =
    ## The ViewModel the on-device demo opens with: over the real settings
    ## service over a store holding the demo catalog's defaults. Its first
    ## read answers with a settled future, delivered on the next turn of
    ## the event loop: one drain shows it before the tree is built, so the
    ## first frame shows the stored values. Later answers are delivered by
    ## the mount's run-loop pump.
    let catalog = buildDemoSettingsCatalog()
    result = newSettingsVM(newSettingsStore(catalog), catalog)
    drainPlatformCallbacks()

  proc isMounted*(m: SettingsAppMount): bool =
    ## True from `mountSettingsApp` until `unmountSettingsApp`.
    m != nil and m.view != nil and m.view.mounted

  proc layoutSettingsApp*(m: SettingsAppMount) =
    ## Lay the sheet out with Yoga in the safe area and push every frame to
    ## its view. Runs on every turn of the pump, as the task app's layout
    ## does: an expanded group or a changed value can change the geometry,
    ## and a pass over the sheet's nodes is cheaper than tracking which
    ## ViewModel state each frame depends on.
    if not m.isMounted: return
    let safeHeight = m.height - m.safeTop - m.safeBottom
    let setFrameSel = sel("setFrame:")
    let rootHandle = cast[int64](cast[pointer](m.root))
    m.engine.calculateLayout(m.width, safeHeight)
    for (handle, layout) in m.engine.allLayouts():
      if layout.width > 0 and layout.height > 0 and handle != rootHandle:
        msgSendVoidCGRect(Id(cast[pointer](handle)), setFrameSel, CGRect(
          origin: CGPoint(x: CGFloat(layout.x), y: CGFloat(layout.y)),
          size: CGSize(width: CGFloat(layout.width),
                       height: CGFloat(layout.height))))
    # The root fills the safe area of the host view.
    msgSendVoidCGRect(Id(m.root), setFrameSel, CGRect(
      origin: CGPoint(x: 0, y: CGFloat(m.safeTop)),
      size: CGSize(width: CGFloat(m.width), height: CGFloat(safeHeight))))

  proc pumpSettingsApp*(m: SettingsAppMount) =
    ## One turn of the app's event loop: deliver the service answers that
    ## have arrived, then lay out: what the mount's run-loop pump does on
    ## each turn, for a caller without a running main loop.
    if not m.isMounted: return
    drainPlatformCallbacks()
    layoutSettingsApp(m)

  proc mountSettingsApp*(host: Id; width, height, safeTop, safeBottom: float;
                         pumpOnMainRunLoop = true;
                         vm: SettingsVM = nil): SettingsAppMount =
    ## Mount the settings sheet into `host`, a `UIView` of `width` x
    ## `height` points whose safe area leaves `safeTop` and `safeBottom`
    ## points. The ViewModel is `vm`, or by default `newDemoSettingsVM()`;
    ## the mount owns it either way. With `pumpOnMainRunLoop` the mount
    ## starts a `RunLoopPump` that keeps delivering answers from the main
    ## run loop; a caller without a running main loop passes false and
    ## calls `pumpSettingsApp` itself.
    let m = SettingsAppMount(width: width, height: height,
                             safeTop: safeTop, safeBottom: safeBottom,
                             engine: newLayoutEngine(), view: newViewRoot(),
                             vm: (if vm != nil: vm else: newDemoSettingsVM()))
    m.view.mount proc() =
      m.root = settings_app.runSettingsApp(m.vm, m.engine)
      # A group opening or closing rebuilds part of the tree in the
      # shell's own effect; lay out again in the same reactive turn so
      # the new rows have frames before the next pump.
      createRenderEffect proc() =
        discard m.vm.activeGroupId.val
        layoutSettingsApp(m)
    uiAddSubview(host, Id(m.root))
    layoutSettingsApp(m)
    if pumpOnMainRunLoop:
      m.pump = newRunLoopPump(proc() = layoutSettingsApp(m))
      m.pump.start()
    # The Stream app captures with `drawHierarchy(in:afterScreenUpdates:
    # false)`, which skips the layout pass that would materialise the
    # just-attached subtree; force it so the first frame shows the sheet.
    uiSetNeedsLayout(host)
    uiLayoutIfNeeded(host)
    m

  proc unmountSettingsApp*(m: SettingsAppMount) =
    ## End the mount: stop the run-loop pump, dispose the View's root and
    ## the ViewModel (no later answer writes to it) and detach the views
    ## from the host. Calling it again does nothing.
    if not m.isMounted: return
    if m.pump != nil:
      m.pump.stop()
      m.pump = nil   # drops the pump's closure, which holds the mount
    m.view.dispose()
    m.vm.dispose()
    uiRemoveFromSuperview(Id(m.root))
    uiResetCallbacks()

  # ----------------------------------------------------------------------------
  # C-ABI entry points
  # ----------------------------------------------------------------------------

  var iosSettingsMount {.global.}: SettingsAppMount
    ## The mount the C ABI started, kept between `isonim_settings_start`
    ## and `isonim_settings_stop` (the Swift host holds no Nim reference).

  proc isonim_settings_stop() {.exportc, cdecl, dynlib.} =
    ## End the mount `isonim_settings_start` made. Does nothing when there
    ## is none, so the host may call it on every teardown.
    ensureNimInitialised()
    if iosSettingsMount != nil:
      unmountSettingsApp(iosSettingsMount)
      iosSettingsMount = nil

  proc isonim_settings_start(rootView: pointer;
                             width, height, saTop, saBottom: cdouble)
      {.exportc, cdecl, dynlib.} =
    ## Mount the settings sheet into the Swift host's `rootView`, given the
    ## view's logical bounds and safe-area insets. A second call replaces
    ## the first mount. The first entry call initialises the library's Nim
    ## modules (`isonim_cocoa/library_init`): the Swift host never calls
    ## `NimMain`.
    ensureNimInitialised()
    isonim_settings_stop()
    iosSettingsMount = mountSettingsApp(Id(rootView), width, height,
                                        saTop, saBottom)

  when isMainModule and appType != "staticlib":
    # Headless smoke-build for `nim c -r` on macOS. Left out of a library
    # built from this module (`--app:staticlib`), where the first entry
    # call runs the top-level code (`isonim_cocoa/library_init`).
    createRoot proc(dispose: proc()) =
      let catalog = buildDemoSettingsCatalog()
      let settingsVm = newSettingsVM(newSettingsStore(catalog), catalog)
      let root = settings_app.runSettingsApp(settingsVm)
      let r = UIKitRenderer()
      echo "Settings app iOS entry mounted; root.childCount=",
        r.childCount(root)
      dispose()

else:
  ## Linux/non-macOS hosts: the C-ABI entry surface is intentionally
  ## empty.
  discard
