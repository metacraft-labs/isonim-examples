## settings_app/web/dom_leaves.nim — the settings app's web leaves over the
## browser DOM.
##
## The same leaves as `settings_app/web/leaves.nim` (both include
## `leaves_body.nim`), rendered with the IsoNim Editor's `DomRenderer`, so
## the editor's preview shows the settings app's real View, live, over the
## ViewModel of a story's editor state. JS only.

when not defined(js):
  {.error: "settings_app/web/dom_leaves is JS-only".}

import std/strutils

import isonim/core/computation
import isonim/dsl/ui
import isonim/editor/dom_renderer

import settings_app/core/vm

export dom_renderer

type
  LeafRenderer = DomRenderer
  LeafNode = DomElement

proc attributeOf(r: DomRenderer; node: DomElement; name: string): string =
  r.getAttribute(node, name)

proc typedValue(r: DomRenderer; node: DomElement): string =
  r.inputValue(node)

proc showValue(r: DomRenderer; node: DomElement; value: string) =
  # The attribute for the document (and tests that read it), the property
  # for what the control shows once the user has edited it.
  r.setAttribute(node, "value", value)
  r.setInputValue(node, value)

proc showChecked(r: DomRenderer; node: DomElement; checked: bool) =
  # After a click the `checked` property, not the attribute, is what the
  # box shows.
  {.emit: [node, ".checked = ", checked, ";"].}

include settings_app/web/leaves_body
