## editor_chrome/web/leaves_body.nim — the chrome-icons showcase's web
## leaves, written once for every web renderer.
##
## Included (never imported) by ``leaves.nim`` (over ``MockRenderer``, for
## the headless tests) and by ``dom_leaves.nim`` (over the browser DOM, for
## the IsoNim Editor's live preview). The includer declares the renderer
## and node types as ``LeafRenderer`` and ``LeafNode``.
##
## The leaves satisfy the ``ChromeIconsLeaves`` protocol from
## ``editor_chrome/core/views.nim``; ``chromeIconsWebLeaves`` is the bundle
## a composition root hands the view.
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

proc chromeIconsCreateRoot*(r: LeafRenderer): LeafNode =
  ui(r):
    tdiv(class = "chrome-icons", `data-app` = "editor-chrome")

proc chromeIconsCreateBar*(r: LeafRenderer): LeafNode =
  ui(r):
    tdiv(class = "chrome-icons-bar", role = "toolbar")

proc chromeIconsCreateButton*(r: LeafRenderer; cls, ariaLabel: string):
                              LeafNode =
  let classes = cls
  let label = ariaLabel
  ui(r):
    button(`type` = "button", class = classes, `aria-label` = label)

proc chromeIconsSetSvgContent*(r: LeafRenderer; node: LeafNode;
                               svg: string) =
  ## Replace the button's inner markup with the SVG payload. Mirrors
  ## the live editor's ``setInnerHtml(manualIconHost, wrenchSvg)``
  ## pattern.
  r.setInnerHtml(node, svg)

proc chromeIconsSetActive*(r: LeafRenderer; node: LeafNode;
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

proc chromeIconsAddStatusDot*(r: LeafRenderer; node: LeafNode;
                              kind: ChromeIconsStatusKind) =
  let dot = ui(r):
    span(class = statusClassFor(kind), `data-status-kind` = $kind)
  r.appendChild(node, dot)

proc chromeIconsCreateLegend*(r: LeafRenderer; label, license: string):
                              LeafNode =
  let caption = label
  let terms = license
  ui(r):
    footer(class = "chrome-icons-legend"):
      span(class = "legend-label"):
        text caption
      span(class = "legend-license"):
        text terms

proc chromeIconsAppendChild*(r: LeafRenderer; parent, child: LeafNode) =
  r.appendChild(parent, child)

proc chromeIconsWebLeaves*(): ChromeIconsLeaves[LeafRenderer, LeafNode] =
  ## The web leaves as the bundle ``renderChromeIconsView`` takes.
  ChromeIconsLeaves[LeafRenderer, LeafNode](
    createBar:      chromeIconsCreateBar,
    createButton:   chromeIconsCreateButton,
    setSvgContent:  chromeIconsSetSvgContent,
    setActive:      chromeIconsSetActive,
    addStatusDot:   chromeIconsAddStatusDot,
    createLegend:   chromeIconsCreateLegend,
    appendChild:    chromeIconsAppendChild,
    createRoot:     chromeIconsCreateRoot)
