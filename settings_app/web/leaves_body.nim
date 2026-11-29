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
  r.addEventListener(node, "click", proc() =
    let current = r.attributeOf(node, "data-value") == "true"
    # The box shows the ViewModel's value: it flips when the save is
    # answered (and stays put when it fails), not when it is clicked.
    r.showChecked(node, current)
    discard captured.setToggle(id, not current))
  node

# ----------------------------------------------------------------------------
# Number leaf — <input type="number">
# ----------------------------------------------------------------------------

proc isIntegerString(s: string): bool =
  if s.len == 0: return false
  var i = 0
  if s[0] == '-' or s[0] == '+':
    if s.len == 1: return false
    i = 1
  while i < s.len:
    if s[i] notin {'0' .. '9'}: return false
    inc i
  true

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
  let lo = minValue
  let hi = maxValue
  r.addEventListener(inputNode, "change", proc() =
    let raw = r.typedValue(inputNode).strip()
    if not isIntegerString(raw):
      return
    var parsed: int
    try:
      parsed = parseInt(raw)
    except ValueError:
      return
    var clamped = parsed
    if clamped < lo: clamped = lo
    if clamped > hi: clamped = hi
    discard captured.setNumber(id, clamped))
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

  r.addEventListener(selectNode, "change", proc() =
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
