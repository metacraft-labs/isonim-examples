## settings_app/web/shell.nim — Layer-3 shell for the web target.
##
## EX-M11. The web shell's composition is deliberately *different* from
## the TUI accordion: a **sidebar + content pane** layout — the classic
## desktop-web settings pattern. The sidebar (`<nav>`) holds one entry
## per group; clicking an entry calls `vm.setActiveGroup(group.id)`. The
## content pane (`<section>`) renders the *active* group's header +
## items via the shared Layer-2 components. The non-active groups are
## *not* rendered into the pane — they show up only as nav entries.
##
## The shell builds the chrome (app root + sidebar + pane container)
## inside one `ui(renderer):` block; each sidebar entry is a
## `settingsSidebarEntry` call in it. The ``active`` class on each
## sidebar entry and the active group inside the pane are bound through
## `createRenderEffect` over ``vm.activeGroupId.val`` — clicking a sidebar
## entry (or a direct ``vm.setActiveGroup(id)`` call from a test)
## propagates through the reactive graph without any explicit rebuild
## call.
##
## This makes the 3-layer alternation visibly distinct across renderers:
## the same shared Layer-2 components drive an accordion on TUI, a
## sidebar+pane on web, and (in EX-M12) a grid on GPUI, by virtue of the
## per-platform Layer-3 shell composing the components into a different
## skeleton.
##
## Include-pattern (mirrors `task_app/core/views.nim` + the TUI shell):
## this file is *included* — never imported — by the Layer-4
## composition root (`settings_app/main_web.nim`). The composition root
## imports the web leaves and the DSL (`isonim/dsl/ui`) first, then
## includes the four shared components in order (toggle → number →
## choice → group), and finally includes this shell. Name resolution
## binds the leaf calls inside the shared components to the web leaves;
## the shell's group dispatch resolves against the included templates.
## `renderSettingsShell` is expanded where it is called, so its caller
## sees the DSL too (`main_web` exports it).
##
## Tree shape::
##
##   <div class="settings-app-web" data-app="settings-app">
##     <nav class="settings-sidebar">
##       <h1 class="settings-sidebar-title">Settings</h1>
##       <ul class="settings-group-list">
##         <li class="(active|)" data-group-id="appearance">
##           <button data-group-id="appearance">Appearance</button>
##         </li>
##         ...
##       </ul>
##     </nav>
##     <section class="settings-pane">
##       <div class="settings-status">…</div>  # a failed load / save
##       <section class="settings-group">    # active group only
##         <header class="settings-group-header">…</header>
##         <div class="settings-item">…</div>  # one per item
##         …
##       </section>
##     </section>
##   </div>
##
## The pane shows the active group as `renderSettingsGroup` builds it
## (the container, the header and one row per item), marked with the
## group's id and dimmed while the values shown are the catalog's
## defaults.

proc settingsSidebarEntry*[R](renderer: R; vmRef: SettingsVM;
                              g: SettingsGroup): auto =
  ## One sidebar entry: a `<li>` holding the button that makes `g` the
  ## active group. The ``active`` class and ``aria-pressed`` follow
  ## ``vm.activeGroupId``. A proc, so every entry's listener and effect
  ## capture that entry's own nodes and group id.
  let gid = g.id
  let caption = g.label
  var groupBtn: typeof(renderer.createElement("button"))
  let groupLi = ui(renderer):
    li(`data-group-id` = gid):
      button(class = "settings-group-button", `data-group-id` = gid,
             `type` = "button", ref = groupBtn):
        text caption
  let btn = groupBtn
  renderer.addEventListener(btn, "click", proc() =
    discard vmRef.setActiveGroup(gid))
  createRenderEffect proc() =
    let isActive = vmRef.activeGroupId.val == gid
    renderer.setAttribute(groupLi, "class",
                          (if isActive: "active" else: ""))
    if isActive:
      renderer.setAttribute(btn, "aria-pressed", "true")
    else:
      renderer.removeAttribute(btn, "aria-pressed")
  groupLi

template renderSettingsShell*(renderer, vmRef): untyped {.dirty.} =
  ## Build the full settings-app tree against the given renderer and
  ## ViewModel. Returns the root node.
  block:
    var pane: typeof(renderer.createElement("section"))
    let appRoot = ui(renderer):
      tdiv(class = "settings-app-web", `data-app` = "settings-app"):
        # ---- Sidebar: nav with one entry per group ------------------
        nav(class = "settings-sidebar"):
          h1(class = "settings-sidebar-title"):
            text "Settings"
          ul(class = "settings-group-list"):
            for g in vmRef.catalog.groups:
              settingsSidebarEntry(renderer, vmRef, g)
        # ---- Content pane: only the active group --------------------
        section(class = "settings-pane", ref = pane):
          # A failed load or save is reported above the group.
          statusLeaf(renderer, vmRef)

    # The pane's group section is rebuilt whenever `vm.activeGroupId`
    # changes — a `createRenderEffect` removes the previous section (if
    # any) and builds a fresh one for the new active group. Old per-item
    # event listeners are dropped along with the old DOM nodes.
    let paneNode = pane
    var currentPaneSection = renderer.createElement("section")
    var hasPaneSection = false

    createRenderEffect proc() =
      let activeId = vmRef.activeGroupId.val
      if hasPaneSection:
        renderer.removeChild(paneNode, currentPaneSection)
        hasPaneSection = false
      if vmRef.catalog.hasGroup(activeId):
        let activeGroup = vmRef.currentGroup
        let paneGroupNode = renderSettingsGroup(renderer, vmRef, activeGroup)
        renderer.setAttribute(paneGroupNode, "data-group-id",
                              activeGroup.id)
        # Dimmed while the values shown are the catalog's defaults.
        dimWhileProvisional(renderer, vmRef, paneGroupNode)
        renderer.appendChild(paneNode, paneGroupNode)
        currentPaneSection = paneGroupNode
        hasPaneSection = true

    appRoot

template selectGroup*(vmRef, groupId): untyped =
  ## Activate the group with `groupId`. Re-renders flow through the
  ## reactive graph (the shell's `createRenderEffect` over
  ## `activeGroupId`); tests call this through `vm.setActiveGroup`
  ## directly. The template exists so a sidebar pilot script reads
  ## naturally.
  discard vmRef.setActiveGroup(groupId)
