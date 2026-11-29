## task_app/web/leaves_body.nim — the web leaves of the task app, written
## once for every browser-shaped renderer.
##
## Included (not imported) by `task_app/web/leaves.nim` (over the headless
## `MockRenderer`, for tests and the web launcher) and by
## `task_app/web/dom_leaves.nim` (over the browser DOM, for the IsoNim
## Editor's live preview). The including module declares the renderer and
## node types as `LeafRenderer` and `LeafNode`, and the three operations
## that differ between them:
##
## - `typedText(r, input)` — the text the user typed into an input;
## - `showText(r, input, text)` — show `text` in an input;
## - `childAt(r, node, i)` — the `i`-th child element;
## - `Loading(r, parent, body, fallback)` — the renderer's loading boundary
##   (`isonim/core/loading`), which `taskList` puts the rows under.

type
  TaskAppWebLeavesState* = ref object
    ## Per-VM bookkeeping for the web target. The composition root
    ## registers one of these through `leavesFor(vm)` so tests can still
    ## probe the canonical leaf nodes (`inputNode`, `listNode`,
    ## `summaryNode`, `filterNodes`) directly.
    inputNode*: LeafNode
    listNode*: LeafNode
    summaryNode*: LeafNode
    filterNodes*: seq[LeafNode]
    listWidth*: int

var webLeavesTable {.threadvar.}: seq[tuple[vm: TaskAppVM;
                                            state: TaskAppWebLeavesState]]

proc leavesFor*(vm: TaskAppVM): TaskAppWebLeavesState =
  for entry in webLeavesTable:
    if entry.vm == vm: return entry.state
  result = TaskAppWebLeavesState(filterNodes: @[], listWidth: 30)
  webLeavesTable.add (vm: vm, state: result)

proc resetWebLeaves*() =
  webLeavesTable.setLen(0)

proc forgetLeaves*(vm: TaskAppVM) =
  ## Drop the bookkeeping kept for `vm` (when its View is unmounted).
  for i in countdown(webLeavesTable.high, 0):
    if webLeavesTable[i].vm == vm: webLeavesTable.delete(i)

# ----------------------------------------------------------------------------
# Design tokens — kept in lock-step with the cocoa / freya / gpui leaves
# so every renderer reaches for the same palette and the cross-backend
# review reads "same intent, native idiom" instead of "different demo".
# ----------------------------------------------------------------------------

const
  ColorCanvas       = "#0F1117"
  ColorSurface      = "#1d1d28"
  ColorSurfaceBorder = "#25263A"
  ColorTextPrimary  = "#E8E9F0"
  ColorTextMuted    = "#A0A2B0"
  ColorAccent       = "#7c7aed"
  ColorWhite        = "#FFFFFF"
  ColorChipBorder   = "rgba(255, 255, 255, 0.08)"
  ColorCheckBorder  = "rgba(255, 255, 255, 0.20)"
  ColorDanger       = "#f87171"

# ----------------------------------------------------------------------------
# Closure factories — top-level so loop-variable aliasing can't bite.
# ----------------------------------------------------------------------------

proc makeAddTaskHandler(r: LeafRenderer; vm: TaskAppVM;
                        inp: LeafNode): proc() =
  ## The input shows `inputText` (`taskInput`), so it empties when the
  ## ViewModel clears the draft, once the task is saved; a failed save
  ## keeps it.
  result = proc() =
    vm.setInputText(r.typedText(inp))
    vm.submitDraft()

proc makeFilterClickHandler(vm: TaskAppVM; fm: FilterMode): proc() =
  result = proc() =
    vm.setFilter(fm)

proc makeToggleHandler(vm: TaskAppVM; id: int): proc() =
  result = proc() = vm.toggleTask(id)

proc makeRemoveHandler(vm: TaskAppVM; id: int): proc() =
  result = proc() = vm.removeTask(id)

# ----------------------------------------------------------------------------
# Layer-1 leaf procs
# ----------------------------------------------------------------------------

proc appShell*(r: LeafRenderer; vm: TaskAppVM): LeafNode =
  ## Outer wrapper — dark canvas, default text colour, generous outer
  ## padding so the first row's card chrome breathes against the pane
  ## edge. Children (input / filter / list / summary) stack vertically
  ## with an 8 px rhythm.
  discard vm
  result = ui(r):
    tdiv(class = "task-app")
  r.setStyle(result, "background-color", ColorCanvas)
  r.setStyle(result, "color", ColorTextPrimary)
  r.setStyle(result, "font-family",
             "-apple-system, BlinkMacSystemFont, 'Inter', 'Segoe UI', system-ui, sans-serif")
  r.setStyle(result, "padding", "16px")
  r.setStyle(result, "display", "flex")
  r.setStyle(result, "flex-direction", "column")
  r.setStyle(result, "gap", "12px")
  r.setStyle(result, "min-height", "100%")

proc taskInput*(r: LeafRenderer; vm: TaskAppVM): LeafNode =
  ## Text input + add button. The input node is captured via the DSL
  ## `ref =` form; the click handler reads the input's current value at
  ## submit time. The seeded `value` attribute mirrors `vm.inputText`
  ## through a `createRenderEffect` so a programmatic
  ## `vm.setInputText("…")` is reflected without rebuilding the node.
  let s = leavesFor(vm)
  var inpRef, addBtnRef: LeafNode
  result = ui(r):
    tdiv(class = "task-input"):
      input(`type` = "text", placeholder = "New task...",
            ref = inpRef)
      button(ref = addBtnRef):
        text "Add Task"
  s.inputNode = inpRef

  # Wrapper — card-style row carrying input + Add CTA side by side.
  r.setStyle(result, "display", "flex")
  r.setStyle(result, "align-items", "center")
  r.setStyle(result, "gap", "10px")
  r.setStyle(result, "background-color", ColorSurface)
  r.setStyle(result, "border", "1px solid " & ColorSurfaceBorder)
  r.setStyle(result, "border-radius", "10px")
  r.setStyle(result, "padding", "12px 16px")

  # Input field — bezel-less; lives inside the card so the surface and
  # input share one outer chrome (mirrors freya / cocoa).
  r.setStyle(inpRef, "flex", "1")
  r.setStyle(inpRef, "background-color", "transparent")
  r.setStyle(inpRef, "color", ColorTextPrimary)
  r.setStyle(inpRef, "border", "0")
  r.setStyle(inpRef, "outline", "none")
  r.setStyle(inpRef, "font-size", "14px")
  r.setStyle(inpRef, "font-family", "inherit")

  # Add Task CTA — content-hugging, indigo accent, white text. Round-10
  # uses both `background` and `background-color` so any UA `buttonface`
  # default is fully overridden, and sets `border: none` to keep the
  # CTA filled (no UA outline-only fallback).
  r.setStyle(addBtnRef, "background", ColorAccent)
  r.setStyle(addBtnRef, "background-color", ColorAccent)
  r.setStyle(addBtnRef, "color", ColorWhite)
  r.setStyle(addBtnRef, "border", "none")
  r.setStyle(addBtnRef, "padding", "8px 16px")
  r.setStyle(addBtnRef, "border-radius", "6px")
  r.setStyle(addBtnRef, "font-size", "13px")
  r.setStyle(addBtnRef, "font-weight", "600")
  r.setStyle(addBtnRef, "font-family", "inherit")
  r.setStyle(addBtnRef, "cursor", "pointer")
  r.setStyle(addBtnRef, "min-width", "110px")
  r.setStyle(addBtnRef, "text-align", "center")

  let inputRef = inpRef
  createRenderEffect proc() =
    r.showText(inputRef, vm.inputText.val)
  r.addEventListener(addBtnRef, "click",
                     makeAddTaskHandler(r, vm, inpRef))

proc makeFilterSelectionEffect(r: LeafRenderer; vm: TaskAppVM;
                               btn: LeafNode; fm: FilterMode) =
  ## Top-level factory so the captured `fm` / `btn` cannot alias a loop
  ## variable in `filterBar`. The active chip flips to indigo fill +
  ## white text; inactive chips fall back to transparent fill with a
  ## subtle border + muted text.
  createRenderEffect proc() =
    if vm.filter.val == fm:
      r.setAttribute(btn, "aria-pressed", "true")
      r.setStyle(btn, "background-color", ColorAccent)
      r.setStyle(btn, "color", ColorWhite)
      r.setStyle(btn, "border", "1px solid " & ColorAccent)
    else:
      r.removeAttribute(btn, "aria-pressed")
      r.setStyle(btn, "background-color", "transparent")
      r.setStyle(btn, "color", ColorTextMuted)
      r.setStyle(btn, "border", "1px solid " & ColorChipBorder)

proc filterBar*(r: LeafRenderer; vm: TaskAppVM): LeafNode =
  ## Three filter buttons. The active chip's indigo accent is driven by
  ## a `createRenderEffect` over `vm.filter` so flipping the signal
  ## updates the chip without rebuilding the bar.
  let s = leavesFor(vm)
  s.filterNodes = @[]
  result = ui(r):
    tdiv(class = "filter-bar"):
      for fm in [fmAll, fmActive, fmCompleted]:
        let lbl = $fm
        button:
          text lbl

  # Filter bar layout — content-hugging pill row with 6 px gap.
  r.setStyle(result, "display", "flex")
  r.setStyle(result, "gap", "6px")
  r.setStyle(result, "align-self", "flex-start")

  for i, fm in [fmAll, fmActive, fmCompleted]:
    let btn = r.childAt(result, i)
    s.filterNodes.add btn
    r.setAttribute(btn, "data-filter", ($fm).toLowerAscii)

    # Pill shape, content-hugging width, 4×12 px padding (8-px rhythm).
    r.setStyle(btn, "padding", "4px 12px")
    r.setStyle(btn, "border-radius", "6px")
    r.setStyle(btn, "font-size", "12px")
    r.setStyle(btn, "font-weight", "500")
    r.setStyle(btn, "font-family", "inherit")
    r.setStyle(btn, "min-width", "80px")
    r.setStyle(btn, "text-align", "center")
    r.setStyle(btn, "cursor", "pointer")

    makeFilterSelectionEffect(r, vm, btn, fm)
    r.addEventListener(btn, "click",
                       makeFilterClickHandler(vm, fm))

proc renderTaskRow(r: LeafRenderer; vm: TaskAppVM; t: Task): LeafNode =
  ## Build a single task row. Each row is its own card surface with
  ## border-radius 8px and 12×16 px padding; the `task-list` parent
  ## supplies the 8-px vertical gap between rows. The toggle is a
  ## small (~20 px) rounded box that flips to indigo fill with a
  ## white checkmark when the task is completed.
  let taskId = t.id
  let completed = t.completed
  let marker = if completed: "✓" else: ""
  let display = t.name
  result = ui(r):
    li(`data-task-id` = $taskId):
      button:
        text marker
      span:
        text display
      button:
        text "×"

  # Row card surface — distinct from canvas, comfortable inner padding,
  # 8-px rhythm courtesy of the parent `task-list` gap.
  r.setStyle(result, "display", "flex")
  r.setStyle(result, "align-items", "center")
  r.setStyle(result, "gap", "12px")
  r.setStyle(result, "background-color", ColorSurface)
  r.setStyle(result, "border", "1px solid " & ColorSurfaceBorder)
  r.setStyle(result, "border-radius", "8px")
  r.setStyle(result, "padding", "12px 16px")
  r.setStyle(result, "list-style", "none")

  let toggleBtn = r.childAt(result, 0)
  # ~20 px rounded checkbox. Completed → indigo fill + white tick.
  r.setStyle(toggleBtn, "width", "20px")
  r.setStyle(toggleBtn, "height", "20px")
  r.setStyle(toggleBtn, "padding", "0")
  r.setStyle(toggleBtn, "border-radius", "5px")
  r.setStyle(toggleBtn, "display", "inline-flex")
  r.setStyle(toggleBtn, "align-items", "center")
  r.setStyle(toggleBtn, "justify-content", "center")
  r.setStyle(toggleBtn, "font-size", "12px")
  r.setStyle(toggleBtn, "font-weight", "700")
  r.setStyle(toggleBtn, "cursor", "pointer")
  r.setStyle(toggleBtn, "flex-shrink", "0")
  if completed:
    r.setStyle(toggleBtn, "background-color", ColorAccent)
    r.setStyle(toggleBtn, "border", "1px solid " & ColorAccent)
    r.setStyle(toggleBtn, "color", ColorWhite)
  else:
    r.setStyle(toggleBtn, "background-color", "transparent")
    r.setStyle(toggleBtn, "border", "1px solid " & ColorCheckBorder)
    r.setStyle(toggleBtn, "color", "transparent")

  let label = r.childAt(result, 1)
  r.setStyle(label, "flex", "1")
  r.setStyle(label, "font-size", "14px")
  r.setStyle(label, "line-height", "1.4")
  if completed:
    r.setStyle(label, "color", ColorTextMuted)
    r.setStyle(label, "text-decoration", "line-through")
  else:
    r.setStyle(label, "color", ColorTextPrimary)
    r.setStyle(label, "text-decoration", "none")

  let removeBtn = r.childAt(result, 2)
  # Tertiary affordance — small, muted, no background fill.
  r.setStyle(removeBtn, "width", "20px")
  r.setStyle(removeBtn, "height", "20px")
  r.setStyle(removeBtn, "padding", "0")
  r.setStyle(removeBtn, "background-color", "transparent")
  r.setStyle(removeBtn, "border", "0")
  r.setStyle(removeBtn, "color", ColorTextMuted)
  r.setStyle(removeBtn, "font-size", "16px")
  r.setStyle(removeBtn, "line-height", "1")
  r.setStyle(removeBtn, "cursor", "pointer")
  r.setStyle(removeBtn, "flex-shrink", "0")
  r.setStyle(removeBtn, "border-radius", "4px")

  r.addEventListener(toggleBtn, "click",
                     makeToggleHandler(vm, taskId))
  r.addEventListener(removeBtn, "click",
                     makeRemoveHandler(vm, taskId))

proc placeholderRow(r: LeafRenderer; vm: TaskAppVM): LeafNode =
  ## Placeholder shown when `vm.visibleTasks` is empty. The text reflects
  ## the current filter via `createRenderEffect`.
  result = ui(r):
    li()
  r.setStyle(result, "font-style", "italic")
  r.setStyle(result, "color", ColorTextMuted)
  r.setStyle(result, "padding", "12px 16px")
  r.setStyle(result, "background-color", ColorSurface)
  r.setStyle(result, "border", "1px solid " & ColorSurfaceBorder)
  r.setStyle(result, "border-radius", "8px")
  r.setStyle(result, "list-style", "none")
  let row = result
  let txtNode = r.createTextNode("")
  r.appendChild(row, txtNode)
  createRenderEffect proc() =
    let placeholder =
      case vm.filter.val
      of fmAll:       "(no tasks yet)"
      of fmActive:    "(no active tasks)"
      of fmCompleted: "(no completed tasks)"
    r.setTextContent(txtNode, placeholder)

proc taskRows(r: LeafRenderer; vm: TaskAppVM): LeafNode =
  ## The list itself: one row per visible task, or the empty-state row.
  ## Built once, under the loading boundary; `forEachKeyed` watches
  ## `vm.visibleTasks` and reconciles the rows when tasks are added,
  ## removed, toggled or filtered. The empty-state effect reads the list
  ## with `read`, so it waits while the list has not arrived (the boundary
  ## shows the loading rows instead) and fails when the read failed (the
  ## error boundary shows the error): an empty list is only ever reported
  ## once the service has said so.
  let s = leavesFor(vm)
  var listRef: LeafNode
  result = ui(r):
    ul(class = "task-list", ref = listRef)
  s.listNode = listRef
  s.listWidth = 30

  r.setStyle(listRef, "display", "flex")
  r.setStyle(listRef, "flex-direction", "column")
  r.setStyle(listRef, "gap", "8px")
  r.setStyle(listRef, "padding", "0")
  r.setStyle(listRef, "margin", "0")
  r.setStyle(listRef, "list-style", "none")

  var placeholder: LeafNode = nil
  let listNode = listRef
  createRenderEffect proc() =
    discard vm.tasks.read
    let visible = vm.visibleTasks
    if visible.len == 0 and placeholder == nil:
      placeholder = placeholderRow(r, vm)
      r.appendChild(listNode, placeholder)
    elif visible.len > 0 and placeholder != nil:
      r.removeChild(listNode, placeholder)
      placeholder = nil

  forEachKeyed(r, listNode,
    proc(): seq[Task] = vm.visibleTasks,
    proc(item: proc(): Task; index: proc(): int): LeafNode =
      renderTaskRow(r, vm, item()))

proc loadingRows(r: LeafRenderer): LeafNode =
  ## The loading boundary's fallback: three blank rows in the rows' card
  ## chrome, shown until the list arrives.
  result = ui(r):
    tdiv(`data-testid` = "task-list-loading", `aria-busy` = "true")
  r.setStyle(result, "display", "flex")
  r.setStyle(result, "flex-direction", "column")
  r.setStyle(result, "gap", "8px")
  for _ in 0 ..< 3:
    let row = ui(r):
      tdiv(class = "task-row-skeleton")
    r.setStyle(row, "height", "20px")
    r.setStyle(row, "padding", "12px 16px")
    r.setStyle(row, "background-color", ColorSurface)
    r.setStyle(row, "border", "1px solid " & ColorSurfaceBorder)
    r.setStyle(row, "border-radius", "8px")
    r.appendChild(result, row)

proc loadErrorBox(r: LeafRenderer; vm: TaskAppVM; message: string): LeafNode =
  ## The error boundary's fallback: why the list could not be read, and
  ## Retry, which loads it again (`reload`).
  var retryRef: LeafNode
  let shownMessage = "Could not load the tasks: " & message
  result = ui(r):
    tdiv(`data-testid` = "load-error", role = "alert"):
      span:
        text shownMessage
      button(`data-testid` = "retry", ref = retryRef):
        text "Retry"
  r.setStyle(result, "display", "flex")
  r.setStyle(result, "align-items", "center")
  r.setStyle(result, "gap", "12px")
  r.setStyle(result, "padding", "12px 16px")
  r.setStyle(result, "color", ColorDanger)
  r.setStyle(result, "background-color", ColorSurface)
  r.setStyle(result, "border", "1px solid " & ColorSurfaceBorder)
  r.setStyle(result, "border-radius", "8px")
  r.addEventListener(retryRef, "click", proc() = vm.reload())

proc writeErrorLine(r: LeafRenderer; vm: TaskAppVM): LeafNode =
  ## The last failed write's message (`lastError`), with Dismiss; hidden
  ## while there is none. The list itself stays as it was.
  var textRef, dismissRef: LeafNode
  result = ui(r):
    tdiv(`data-testid` = "write-error", role = "status"):
      span(ref = textRef)
      button(`data-testid` = "dismiss-write-error", ref = dismissRef):
        text "Dismiss"
  r.setStyle(result, "align-items", "center")
  r.setStyle(result, "gap", "12px")
  r.setStyle(result, "font-size", "13px")
  r.setStyle(result, "color", ColorDanger)
  let line = result
  let txtNode = r.createTextNode("")
  r.appendChild(textRef, txtNode)
  createRenderEffect proc() =
    let error = vm.lastError.val
    r.setStyle(line, "display", (if error.isSome: "flex" else: "none"))
    r.setTextContent(txtNode,
      if error.isSome: "Could not save: " & error.get else: "")
  r.addEventListener(dismissRef, "click", proc() = vm.dismissError())

proc taskList*(r: LeafRenderer; vm: TaskAppVM): LeafNode =
  ## The task list with its loading and failure display. While the list
  ## has not arrived a loading boundary shows `loadingRows` in its place;
  ## a failed read shows `loadErrorBox` with Retry (an error boundary
  ## around it); a failed write shows `writeErrorLine` under the list. The
  ## rows themselves (`taskRows`) are built once, so a write's quiet
  ## re-read keeps the same list on screen.
  result = ui(r):
    tdiv(class = "task-list-area")
  r.setStyle(result, "display", "flex")
  r.setStyle(result, "flex-direction", "column")
  r.setStyle(result, "gap", "8px")
  errorBoundary(r, result,
    proc(): LeafNode =
      let box = ui(r):
        tdiv(class = "task-list-body")
      Loading(r, box,
        proc(): LeafNode = taskRows(r, vm),
        proc(): LeafNode = loadingRows(r))
      box,
    proc(err: ref CatchableError): LeafNode = loadErrorBox(r, vm, err.msg))
  r.appendChild(result, writeErrorLine(r, vm))

proc summaryBar*(r: LeafRenderer; vm: TaskAppVM): LeafNode =
  ## "N of M remaining" footer. The inner span's text is driven by a
  ## `createRenderEffect` over `vm.tasks`, so any mutation surfaces here
  ## without a rebuild. A 1 px top border separates the summary from the
  ## task list above (carries the cross-renderer "metadata footer"
  ## convention through to the web target).
  let s = leavesFor(vm)
  var summaryRef: LeafNode
  result = ui(r):
    footer(class = "task-summary", ref = summaryRef)
  s.summaryNode = summaryRef

  r.setStyle(summaryRef, "display", "flex")
  r.setStyle(summaryRef, "justify-content", "space-between")
  r.setStyle(summaryRef, "align-items", "center")
  r.setStyle(summaryRef, "font-size", "12px")
  r.setStyle(summaryRef, "color", ColorTextMuted)
  r.setStyle(summaryRef, "padding-top", "12px")
  r.setStyle(summaryRef, "margin-top", "4px")
  r.setStyle(summaryRef, "border-top", "1px solid " & ColorSurfaceBorder)

  let row = r.createElement("span")
  let txtNode = r.createTextNode("")
  r.appendChild(row, txtNode)
  r.appendChild(summaryRef, row)
  createRenderEffect proc() =
    r.setTextContent(txtNode, vm.summary.val)
