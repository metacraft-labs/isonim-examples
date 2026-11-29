## editor_chrome/web/leaves.nim — Layer-1 web leaves for the
## chrome-icons showcase.
##
## The leaves satisfy the ``ChromeIconsLeaves`` protocol from
## ``editor_chrome/core/views.nim``. They emit raw HTML against the
## shared ``MockRenderer`` — the in-iframe editor preview is
## ultimately rendered by serializing the same node tree to HTML, so
## the leaves can equally drive a static showcase document.
##
## SVG bodies are inserted via ``setInnerHtml`` because the editor's
## right-sidebar shell already uses the same pattern for the in-house
## icons (``setInnerHtml(manualIconHost, wrenchSvg)`` in
## ``isonim/src/isonim/editor/views/shell.nim``). The renderer
## interprets the inner string as raw HTML, which is what we want for
## ``<svg>...</svg>`` payloads.
##
## Each leaf that makes nodes builds them in one ``ui(r):`` block.
## ``chromeIconsAddStatusDot`` and ``chromeIconsAppendChild`` place a node
## in one the view hands them, which is what the leaf protocol asks of
## them.

import isonim/core/computation  # createRenderEffect (the DSL wraps dynamic attrs in it)
import isonim/dsl/ui
import isonim/testing/mock_dom

import editor_chrome/core/types

proc chromeIconsCreateRoot*(r: MockRenderer): MockNode =
  ui(r):
    tdiv(class = "chrome-icons", `data-app` = "editor-chrome")

proc chromeIconsCreateBar*(r: MockRenderer): MockNode =
  ui(r):
    tdiv(class = "chrome-icons-bar", role = "toolbar")

proc chromeIconsCreateButton*(r: MockRenderer; cls, ariaLabel: string):
                              MockNode =
  let classes = cls
  let label = ariaLabel
  ui(r):
    button(`type` = "button", class = classes, `aria-label` = label)

proc chromeIconsSetSvgContent*(r: MockRenderer; node: MockNode;
                               svg: string) =
  ## Replace the button's inner markup with the SVG payload. Mirrors
  ## the live editor's ``setInnerHtml(manualIconHost, wrenchSvg)``
  ## pattern.
  r.setInnerHtml(node, svg)

proc chromeIconsSetActive*(r: MockRenderer; node: MockNode;
                           isActive: bool) =
  if isActive:
    r.setAttribute(node, "data-active", "true")
    r.setAttribute(node, "aria-pressed", "true")
  else:
    r.removeAttribute(node, "data-active")
    r.removeAttribute(node, "aria-pressed")

proc statusClassFor(kind: ChromeIconsStatusKind): string =
  case kind
  of cisIdle:      "ci-status ci-status-idle"
  of cisActive:    "ci-status ci-status-active"
  of cisAttention: "ci-status ci-status-attention"

proc chromeIconsAddStatusDot*(r: MockRenderer; node: MockNode;
                              kind: ChromeIconsStatusKind) =
  let dot = ui(r):
    span(class = statusClassFor(kind), `data-status-kind` = $kind)
  r.appendChild(node, dot)

proc chromeIconsCreateLegend*(r: MockRenderer; label, license: string):
                              MockNode =
  let caption = label
  let terms = license
  ui(r):
    footer(class = "chrome-icons-legend"):
      span(class = "legend-label"):
        text caption
      span(class = "legend-license"):
        text terms

proc chromeIconsAppendChild*(r: MockRenderer; parent, child: MockNode) =
  r.appendChild(parent, child)
