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
## effects), the Yoga layout engine and the main run-loop observer that
## delivers service answers. `unmountTaskApp` removes the observer,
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
    ## answers are delivered by the mount's run-loop observer (below).
    result = newTaskAppVM(fixtureStore(InboxTasks))
    drainPlatformCallbacks()

  # ----------------------------------------------------------------------------
  # Main run-loop integration
  # ----------------------------------------------------------------------------
  #
  # The ViewModel's services answer with futures, and on iOS no Nim event
  # loop runs: UIKit owns the main thread's `CFRunLoop`. A run-loop
  # observer for `kCFRunLoopBeforeWaiting` runs once per turn of that loop,
  # after UIKit has handled the turn's events (a tap that called an action)
  # and before the loop sleeps, which is where a foreign event loop is
  # drained on Apple platforms. Its order (0) is below Core Animation's
  # commit observer (2000000), so the views it changes are drawn in the
  # same frame.
  # https://developer.apple.com/documentation/corefoundation/cfrunloopobserver

  type
    CFRunLoopRef {.importc, header: "<CoreFoundation/CoreFoundation.h>".} = pointer
    CFRunLoopObserverRef {.importc, header: "<CoreFoundation/CoreFoundation.h>".} = pointer
    CFStringRef {.importc, header: "<CoreFoundation/CoreFoundation.h>".} = pointer
    CFRunLoopObserverCallBack = proc(observer: CFRunLoopObserverRef;
                                     activity: culong; info: pointer)
                                    {.cdecl.}
    CFRunLoopObserverContext {.importc, header: "<CoreFoundation/CoreFoundation.h>",
                               bycopy.} = object
      version: clong
      info: pointer
      retain: pointer
      release: pointer
      copyDescription: pointer

  {.passL: "-framework CoreFoundation".}

  const kCFRunLoopBeforeWaiting = culong(1 shl 5)

  var kCFRunLoopCommonModes {.importc, header: "<CoreFoundation/CoreFoundation.h>".}: CFStringRef

  proc CFRunLoopGetMain(): CFRunLoopRef
    {.importc, header: "<CoreFoundation/CoreFoundation.h>".}
  proc CFRunLoopObserverCreate(allocator: pointer; activities: culong;
                               repeats: bool; order: clong;
                               callout: CFRunLoopObserverCallBack;
                               context: ptr CFRunLoopObserverContext):
                              CFRunLoopObserverRef
    {.importc, header: "<CoreFoundation/CoreFoundation.h>".}
  proc CFRunLoopAddObserver(rl: CFRunLoopRef; observer: CFRunLoopObserverRef;
                            mode: CFStringRef)
    {.importc, header: "<CoreFoundation/CoreFoundation.h>".}
  proc CFRunLoopObserverInvalidate(observer: CFRunLoopObserverRef)
    {.importc, header: "<CoreFoundation/CoreFoundation.h>".}
  proc CFRelease(cf: pointer)
    {.importc, header: "<CoreFoundation/CoreFoundation.h>".}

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
      observer: CFRunLoopObserverRef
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
    ## have arrived (their effects update the views), then lay out. The
    ## main run-loop observer calls this; a test calls it directly.
    if not m.isMounted: return
    drainPlatformCallbacks()
    layoutTaskApp(m)

  proc onBeforeWaiting(observer: CFRunLoopObserverRef; activity: culong;
                       info: pointer) {.cdecl.} =
    # `info` is the mount, kept alive by the mount's owner (the C-ABI
    # handle below, or a test) for as long as the observer is installed.
    # A cursor: the observer holds no reference count of its own, so the
    # cast must not add one or drop one when it goes out of scope.
    let m {.cursor.} = cast[TaskAppMount](info)
    pumpTaskApp(m)

  proc mountTaskApp*(host: Id; width, height, safeTop, safeBottom: float;
                     pumpOnMainRunLoop = true): TaskAppMount =
    ## Mount the task app into `host`, a `UIView` of `width` x `height`
    ## points whose safe area leaves `safeTop` and `safeBottom` points.
    ##
    ## The ViewModel (`newInboxTaskVM`) has its first answer before the
    ## tree is built, so the first frame already shows the list. The View
    ## is built in a reactive root the mount owns. With `pumpOnMainRunLoop`
    ## the mount installs the main run-loop observer that keeps delivering
    ## answers; a caller without a running main loop passes false and calls
    ## `pumpTaskApp` itself.
    let m = TaskAppMount(width: width, height: height,
                         safeTop: safeTop, safeBottom: safeBottom,
                         engine: newLayoutEngine(), view: newViewRoot(),
                         vm: newInboxTaskVM())
    m.view.mount proc() =
      m.root = runTaskApp(m.vm, m.engine)
    uiAddSubview(host, Id(m.root))
    layoutTaskApp(m)
    if pumpOnMainRunLoop:
      var ctx = CFRunLoopObserverContext(info: cast[pointer](m))
      m.observer = CFRunLoopObserverCreate(nil, kCFRunLoopBeforeWaiting,
                                           true, 0, onBeforeWaiting,
                                           addr ctx)
      CFRunLoopAddObserver(CFRunLoopGetMain(), m.observer,
                           kCFRunLoopCommonModes)
    # UIKit's `drawHierarchy(in:afterScreenUpdates:false)` in the Stream
    # app's capture skips the implicit layout pass that would otherwise
    # materialise the just-attached subtree; force it now so the first
    # captured frame already shows the rows.
    uiSetNeedsLayout(host)
    uiLayoutIfNeeded(host)
    m

  proc unmountTaskApp*(m: TaskAppMount) =
    ## End the mount: remove the run-loop observer, dispose the View's
    ## root (every leaf effect ends) and the ViewModel (its async values
    ## end, so no later answer writes to it) and detach the views from the
    ## host. Calling it again does nothing.
    if not m.isMounted: return
    if m.observer != nil:
      CFRunLoopObserverInvalidate(m.observer)
      CFRelease(m.observer)
      m.observer = nil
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
    ## the first mount.
    if iosTaskMount.isMounted: unmountTaskApp(iosTaskMount)
    iosTaskMount = mountTaskApp(Id(rootView), width, height, saTop, saBottom)

  proc isonim_task_stop() {.exportc, cdecl, dynlib.} =
    ## End the mount `isonim_task_start` made. Does nothing when there is
    ## none.
    if iosTaskMount != nil:
      unmountTaskApp(iosTaskMount)
      iosTaskMount = nil

  when isMainModule:
    # Headless smoke-build used by the cross-compile gate. The iOS
    # shells call `isonim_task_start` directly; this `isMainModule`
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
