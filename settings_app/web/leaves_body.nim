## settings_app/web/leaves_body.nim — the settings app's web leaves,
## written once for every web renderer.
##
## Included (never imported) by `leaves.nim` (over `MockRenderer`, for the
## headless tests and launchers) and by `dom_leaves.nim` (over the browser
## DOM, for the IsoNim Editor's live preview). The includer defines
## `LeafRenderer` / `LeafNode` and the four operations that differ between
## the two renderers:
##
## - `attributeOf(r, node, name)` — read an attribute;
## - `typedValue(r, node)` — the value the user typed or picked in an
##   `<input>` / `<select>`;
## - `showValue(r, node, value)` — show `value` in an `<input>` /
##   `<select>`;
## - `showChecked(r, node, checked)` — show a checkbox checked or not.
##
## See `leaves.nim` for the event wiring contract.
##
## *Provisional values.* Until the stored values arrive the ViewModel shows
## the catalog's defaults (`vm.provisional`). Every control is disabled
## meanwhile, and its handler sends nothing, so a value is never edited
## from a default the user has not got; the shell also dims the pane.
## `statusLeaf` shows a failed load (with Retry) and a failed save (with
## Dismiss).

# ----------------------------------------------------------------------------
# Layout containers
# ----------------------------------------------------------------------------

proc itemContainerLeaf*(r: LeafRenderer): LeafNode =
  let node = r.createElement("div")
  r.setAttribute(node, "class", "settings-item")
  node

proc labelLeaf*(r: LeafRenderer; text: string): LeafNode =
  let node = r.createElement("label")
  r.setAttribute(node, "class", "settings-label")
  r.appendChild(node, r.createTextNode(text))
  node

proc descriptionLeaf*(r: LeafRenderer; text: string): LeafNode =
  let node = r.createElement("span")
  r.setAttribute(node, "class", "setting-description")
  r.appendChild(node, r.createTextNode(text))
  node

proc editableWhenKnown(r: LeafRenderer; vmRef: SettingsVM; control: LeafNode) =
  ## `control` is disabled while the values shown are the catalog's
  ## defaults, and enabled once the stored values have arrived.
  let captured = vmRef
  createRenderEffect proc() =
    if captured.provisional:
      r.setAttribute(control, "disabled", "disabled")
    else:
      r.removeAttribute(control, "disabled")

# ----------------------------------------------------------------------------
# Toggle leaf — <input type="checkbox">
# ----------------------------------------------------------------------------

proc toggleLeaf*(r: LeafRenderer; vmRef: SettingsVM;
                 itemId: string): LeafNode =
  ## Raw HTML checkbox. The attribute mirror is driven reactively from
  ## `vmRef.toggleValue(itemId)`; the click handler reads the VM's
  ## current value (untracked) and dispatches the inverse through
  ## `vmRef.setToggle`. The `createRenderEffect` re-runs whenever the
  ## VM's per-item value changes — including programmatic mutations,
  ## once the values are read again after a save.
  let node = r.createElement("input")
  r.setAttribute(node, "type", "checkbox")
  let captured = vmRef
  let id = itemId
  createRenderEffect proc() =
    let value = captured.toggleValue(id)
    r.setAttribute(node, "data-value", (if value: "true" else: "false"))
    if value:
      r.setAttribute(node, "checked", "checked")
    else:
      r.removeAttribute(node, "checked")
    r.showChecked(node, value)
  editableWhenKnown(r, captured, node)
  r.addEventListener(node, "click", proc() =
    let current = r.attributeOf(node, "data-value") == "true"
    if captured.provisional:
      # Not editable yet: the box keeps showing the default.
      r.showChecked(node, current)
      return
    # The box shows the ViewModel's value: it flips when the save is
    # answered (and stays put when it fails), not when it is clicked.
    r.showChecked(node, current)
    discard captured.setToggle(id, not current))
  node

# ----------------------------------------------------------------------------
# Number leaf — <input type="number">
# ----------------------------------------------------------------------------

proc numberLeaf*(r: LeafRenderer; vmRef: SettingsVM; itemId: string;
                 minValue, maxValue, stepValue: int;
                 suffix: string): LeafNode =
  ## Wrapper `<div>` carrying an `<input type="number">` plus an
  ## optional suffix `<span>`. The visible value mirrors
  ## `vmRef.numberValue(itemId)` via `createRenderEffect`; the change
  ## listener parses, clamps, and dispatches through
  ## `vmRef.setNumber(itemId, …)`.
  let host = r.createElement("div")
  r.setAttribute(host, "class", "settings-number")
  r.setAttribute(host, "data-min", $minValue)
  r.setAttribute(host, "data-max", $maxValue)
  r.setAttribute(host, "data-step", $stepValue)
  if suffix.len > 0:
    r.setAttribute(host, "data-suffix", suffix)

  let inputNode = r.createElement("input")
  r.setAttribute(inputNode, "type", "number")
  r.setAttribute(inputNode, "min", $minValue)
  r.setAttribute(inputNode, "max", $maxValue)
  r.setAttribute(inputNode, "step", $stepValue)
  let captured = vmRef
  let id = itemId
  createRenderEffect proc() =
    let value = captured.numberValue(id)
    r.setAttribute(host, "data-value", $value)
    r.showValue(inputNode, $value)
  editableWhenKnown(r, captured, inputNode)
  r.addEventListener(inputNode, "change", proc() =
    if captured.provisional: return
    # The ViewModel parses, refuses non-integers and clamps.
    discard captured.submitNumberText(id, r.typedValue(inputNode)))
  r.appendChild(host, inputNode)

  if suffix.len > 0:
    let suffixNode = r.createElement("span")
    r.setAttribute(suffixNode, "class", "settings-number-suffix")
    r.appendChild(suffixNode, r.createTextNode(suffix))
    r.appendChild(host, suffixNode)

  host

# ----------------------------------------------------------------------------
# Choice leaf — <select> with <option> children
# ----------------------------------------------------------------------------

proc choiceLeaf*(r: LeafRenderer; vmRef: SettingsVM; itemId: string;
                 options: seq[string]): LeafNode =
  ## Wrapper `<div>` hosting a `<select>` with one `<option>` per choice.
  ## The current value lives on both the wrapper's `data-value` and
  ## the `<select>`'s `value` attribute, kept in sync with
  ## `vmRef.choiceValue(itemId)` via `createRenderEffect`. The `change`
  ## listener forwards the picked value through `vmRef.setChoice(itemId, …)`.
  let host = r.createElement("div")
  r.setAttribute(host, "class", "settings-choice")
  r.setAttribute(host, "data-options", options.join("|"))

  let selectNode = r.createElement("select")
  let captured = vmRef
  let id = itemId
  let capturedOptions = options

  # Build option children once; the `selected` attribute on each is
  # repositioned by the createRenderEffect.
  var optionNodes: seq[LeafNode]
  for opt in options:
    let optionNode = r.createElement("option")
    r.setAttribute(optionNode, "value", opt)
    r.appendChild(optionNode, r.createTextNode(opt))
    r.appendChild(selectNode, optionNode)
    optionNodes.add optionNode

  createRenderEffect proc() =
    let value = captured.choiceValue(id)
    r.setAttribute(host, "data-value", value)
    r.showValue(selectNode, value)
    for i, optionNode in optionNodes:
      if capturedOptions[i] == value:
        r.setAttribute(optionNode, "selected", "selected")
      else:
        r.removeAttribute(optionNode, "selected")

  editableWhenKnown(r, captured, selectNode)
  r.addEventListener(selectNode, "change", proc() =
    if captured.provisional: return
    let picked = r.typedValue(selectNode)
    # Reject values not in our options — match the VM's policy.
    var valid = false
    for opt in capturedOptions:
      if opt == picked:
        valid = true
        break
    if valid:
      discard captured.setChoice(id, picked))

  r.appendChild(host, selectNode)
  host

# ----------------------------------------------------------------------------
# Group container + header
# ----------------------------------------------------------------------------

proc groupContainerLeaf*(r: LeafRenderer): LeafNode =
  let node = r.createElement("section")
  r.setAttribute(node, "class", "settings-group")
  node

proc groupHeaderLeaf*(r: LeafRenderer; label, description: string): LeafNode =
  let host = r.createElement("header")
  r.setAttribute(host, "class", "settings-group-header")
  r.setAttribute(host, "data-label", label)
  if description.len > 0:
    r.setAttribute(host, "data-description", description)

  let h2 = r.createElement("h2")
  r.setAttribute(h2, "class", "settings-group-header-label")
  r.appendChild(h2, r.createTextNode(label))
  r.appendChild(host, h2)

  if description.len > 0:
    let p = r.createElement("p")
    r.setAttribute(p, "class", "settings-group-header-description")
    r.appendChild(p, r.createTextNode(description))
    r.appendChild(host, p)

  host

# ----------------------------------------------------------------------------
# Status — a failed load (with Retry) and a failed save (with Dismiss)
# ----------------------------------------------------------------------------

const ColorDanger = "#f87171"

proc statusLine(r: LeafRenderer; testId, buttonTestId,
                buttonLabel: string; onClick: proc()): tuple[line, text: LeafNode] =
  ## A hidden line with a message and one button.
  let line = r.createElement("div")
  r.setAttribute(line, "data-testid", testId)
  r.setStyle(line, "display", "none")
  r.setStyle(line, "align-items", "center")
  r.setStyle(line, "gap", "12px")
  r.setStyle(line, "color", ColorDanger)
  let span = r.createElement("span")
  let text = r.createTextNode("")
  r.appendChild(span, text)
  r.appendChild(line, span)
  let button = r.createElement("button")
  r.setAttribute(button, "type", "button")
  r.setAttribute(button, "data-testid", buttonTestId)
  r.appendChild(button, r.createTextNode(buttonLabel))
  r.addEventListener(button, "click", onClick)
  r.appendChild(line, button)
  (line, text)

proc statusLeaf*(r: LeafRenderer; vmRef: SettingsVM): LeafNode =
  ## Why the values could not be read, with Retry (`reload`); and the last
  ## failed save's message (`lastError`), with Dismiss. Each line is hidden
  ## while there is nothing to report. A failed read is reported as a
  ## failed load while the values shown are the catalog's defaults, and as
  ## a failed refresh once stored values are shown: those stay shown and
  ## editable, so only the newer values are missing
  ## (`data-error-kind` is `load` or `refresh`).
  let captured = vmRef
  let host = r.createElement("div")
  r.setAttribute(host, "class", "settings-status")
  r.setAttribute(host, "role", "status")
  let load = statusLine(r, "load-error", "retry", "Retry",
    proc() = captured.reload())
  let save = statusLine(r, "write-error", "dismiss-write-error", "Dismiss",
    proc() = captured.dismissError())
  r.appendChild(host, load.line)
  r.appendChild(host, save.line)
  createRenderEffect proc() =
    let error = captured.values.error
    let firstLoad = captured.provisional
    r.setStyle(load.line, "display", (if error.len > 0: "flex" else: "none"))
    r.setAttribute(load.line, "data-error-kind",
      if firstLoad: "load" else: "refresh")
    r.setTextContent(load.text,
      if error.len == 0: ""
      elif firstLoad: "Could not load the settings: " & error
      else: "Could not refresh the settings: " & error)
  createRenderEffect proc() =
    let error = captured.lastError.val
    r.setStyle(save.line, "display", (if error.isSome: "flex" else: "none"))
    r.setTextContent(save.text,
      if error.isSome: "Could not save: " & error.get else: "")
  host

proc dimWhileProvisional*(r: LeafRenderer; vmRef: SettingsVM;
                          node: LeafNode) =
  ## `node` is dimmed, and marked busy, while the values shown are the
  ## catalog's defaults.
  let captured = vmRef
  createRenderEffect proc() =
    if captured.provisional:
      r.setStyle(node, "opacity", "0.55")
      r.setAttribute(node, "aria-busy", "true")
    else:
      r.setStyle(node, "opacity", "1")
      r.removeAttribute(node, "aria-busy")
