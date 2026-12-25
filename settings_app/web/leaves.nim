## settings_app/web/leaves.nim — Layer-1 web leaves for the settings demo.
##
## Per-item subscriptions: each value-bearing leaf takes a `SettingsVM`
## reference + the item id and subscribes to the VM's per-item value via
## `createRenderEffect`, so programmatic VM mutations (the values read
## again after a save) propagate to the DOM without a re-mount.
##
## The leaves themselves are written once, in `leaves_body.nim`, which this
## module includes over `MockRenderer`; `dom_leaves.nim` includes the same
## body over the browser DOM for the IsoNim Editor's live preview. The
## four operations that differ between the two renderers are defined
## below, before the include.
##
## Event wiring contract (uniform across web leaves):
##
##   * `toggleLeaf` — `<input type="checkbox">` with a `click` listener
##     that calls `vmRef.setToggle(itemId, !current)`. A
##     `createRenderEffect` over `vmRef.toggleValue(itemId)` keeps the
##     `data-value` / `checked` attributes in sync with the VM.
##   * `numberLeaf` — `<input type="number">` with a `change` listener
##     that parses, clamps, and calls `vmRef.setNumber(itemId, …)`. A
##     `createRenderEffect` over `vmRef.numberValue(itemId)` keeps the
##     `value` / `data-value` attributes in sync.
##   * `choiceLeaf` — `<select>` with a `change` listener that calls
##     `vmRef.setChoice(itemId, picked)`. A `createRenderEffect` over
##     `vmRef.choiceValue(itemId)` keeps the `data-value` /
##     `<option selected>` markers in sync.
##
## All eight procs are `proc` (not `template`) so the EX-M11 shell can
## call them by name from inside a `template ... {.dirty.}` include.

import std/strutils
import std/tables

import isonim/core/computation  # createRenderEffect (the DSL wraps dynamic text/attrs in it)
import isonim/dsl/ui
import isonim/testing/mock_dom

import settings_app/core/vm

type
  LeafRenderer = MockRenderer
  LeafNode = MockNode

proc attributeOf(r: MockRenderer; node: MockNode; name: string): string =
  node.attributes.getOrDefault(name)

proc typedValue(r: MockRenderer; node: MockNode): string =
  node.attributes.getOrDefault("value")

proc showValue(r: MockRenderer; node: MockNode; value: string) =
  r.setAttribute(node, "value", value)

proc showChecked(r: MockRenderer; node: MockNode; checked: bool) =
  ## The `checked` attribute is the mock's whole state; nothing more to do.
  discard

include settings_app/web/leaves_body

