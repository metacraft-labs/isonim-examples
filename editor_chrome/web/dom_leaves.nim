## editor_chrome/web/dom_leaves.nim — the chrome-icons showcase's web
## leaves over the browser DOM.
##
## The same leaves as ``editor_chrome/web/leaves.nim`` (both include
## ``leaves_body.nim``), rendered with the IsoNim Editor's ``DomRenderer``,
## so the editor's preview shows the showcase's real View, live, over the
## ViewModel of a story's editor state. JS only.

when not defined(js):
  {.error: "editor_chrome/web/dom_leaves is JS-only".}

import isonim/core/computation
import isonim/dsl/ui
import isonim/editor/dom_renderer

import editor_chrome/core/types
import editor_chrome/core/views

export dom_renderer

type
  LeafRenderer = DomRenderer
  LeafNode = DomElement

include editor_chrome/web/leaves_body
