## isonim-examples/editor/settings_mount.nim — mounts the settings app's
## stories live into the editor's preview.
##
## For a story of a settings app group ("Settings App / Pages" and the
## component groups), the mount hook builds the ViewModel of its editor
## state (the stand-in with the state's parameters, behind the state's
## network profile, opening on the state's group) and renders the View, or
## the story's one group or item, into the preview frame with the browser
## renderer. Every control works: toggles flip, numbers clamp, choices
## change, and the state's failures and connection apply. The editor
## disposes of the ViewModel and its effects when the story is left (the
## mount runs in its own root).
##
## Stories of other groups are not mounted here.

import isonim/editor/types
from isonim/editor/viewmodels import PreviewMountHook, PreviewMountHost

import settings_app/editor_states

proc isSettingsStory*(story: StoryRef): bool =
  var state: SettingsEditorState
  findSettingsEditorState(story.group, story.name, state)

when defined(js):
  import std/dom
  import isonim/core/owner
  import isonim/dsl/ui  # the shell is written with the DSL
  import settings_app/web/dom_leaves

  include settings_app/components/toggle_item
  include settings_app/components/number_item
  include settings_app/components/choice_item
  include settings_app/components/group
  include settings_app/web/shell

  proc renderItem(r: DomRenderer; vm: SettingsVM;
                  it: SettingsItem): DomElement =
    case it.kind
    of sikToggle: renderToggleItem(r, vm, it)
    of sikNumber: renderNumberItem(r, vm, it)
    of sikChoice: renderChoiceItem(r, vm, it)

  proc renderPart(r: DomRenderer; vm: SettingsVM;
                  state: SettingsEditorState): DomElement =
    case state.part
    of SettingsViewPart.app: renderSettingsShell(r, vm)
    of SettingsViewPart.group:
      let g = vm.catalog.findGroup(state.target)
      renderSettingsGroup(r, vm, g)
    of SettingsViewPart.item:
      renderItem(r, vm, vm.catalog.findItem(state.target))

  proc settingsPreviewMount*(story: StoryRef; host: PreviewMountHost) =
    var state: SettingsEditorState
    if not findSettingsEditorState(story.group, story.name, state):
      return
    let vm = newSettingsVMFor(state)
    let r = DomRenderer(doc: host.ownerDocument)
    let root = renderPart(r, vm, state)
    r.setAttribute(root, "data-editor-state", state.name)
    r.setAttribute(root, "data-network-profile", state.profile.name)
    host.appendChild(root)
    # The ViewModel owns a reactive root of its own; release it with the
    # mount.
    onCleanup proc() = vm.dispose()
else:
  let settingsPreviewMount*: PreviewMountHook = nil
    ## Mounting needs a browser; native builds keep the document preview.
