## isonim-examples/editor/task_mount.nim — mounts the task app's stories
## live into the editor's preview.
##
## For a story of a task app group ("Task App / Pages" and the component
## groups), the mount hook builds the ViewModel of its editor state (the
## stand-in with the state's parameters, behind the state's network
## profile, opening on the state's filter and draft) and renders the View,
## or the story's one component, into the preview frame with the browser
## renderer. Every control works: tasks can be added, toggled, removed and
## cleared, and the state's failures and connection apply. The editor
## disposes of the ViewModel and its effects when the story is left (the
## mount runs in its own root).
##
## Stories of other groups are not mounted here.

import isonim/editor/types
from isonim/editor/viewmodels import PreviewMountHook, PreviewMountHost

import task_app/editor_states

proc isTaskStory*(story: StoryRef): bool =
  var state: TaskEditorState
  findTaskEditorState(story.group, story.name, state)

when defined(js):
  import std/dom
  import isonim/core/owner
  import task_app/web/dom_leaves

  include task_app/core/views

  proc renderPart(r: DomRenderer; vm: TaskAppVM;
                  part: TaskViewPart): DomElement =
    case part
    of TaskViewPart.app: renderTaskApp(r, vm)
    of TaskViewPart.input: taskInput(r, vm)
    of TaskViewPart.filterBar: filterBar(r, vm)
    of TaskViewPart.list: taskList(r, vm)
    of TaskViewPart.summary: summaryBar(r, vm)

  proc taskPreviewMount*(story: StoryRef; host: PreviewMountHost) =
    var state: TaskEditorState
    if not findTaskEditorState(story.group, story.name, state):
      return
    let vm = newTaskVMFor(state)
    let r = DomRenderer(doc: host.ownerDocument)
    let root = renderPart(r, vm, state.part)
    r.setAttribute(root, "data-editor-state", state.name)
    r.setAttribute(root, "data-network-profile", state.profile.name)
    host.appendChild(root)
    # The ViewModel owns a reactive root of its own; release it, and the
    # leaves' bookkeeping for it, with the mount.
    onCleanup proc() =
      forgetLeaves(vm)
      vm.dispose()
else:
  let taskPreviewMount*: PreviewMountHook = nil
    ## Mounting needs a browser; native builds keep the document preview.
