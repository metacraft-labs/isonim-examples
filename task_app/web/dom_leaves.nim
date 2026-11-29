## task_app/web/dom_leaves.nim — the task app's web leaves over the browser
## DOM.
##
## The same leaves as `task_app/web/leaves.nim` (both include
## `leaves_body.nim`), rendered with the IsoNim Editor's `DomRenderer`, so
## the editor's preview shows the task app's real View, live, over the
## ViewModel of a story's editor state. JS only.

when not defined(js):
  {.error: "task_app/web/dom_leaves is JS-only".}

import std/[strutils, tables]

import isonim/core/signals
import isonim/core/computation
import isonim/dsl/ui
import isonim/dsl/components
import isonim/editor/dom_renderer
import task_app/core/vm

export dom_renderer

type
  LeafRenderer = DomRenderer
  LeafNode = DomElement

proc typedText(r: DomRenderer; input: DomElement): string =
  r.inputValue(input)

proc showText(r: DomRenderer; input: DomElement; text: string) =
  r.setInputValue(input, text)

proc childAt(r: DomRenderer; node: DomElement; i: int): DomElement =
  result = r.firstChild(node)
  for _ in 0 ..< i:
    result = r.nextSibling(result)

include task_app/web/leaves_body
