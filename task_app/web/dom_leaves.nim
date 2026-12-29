## task_app/web/dom_leaves.nim — the task app's web leaves over the browser
## DOM.
##
## The same leaves as `task_app/web/leaves.nim` (both include
## `leaves_body.nim`), rendered with the IsoNim Editor's `DomRenderer`, so
## the editor's preview shows the task app's real View, live, over the
## ViewModel of a story's editor state. JS only.

when not defined(js):
  {.error: "task_app/web/dom_leaves is JS-only".}

import std/[dom, strutils, tables]

import isonim/core/signals
import isonim/core/computation
import isonim/dsl/ui
import isonim/core/loading
import isonim/dsl/components
import isonim/editor/dom_renderer
import task_app/core/vm

export dom_renderer

type
  LeafRenderer = DomRenderer
  LeafNode = DomElement
  LeafEvent = Event

proc typedText(r: DomRenderer; input: DomElement): string =
  r.inputValue(input)

proc showText(r: DomRenderer; input: DomElement; text: string) =
  r.setInputValue(input, text)

proc jsEventRepeat(ev: Event): bool {.importjs: "Boolean(#.repeat)".}

proc eventKey(ev: LeafEvent): string =
  ## The browser listener receives `Event`; `key` lives on `KeyboardEvent`.
  $cast[KeyboardEvent](ev).key

proc eventIsComposing(ev: LeafEvent): bool =
  ## True while an input method is still composing text (`KeyboardEvent`),
  ## including Safari's post-composition Enter (`keyCode == 229` with
  ## `isComposing == false`).
  let ke = cast[KeyboardEvent](ev)
  ke.isComposing or ke.keyCode == 229

proc eventRepeat(ev: LeafEvent): bool =
  ## True when the key is held down and auto-repeating (`KeyboardEvent.repeat`).
  jsEventRepeat(ev)

proc Loading(r: DomRenderer; parent: DomElement; body: proc(): DomElement;
             fallback: proc(): DomElement) =
  ## The loading boundary over the editor's renderer, as
  ## `isonim/testing/mock_loading` is over `MockRenderer`: `fallback`
  ## while a read under `body` waits for a value, `body`'s content
  ## otherwise, in the place it was given in `parent`.
  loadingBoundary(body, fallback, placeIn(r, parent))

include task_app/web/leaves_body
