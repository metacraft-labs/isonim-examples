## editor_chrome/web/main.nim — Layer-4 composition root for the
## chrome-icons showcase on the web target.
##
## Wires the shared VM + view template to the web leaves and exposes
## ``buildChromeIconsApp`` for tests + the editor-instance launcher.
## The chrome-icons demo is preview-only — no event listeners are
## installed by the leaves. The editor shows it live
## (``editor/chrome_mount.nim``), one story per editor state
## (``editor_chrome/editor_states.nim``).

import isonim/testing/mock_dom

import editor_chrome/core/types
import editor_chrome/core/vm
import editor_chrome/core/views
import editor_chrome/web/leaves

export types, vm, views, leaves, mock_dom

proc buildChromeIconsApp*(r: MockRenderer;
                          v: ChromeIconsReactiveVM): MockNode =
  ## Build the chrome-icons showcase tree and return the root node.
  ## Tests call this directly when they already own a renderer.
  renderChromeIconsView(r, v, chromeIconsWebLeaves())

when isMainModule:
  let v = createChromeIconsVM()
  let r = MockRenderer()
  let root = buildChromeIconsApp(r, v)
  echo "Chrome-icons web mounted; root.tag=", root.tag
  echo "Icon set: ", v.iconSetId.val
  echo "Chat count: ", v.chatCount.val
  echo "Active index: ", v.activeIndex.val
  echo "Status dots: ", v.showStatus.val
