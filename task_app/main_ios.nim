## task_app/main_ios.nim — Layer-4 composition root for the iOS target.
##
## Mirrors `task_app/main_android.nim` (Android JNI bridge entry) and
## `task_app/main_cocoa.nim` (AppKit composition root) but exposes a
## C-ABI entry point callable from isonim-cocoa's iOS app shells: the
## Nim-driven app targets (`ios-app/Sources/AppDelegate.swift`) and the
## Stream app (`ios-app/StreamSources/FrameStreamingViewController.swift`).
## The Swift side hands a `UIView` pointer plus the on-device safe-area
## metrics; the Nim side constructs the demo's `TaskAppVM` over the real
## task service over a store holding the three sample tasks, mounts the
## view template against the `UIKitRenderer`, and attaches the resulting
## `UIView` subtree to the host view.
##
## Everything one launch creates is owned by one `TaskAppMount`: the
## ViewModel, the View's reactive root (`services/view_root`, the leaves'
## effects), the Yoga layout engine and the main run-loop pump
## (`isonim_cocoa/run_loop_pump`) that delivers service answers.
## `unmountTaskApp` stops the pump,
## disposes the View's root and the ViewModel and detaches the views, so a
## mount ends cleanly.
##
## Order matters: the leaves module exports the leaf names
## (`appShell`, `taskInput`, ...) used by `core/views.nim`; the
## `include` of `core/views.nim` resolves those names against the
## imported leaves here.
##
## The whole composition root body is gated `when defined(macosx)`
## because `isonim_cocoa/uikit_renderer` requires the Objective-C
## runtime FFI + UIKit shims. On Linux this module compiles as an
## empty shell so `isonim-examples`'s default `just test` keeps
## working unchanged.

when defined(macosx):
  import isonim_cocoa/objc_runtime
  import isonim_cocoa/uikit_renderer
  import isonim_cocoa/uikit/views
  import isonim_cocoa/run_loop_pump
  import isonim_cocoa/library_init
  import isonim/layout/layout_engine
  import isonim/core/owner
  import nim_everywhere/async_compat

  import task_app/core/vm
  import task_app/ios/leaves
  import services/view_root

  export uikit_renderer, vm, leaves

  include task_app/core/views

  proc buildTaskApp*(r: UIKitRenderer; vm: TaskAppVM): UIKitElement =
    ## Convenience wrapper exported for tests. Mirrors what `runApp`
    ## would do in a production driver: build the tree, return the root.
    renderTaskApp(r, vm)

  proc runTaskApp*(vm: TaskAppVM; engine: LayoutEngine = nil): UIKitElement =
    ## Build the task app against a fresh `UIKitRenderer` and return
    ## the root node. Resets the per-thread leaves table + the UIKit
    ## renderer's element tracking + the callback registry so
    ## successive test cases don't leak state into each other.
    resetIosLeaves()
    resetUITree()
    let r = UIKitRenderer(engine: engine)
    buildTaskApp(r, vm)

  proc newInboxTaskVM*(): TaskAppVM =
    ## The ViewModel the on-device demo opens with: over the real task
    ## service over a store holding the three sample tasks (`InboxTasks`),
    ## so it shows a populated inbox instead of the "(no tasks yet)"
    ## placeholder. Mirrors the Android composition root in
    ## `task_app/main_android.nim` so the cross-mobile comparison reads as
    ## the same demo.
    ##
    ## The service answers with a settled future, delivered on the next
    ## turn of the event loop, with no timer involved: one drain shows it,
    ## before the tree is built and the first frame is captured. Later
    ## answers are delivered by the mount's run-loop pump (below).
    result = newTaskAppVM(fixtureStore(InboxTasks))
    drainPlatformCallbacks()

  # ----------------------------------------------------------------------------
  # The mount
  # ----------------------------------------------------------------------------

  type
    TaskAppMount* = ref object
      ## One mounted task app: what `mountTaskApp` created, owned until
      ## `unmountTaskApp`.
      vm*: TaskAppVM
        ## The screen's ViewModel (`newInboxTaskVM`), disposed by
        ## `unmountTaskApp`.
      root*: UIKitElement
        ## The app shell's view, a subview of the host view while mounted.
      engine: LayoutEngine
      view: ViewRoot
        ## The View's reactive root. The ViewModel is built outside it, as
        ## `services/view_root` prescribes; `unmountTaskApp` disposes both.
      pump: RunLoopPump
        ## Delivers service answers from the main run loop
        ## (`isonim_cocoa/run_loop_pump`); nil without `pumpOnMainRunLoop`.
      width, height, safeTop, safeBottom: float

  proc isMounted*(m: TaskAppMount): bool =
    ## True from `mountTaskApp` until `unmountTaskApp`.
    m != nil and m.view != nil and m.view.mounted

  proc layoutTaskApp*(m: TaskAppMount) =
    ## Lay the tree out with Yoga in the safe area and push every frame to
    ## its view. Runs on every turn of the pump: the tree has no layout
    ## dirty flag, and a pass over the task app's few dozen nodes costs
    ## less than tracking which ViewModel state each frame depends on.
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

  proc pumpTaskApp*(m: TaskAppMount) =
    ## One turn of the app's event loop: deliver the service answers that
    ## have arrived (their effects update the views), then lay out: what
    ## the mount's run-loop pump does on each turn, for a caller without
    ## a running main loop.
    if not m.isMounted: return
    drainPlatformCallbacks()
    layoutTaskApp(m)

  proc mountTaskApp*(host: Id; width, height, safeTop, safeBottom: float;
                     pumpOnMainRunLoop = true;
                     vm: TaskAppVM = nil): TaskAppMount =
    ## Mount the task app into `host`, a `UIView` of `width` x `height`
    ## points whose safe area leaves `safeTop` and `safeBottom` points.
    ##
    ## The ViewModel is `vm`, or by default `newInboxTaskVM()`, which has
    ## its first answer before the tree is built, so the first frame
    ## already shows the list. The mount owns the ViewModel either way and
    ## disposes it with the mount. The View is built in a reactive root the
    ## mount owns. With `pumpOnMainRunLoop` the mount starts a
    ## `RunLoopPump` that keeps delivering answers from the main run loop;
    ## a caller without a running main loop passes false and calls
    ## `pumpTaskApp` itself.
    let m = TaskAppMount(width: width, height: height,
                         safeTop: safeTop, safeBottom: safeBottom,
                         engine: newLayoutEngine(), view: newViewRoot(),
                         vm: (if vm != nil: vm else: newInboxTaskVM()))
    m.view.mount proc() =
      m.root = runTaskApp(m.vm, m.engine)
    uiAddSubview(host, Id(m.root))
    layoutTaskApp(m)
    if pumpOnMainRunLoop:
      # The pump drains the event loop itself; after each drain the views
      # the answers changed are laid out again.
      m.pump = newRunLoopPump(proc() = layoutTaskApp(m))
      m.pump.start()
    # UIKit's `drawHierarchy(in:afterScreenUpdates:false)` in the Stream
    # app's capture skips the implicit layout pass that would otherwise
    # materialise the just-attached subtree; force it now so the first
    # captured frame already shows the rows.
    uiSetNeedsLayout(host)
    uiLayoutIfNeeded(host)
    m

  proc unmountTaskApp*(m: TaskAppMount) =
    ## End the mount: stop the run-loop pump, dispose the View's root
    ## (every leaf effect ends) and the ViewModel (its async values end, so
    ## no later answer writes to it) and detach the views from the host.
    ## Calling it again does nothing.
    if not m.isMounted: return
    if m.pump != nil:
      m.pump.stop()
      m.pump = nil   # drops the pump's closure, which holds the mount
    m.view.dispose()
    m.vm.dispose()
    uiRemoveFromSuperview(Id(m.root))
    resetIosLeaves()
    uiResetCallbacks()

  # ----------------------------------------------------------------------------
  # C-ABI entry points
  # ----------------------------------------------------------------------------

  var iosTaskMount {.global.}: TaskAppMount
    ## The mount the C ABI started. The only module state: the Swift shell
    ## holds no Nim reference, so the mount is kept here between
    ## `isonim_task_start` and `isonim_task_stop`.

  proc isonim_task_start(rootView: pointer;
                         width, height, saTop, saBottom: cdouble)
      {.exportc, cdecl, dynlib.} =
    ## Mount the task app into the Swift host's `rootView`, given the
    ## view's logical bounds and safe-area insets. A second call replaces
    ## the first mount. The first entry call initialises the library's Nim
    ## modules (`isonim_cocoa/library_init`): the Swift shell never calls
    ## `NimMain`.
    ensureNimInitialised()
    if iosTaskMount.isMounted: unmountTaskApp(iosTaskMount)
    iosTaskMount = mountTaskApp(Id(rootView), width, height, saTop, saBottom)

  proc isonim_task_stop() {.exportc, cdecl, dynlib.} =
    ## End the mount `isonim_task_start` made. Does nothing when there is
    ## none.
    ensureNimInitialised()
    if iosTaskMount != nil:
      unmountTaskApp(iosTaskMount)
      iosTaskMount = nil

  when isMainModule and appType != "staticlib":
    # Headless smoke-build used by the cross-compile gate. The iOS
    # shells call `isonim_task_start` directly; this `isMainModule`
    # block exists so `nim c -r` on macOS exercises the leaves +
    # composition root chain without touching a live UIView. Left out of
    # the app's library (`--app:staticlib`), whose main module this is:
    # the first entry call runs the library's top-level code
    # (`isonim_cocoa/library_init`), and the app must not build a
    # throwaway task app first.
    createRoot proc(dispose: proc()) =
      let appVm = newInboxTaskVM()
      let root = runTaskApp(appVm)
      let r = UIKitRenderer()
      echo "Task app iOS mounted; root.childCount=", r.childCount(root)
      echo "Seeded tasks: ", totalCount(appVm)
      dispose()

else:
  ## Linux/non-macOS hosts: the composition root surface is
  ## intentionally empty.
  discard
