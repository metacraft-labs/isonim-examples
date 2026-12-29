## task_app/web/leaves.nim — Layer-1 leaves for the web target.
##
## EX-M16: each leaf is a single `ui(r):` block with reactive bindings.
## Mutating the VM's signals (via `addTask`, `toggleTask`, `setFilter`,
## …) automatically propagates to the rendered tree through
## `createRenderEffect` / `forEachKeyed` — there is no `rerender(vm)`
## proc and the composition root mounts the tree exactly once.
##
## Concrete platform components for the task-app's high-level view,
## written against the `MockRenderer` from
## `isonim/testing/mock_dom.nim`. `MockRenderer` is the canonical
## headless target for web tests (and the browser `WebRenderer` exposes
## the same proc interface, so the same DSL drives both).
##
## The leaves themselves are written once, in `leaves_body.nim`, which this
## module includes over `MockRenderer`; `dom_leaves.nim` includes the same
## body over the browser DOM for the IsoNim Editor's live preview. The
## operations that differ between the two renderers are defined (or, for
## `Loading`, imported) below, before the include.
##
## M-EVP-14 round-8: inline styling matches the cocoa/freya/gpui
## task-app palette so the leaves carry the same design intent — dark
## canvas `#0F1117`, card surface `#1d1d28`, accent indigo `#7c7aed`,
## muted text `#A0A2B0`. Card-chrome rows, content-hugging Add Task
## CTA, indigo-fill active filter chip, and a small rounded checkbox
## that flips to indigo fill when the task is completed. The styles
## live as inline `setStyle` calls (no global stylesheet) because the
## leaf bundle is the sole carrier of platform-specific look for the
## web target.

import std/[strutils, tables]

import isonim/core/signals
import isonim/core/computation  # createRenderEffect (DSL wraps dynamic text/attrs in it)
import isonim/dsl/ui
import isonim/dsl/components  # forEachKeyed
import isonim/testing/[mock_dom, mock_loading]
import task_app/core/vm

type
  LeafRenderer = MockRenderer
  LeafNode = MockNode
  LeafEvent = MockEvent

proc typedText(r: MockRenderer; input: MockNode): string =
  input.attributes.getOrDefault("value")

proc showText(r: MockRenderer; input: MockNode; text: string) =
  r.setAttribute(input, "value", text)

proc eventKey(ev: LeafEvent): string =
  ## `MockEvent.key` is the mock's analogue of `KeyboardEvent.key`.
  ev.key

proc eventIsComposing(ev: LeafEvent): bool =
  ## `MockEvent` carries `key` and modifiers; it has no `isComposing`.
  ## Headless tests therefore cannot hold an IME composition open.
  discard ev
  false

proc eventRepeat(ev: LeafEvent): bool =
  ## `MockEvent` carries `key` and modifiers; it has no `repeat`.
  ## Headless tests therefore cannot dispatch a key-repeat event.
  discard ev
  false

include task_app/web/leaves_body
