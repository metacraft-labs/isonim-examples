## task_app/main_ios.nim — Layer-4 composition root for the iOS target.
##
## Mirrors `task_app/main_android.nim` (Android JNI bridge entry) and
## `task_app/main_cocoa.nim` (AppKit composition root) but exposes a
## C-ABI entry point callable from the Stream app's
## `FrameStreamingViewController.swift`. The Swift side hands a
## `UIView` pointer plus the on-device safe-area metrics; the Nim side
## constructs the demo's `TaskAppVM` over the task stand-in with the three
## sample tasks, mounts the view template against the `UIKitRenderer`,
## and attaches the resulting `UIView` subtree to the host view.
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
  import isonim/layout/layout_engine
  import isonim/core/[owner, signals, computation]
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
    ## turn of the event loop. Nim runs here as a library inside the Stream
    ## app, whose run loop never turns that event loop, so the entry turns
    ## it once, by hand, before the tree is built and the first frame is
    ## captured: without it the inbox would never be shown.
    result = newTaskAppVM(fixtureStore(InboxTasks))
    drainPlatformCallbacks()

  # ----------------------------------------------------------------------------
  # C-ABI entry point — called from
  # `ios-app/StreamSources/FrameStreamingViewController.swift`.
  # ----------------------------------------------------------------------------

  var iosRootView {.global.}: Id
  var iosRenderedRoot {.global.}: Id
  var iosScreenWidth {.global.}: float = 390.0
  var iosScreenHeight {.global.}: float = 844.0
  var iosSafeAreaTop {.global.}: float = 59.0
  var iosSafeAreaBottom {.global.}: float = 34.0

  # The reactive ViewModel, the Yoga layout engine and the per-mount
  # `applyLayout` closure must outlive `isonim_task_start`'s stack
  # frame — the Stream app keeps the Nim-built UIView tree alive on
  # the device and the user's interactions (taps, etc.) re-enter the
  # VM's actions long after the C-ABI call has returned. Parking them
  # in module-level globals (rather than letting them die with the
  # `createRoot` closure environment that owns them) makes the
  # lifetime explicit and shields the reactive graph from any ORC
  # tear-down racing the first `drawHierarchy(in:)` capture in
  # `FrameStreamingViewController.tick`.
  var iosEngine {.global.}: LayoutEngine
  var iosAppVm {.global.}: TaskAppVM
  var iosApplyLayout {.global.}: proc() {.closure.}
  var iosView {.global.}: ViewRoot
    ## The reactive root of what `isonim_task_start` built (the View's
    ## effects and the layout effect), kept until `isonim_task_stop`.

  proc isonim_task_stop() {.exportc, cdecl, dynlib.} =
    ## Tear down what `isonim_task_start` built: the View's effects stop,
    ## the ViewModel is disposed (no answer writes to it afterwards) and
    ## the rendered view leaves the host view. Does nothing when nothing
    ## is built, so the host may call it on every teardown.
    if not iosView.isNil: iosView.dispose()
    if not iosAppVm.isNil:
      iosAppVm.dispose()
      iosAppVm = nil
    if pointer(iosRenderedRoot) != nil:
      uiRemoveFromSuperview(iosRenderedRoot)
      iosRenderedRoot = Id(nil)
    iosApplyLayout = nil
    iosEngine = nil

  proc isonim_task_start(rootView: pointer;
                         width, height, saTop, saBottom: cdouble)
      {.exportc, cdecl, dynlib.} =
    ## Stream-app entry point. The Swift host passes the
    ## `FrameStreamingViewController.view` as `rootView` plus the
    ## device's logical bounds + safe-area insets. We construct the
    ## demo's reactive tree once; createRenderEffect handles signal
    ## propagation. Layout is driven by the Yoga `LayoutEngine` and
    ## flushed to AppKit/UIKit views via `setFrame:`.
    # Started again: what the previous start built is torn down first,
    # so its effects stop observing and its view leaves the host view.
    isonim_task_stop()
    iosRootView = Id(rootView)
    iosScreenWidth = width
    iosScreenHeight = height
    iosSafeAreaTop = saTop
    iosSafeAreaBottom = saBottom

    # The ViewModel is built outside the View's root: the root owns only
    # the View (`services/view_root`), which `isonim_task_stop` disposes.
    iosAppVm = newInboxTaskVM()
    if iosView.isNil: iosView = newViewRoot()
    iosView.mount proc() =
      # The root stays after this call returns: the subscriptions
      # registered here (layout updates + leaf-side createRenderEffects)
      # keep the Stream app re-rendering when VM signals change.
      iosEngine = newLayoutEngine()
      # The inbox is shown BEFORE building the tree. The leaves' initial
      # `createRenderEffect` / `forEachKeyed` runs then see the
      # populated `vm.visibleTasks` directly and the very first
      # captured frame paints the seeded inbox instead of the empty
      # placeholder. Order matters because the leaves' placeholder
      # effect appends a "(no tasks yet)" label on its initial run
      # when `visible.len == 0`; answering first dodges that
      # transient state.
      let rendered = runTaskApp(iosAppVm, iosEngine)
      iosRenderedRoot = Id(rendered)

      let safeWidth = iosScreenWidth
      let safeHeight = iosScreenHeight - iosSafeAreaTop - iosSafeAreaBottom
      let setFrameSel = sel("setFrame:")
      let rootHandle = cast[int64](cast[pointer](rendered))
      let engine = iosEngine

      iosApplyLayout = proc() =
        engine.calculateLayout(safeWidth, safeHeight)
        for (handle, layout) in engine.allLayouts():
          if layout.width > 0 and layout.height > 0 and handle != rootHandle:
            let view = Id(cast[pointer](handle))
            let rect = CGRect(
              origin: CGPoint(x: CGFloat(layout.x), y: CGFloat(layout.y)),
              size: CGSize(width: CGFloat(layout.width),
                           height: CGFloat(layout.height)))
            msgSendVoidCGRect(view, setFrameSel, rect)

      # Initial layout pass after the seed so Yoga sees the populated
      # task rows in its child list.
      iosApplyLayout()

      # Reactive layout — re-run when tasks or filter change.
      let appVm = iosAppVm
      let applyLayout = iosApplyLayout
      createRenderEffect proc() =
        discard appVm.tasks.val
        discard appVm.filter.val
        applyLayout()

      # Position the root in the safe area and attach to the host view.
      msgSendVoidCGRect(iosRenderedRoot, setFrameSel,
        CGRect(origin: CGPoint(x: 0, y: iosSafeAreaTop),
               size: CGSize(width: iosScreenWidth,
                            height: safeHeight)))
      uiAddSubview(iosRootView, iosRenderedRoot)
      # Belt-and-braces: UIKit's `drawHierarchy(in:afterScreenUpdates:false)`
      # in `FrameStreamingViewController.tick` skips the implicit layout
      # pass that would otherwise materialise our just-attached subtree.
      # Force the layout pass now so the very first captured frame already
      # reflects the seeded task rows + chrome instead of the bare
      # background colour the host UIView paints by default.
      uiSetNeedsLayout(iosRootView)
      uiLayoutIfNeeded(iosRootView)

  when isMainModule:
    # Headless smoke-build used by the cross-compile gate. The Stream
    # app calls `isonim_task_start` directly; this `isMainModule`
    # block exists so `nim c -r` on macOS exercises the leaves +
    # composition root chain without touching a live UIView.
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
