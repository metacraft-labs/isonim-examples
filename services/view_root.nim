## services/view_root.nim — the reactive root of a View that a host builds,
## and builds again, without leaking the previous build.
##
## A native host (the Android activity, the iOS stream app) asks the library
## to build a screen, and may ask again (after a configuration change, or
## when the activity is recreated). Each build runs the View's effects in a
## reactive root, so they stay subscribed to the ViewModel after the host's
## call returns. A rebuild must dispose of the previous build's root first:
## otherwise its effects stay subscribed to the same ViewModel and keep
## writing into a tree (or a command buffer) that has been replaced.
##
## The ViewModel itself is not built in this root: it outlives every
## rebuild, so its values and pending writes survive them.
##
## Plain Nim (no platform code), so the host can test it.

import isonim/core/owner

type
  ViewRoot* = ref object
    ## The root of the View built last, or none.
    disposeView: proc()

proc newViewRoot*(): ViewRoot =
  ViewRoot()

proc mounted*(root: ViewRoot): bool =
  ## A View is built and not disposed.
  root.disposeView != nil

proc dispose*(root: ViewRoot) =
  ## Dispose of the View built last, if any: its effects stop.
  if root.disposeView != nil:
    let d = root.disposeView
    root.disposeView = nil
    d()

proc mount*(root: ViewRoot; build: proc()) =
  ## Dispose of the View built last, then run `build` in a new reactive
  ## root, which stays until the next `mount` or `dispose`.
  root.dispose()
  createRoot proc(dispose: proc()) =
    root.disposeView = dispose
    build()
