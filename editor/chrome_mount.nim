## isonim-examples/editor/chrome_mount.nim — mounts the editor-chrome
## showcase's stories live into the editor's preview.
##
## For a story of the "Editor Chrome / Icons" group, the mount hook builds
## the ViewModel of its editor state (made with the state's schema) and
## renders the View into the preview frame with the browser renderer. The
## editor disposes of the ViewModel when the story is left (the mount runs
## in its own root).
##
## Stories of other groups are not mounted here.

import isonim/editor/types
from isonim/editor/viewmodels import PreviewMountHook, PreviewMountHost

import editor_chrome/editor_states

proc isChromeStory*(story: StoryRef): bool =
  var state: ChromeEditorState
  findChromeEditorState(story.group, story.name, state)

when defined(js):
  import std/dom
  import isonim/core/owner
  import editor_chrome/web/dom_leaves

  proc chromePreviewMount*(story: StoryRef; host: PreviewMountHost) =
    var state: ChromeEditorState
    if not findChromeEditorState(story.group, story.name, state):
      return
    let vm = newChromeIconsVMFor(state)
    let r = DomRenderer(doc: host.ownerDocument)
    let root = renderChromeIconsView(r, vm, chromeIconsWebLeaves())
    r.setAttribute(root, "data-editor-state", state.name)
    host.appendChild(root)
    # The ViewModel owns a reactive root of its own; release it with the
    # mount.
    onCleanup proc() = vm.dispose()
else:
  let chromePreviewMount*: PreviewMountHook = nil
    ## Mounting needs a browser; native builds keep the document preview.
