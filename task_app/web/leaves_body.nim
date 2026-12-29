## task_app/web/leaves_body.nim — the web leaves of the task app, written
## once for every browser-shaped renderer.
##
## Included (not imported) by `task_app/web/leaves.nim` (over the headless
## `MockRenderer`, for tests and the web launcher) and by
## `task_app/web/dom_leaves.nim` (over the browser DOM, for the IsoNim
## Editor's live preview). The including module declares the renderer and
## node types as `LeafRenderer` and `LeafNode`, and the operations that
## differ between them:
##
## - `typedText(r, input)` — the text the user typed into an input;
## - `showText(r, input, text)` — show `text` in an input;
## - `Loading(r, parent, body, fallback)` — the renderer's loading boundary
##   (`isonim/core/loading`), which `taskList` puts the rows under.
##
## Each leaf builds its nodes in one `ui(r):` block, with its styles
## written as DSL attributes; the nodes its effects and listeners bind are
## named with `ref =`.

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

proc makeEnterSubmitHandler*(r: LeafRenderer; vm: TaskAppVM;
                             inp: LeafNode): proc(ev: LeafEvent) =
  ## Enter takes the same path as the Add Task button, once per press.
  ## Other keys do nothing. Auto-repeated `keydown` events while Enter is
  ## held down (`repeat` on the browser event) do nothing, so a pending
  ## save does not add duplicates before the input clears. While an input
  ## method is still composing (`isComposing`, or `keyCode == 229` on
  ## Safari after composition ends) Enter confirms the composition and
  ## does not add a task. The mock event has `key` and no `isComposing`
  ## or `repeat`; the including module supplies all three readers.
  let add = makeAddTaskHandler(r, vm, inp)
  result = proc(ev: LeafEvent) =
    if eventRepeat(ev): return
    if eventIsComposing(ev): return
    if eventKey(ev) != "Enter": return
    add()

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

const FontStack =
  "-apple-system, BlinkMacSystemFont, 'Inter', 'Segoe UI', system-ui, sans-serif"

proc appShell*(r: LeafRenderer; vm: TaskAppVM): LeafNode =
  ## Outer wrapper — dark canvas, default text colour, generous outer
  ## padding so the first row's card chrome breathes against the pane
  ## edge. Children (input / filter / list / summary) stack vertically
  ## with an 8 px rhythm.
  discard vm
  ui(r):
    tdiv(class = "task-app", background_color = ColorCanvas,
         color = ColorTextPrimary, font_family = FontStack,
         padding = "16px", display = "flex", flex_direction = "column",
         gap = "12px", min_height = "100%")

proc taskInput*(r: LeafRenderer; vm: TaskAppVM): LeafNode =
  ## Text input + add button. The input node is captured via the DSL
  ## `ref =` form; the click handler and the Enter key handler read the
  ## input's current value at submit time. The seeded `value` attribute
  ## mirrors `vm.inputText` through a `createRenderEffect` so a
  ## programmatic `vm.setInputText("…")` is reflected without rebuilding
  ## the node.
  ##
  ## The wrapper is a card-style row carrying the input and the Add CTA
  ## side by side. The input is bezel-less: it lives inside the card, so
  ## the surface and the input share one outer chrome (as on freya and
  ## cocoa). The CTA is content-hugging, indigo with white text; it sets
  ## both `background` and `background-color`, so any UA `buttonface`
  ## default is overridden, and `border: none`, so it stays filled.
  let s = leavesFor(vm)
  var inpRef, addBtnRef: LeafNode
  result = ui(r):
    tdiv(class = "task-input", display = "flex", align_items = "center",
         gap = "10px", background_color = ColorSurface,
         border = "1px solid " & ColorSurfaceBorder, border_radius = "10px",
         padding = "12px 16px"):
      input(`type` = "text", placeholder = "New task...", ref = inpRef,
            flex = "1", background_color = "transparent",
            color = ColorTextPrimary, border = "0", outline = "none",
            font_size = "14px", font_family = "inherit")
      button(ref = addBtnRef, background = ColorAccent,
             background_color = ColorAccent, color = ColorWhite,
             border = "none", padding = "8px 16px", border_radius = "6px",
             font_size = "13px", font_weight = "600",
             font_family = "inherit", cursor = "pointer",
             min_width = "110px", text_align = "center"):
        text "Add Task"
  s.inputNode = inpRef

  let inputRef = inpRef
  createRenderEffect proc() =
    r.showText(inputRef, vm.inputText.val)
  r.addEventListener(addBtnRef, "click",
                     makeAddTaskHandler(r, vm, inpRef))
  r.addEventListener(inpRef, "keydown",
                     makeEnterSubmitHandler(r, vm, inpRef))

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

const FilterModes = [fmAll, fmActive, fmCompleted]

proc filterBar*(r: LeafRenderer; vm: TaskAppVM): LeafNode =
  ## Three filter buttons in a content-hugging pill row with a 6 px gap:
  ## pill-shaped, content-hugging width, 4×12 px padding (8-px rhythm).
  ## The active chip's indigo accent is driven by a `createRenderEffect`
  ## over `vm.filter` so flipping the signal updates the chip without
  ## rebuilding the bar.
  let s = leavesFor(vm)
  var buttons: array[FilterModes.len, LeafNode]
  result = ui(r):
    tdiv(class = "filter-bar", display = "flex", gap = "6px",
         align_self = "flex-start"):
      for i, fm in FilterModes:
        let lbl = $fm
        button(ref = buttons[i], `data-filter` = lbl.toLowerAscii,
               padding = "4px 12px", border_radius = "6px",
               font_size = "12px", font_weight = "500",
               font_family = "inherit", min_width = "80px",
               text_align = "center", cursor = "pointer"):
          text lbl

  s.filterNodes = @[]
  for i, fm in FilterModes:
    let btn = buttons[i]
    s.filterNodes.add btn
    makeFilterSelectionEffect(r, vm, btn, fm)
    r.addEventListener(btn, "click",
                       makeFilterClickHandler(vm, fm))

proc renderTaskRow(r: LeafRenderer; vm: TaskAppVM; t: Task): LeafNode =
  ## Build a single task row. Each row is its own card surface with
  ## border-radius 8px and 12×16 px padding; the `task-list` parent
  ## supplies the 8-px vertical gap between rows. The toggle is a
  ## small (~20 px) rounded box that flips to indigo fill with a
  ## white checkmark when the task is completed. The remove button is a
  ## tertiary affordance — small, muted, no background fill.
  let taskId = t.id
  let completed = t.completed
  let marker = if completed: "✓" else: ""
  let caption = t.name
  var toggleBtn, removeBtn: LeafNode
  result = ui(r):
    li(`data-task-id` = $taskId, display = "flex", align_items = "center",
       gap = "12px", background_color = ColorSurface,
       border = "1px solid " & ColorSurfaceBorder, border_radius = "8px",
       padding = "12px 16px", list_style = "none"):
      button(ref = toggleBtn, width = "20px", height = "20px",
             padding = "0", border_radius = "5px", display = "inline-flex",
             align_items = "center", justify_content = "center",
             font_size = "12px", font_weight = "700", cursor = "pointer",
             flex_shrink = "0",
             background_color = (if completed: ColorAccent else: "transparent"),
             border = "1px solid " &
               (if completed: ColorAccent else: ColorCheckBorder),
             color = (if completed: ColorWhite else: "transparent")):
        text marker
      span(flex = "1", font_size = "14px", line_height = "1.4",
           color = (if completed: ColorTextMuted else: ColorTextPrimary),
           text_decoration = (if completed: "line-through" else: "none")):
        text caption
      button(ref = removeBtn, width = "20px", height = "20px",
             padding = "0", background_color = "transparent", border = "0",
             color = ColorTextMuted, font_size = "16px", line_height = "1",
             cursor = "pointer", flex_shrink = "0", border_radius = "4px"):
        text "×"

  r.addEventListener(toggleBtn, "click",
                     makeToggleHandler(vm, taskId))
  r.addEventListener(removeBtn, "click",
                     makeRemoveHandler(vm, taskId))

proc emptyListText(filter: FilterMode): string =
  case filter
  of fmAll:       "(no tasks yet)"
  of fmActive:    "(no active tasks)"
  of fmCompleted: "(no completed tasks)"

proc placeholderRow(r: LeafRenderer; vm: TaskAppVM): LeafNode =
  ## Placeholder shown when `vm.visibleTasks` is empty. The text reflects
  ## the current filter (the DSL keeps it in step with `vm.filter`).
  ui(r):
    li(font_style = "italic", color = ColorTextMuted,
       padding = "12px 16px", background_color = ColorSurface,
       border = "1px solid " & ColorSurfaceBorder, border_radius = "8px",
       list_style = "none"):
      text emptyListText(vm.filter.val)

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
    ul(class = "task-list", ref = listRef, display = "flex",
       flex_direction = "column", gap = "8px", padding = "0", margin = "0",
       list_style = "none")
  s.listNode = listRef
  s.listWidth = 30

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
  ui(r):
    tdiv(`data-testid` = "task-list-loading", `aria-busy` = "true",
         display = "flex", flex_direction = "column", gap = "8px"):
      for _ in 0 ..< 3:
        tdiv(class = "task-row-skeleton", height = "20px",
             padding = "12px 16px", background_color = ColorSurface,
             border = "1px solid " & ColorSurfaceBorder,
             border_radius = "8px")

proc loadErrorBox(r: LeafRenderer; vm: TaskAppVM; message: string): LeafNode =
  ## The error boundary's fallback: why the list could not be read, and
  ## Retry, which loads it again (`reload`).
  var retryRef: LeafNode
  let shownMessage = "Could not load the tasks: " & message
  result = ui(r):
    tdiv(`data-testid` = "load-error", role = "alert", display = "flex",
         align_items = "center", gap = "12px", padding = "12px 16px",
         color = ColorDanger, background_color = ColorSurface,
         border = "1px solid " & ColorSurfaceBorder, border_radius = "8px"):
      span:
        text shownMessage
      button(`data-testid` = "retry", ref = retryRef):
        text "Retry"
  r.addEventListener(retryRef, "click", proc() = vm.reload())

proc writeErrorText(vm: TaskAppVM): string =
  let error = vm.lastError.val
  if error.isSome: "Could not save: " & error.get else: ""

proc writeErrorLine(r: LeafRenderer; vm: TaskAppVM): LeafNode =
  ## The last failed write's message (`lastError`), with Dismiss; hidden
  ## while there is none. The list itself stays as it was.
  var dismissRef: LeafNode
  result = ui(r):
    tdiv(`data-testid` = "write-error", role = "status",
         align_items = "center", gap = "12px", font_size = "13px",
         color = ColorDanger,
         display = (if vm.lastError.val.isSome: "flex" else: "none")):
      span:
        text writeErrorText(vm)
      button(`data-testid` = "dismiss-write-error", ref = dismissRef):
        text "Dismiss"
  r.addEventListener(dismissRef, "click", proc() = vm.dismissError())

proc taskList*(r: LeafRenderer; vm: TaskAppVM): LeafNode =
  ## The task list with its loading and failure display. While the list
  ## has not arrived a loading boundary shows `loadingRows` in its place;
  ## a failed read shows `loadErrorBox` with Retry (an error boundary
  ## around it); a failed write shows `writeErrorLine` under the list. The
  ## rows themselves (`taskRows`) are built once, so a write's quiet
  ## re-read keeps the same list on screen.
  result = ui(r):
    tdiv(class = "task-list-area", display = "flex",
         flex_direction = "column", gap = "8px")
  errorBoundary(r, result,
    proc(): LeafNode =
      let box = ui(r):
        tdiv(class = "task-list-body")
      Loading(r, box,
        proc(): LeafNode = taskRows(r, vm),
        proc(): LeafNode = loadingRows(r))
      box,
    proc(err: ref CatchableError): LeafNode = loadErrorBox(r, vm, err.msg))
  # After the boundary's content, so the line sits under the list.
  r.appendChild(result, writeErrorLine(r, vm))

proc summaryBar*(r: LeafRenderer; vm: TaskAppVM): LeafNode =
  ## "N of M remaining" footer. The inner span's text follows
  ## `vm.summary` (the DSL keeps it in step), so any mutation surfaces
  ## here without a rebuild. A 1 px top border separates the summary from
  ## the task list above (carries the cross-renderer "metadata footer"
  ## convention through to the web target).
  let s = leavesFor(vm)
  var summaryRef: LeafNode
  result = ui(r):
    footer(class = "task-summary", ref = summaryRef, display = "flex",
           justify_content = "space-between", align_items = "center",
           font_size = "12px", color = ColorTextMuted, padding_top = "12px",
           margin_top = "4px", border_top = "1px solid " & ColorSurfaceBorder):
      span:
        text vm.summary.val
  s.summaryNode = summaryRef
