## The editor-chrome showcase's editor states: each is the ViewModel made
## with the state's schema, its View shows that schema, and the examples
## editor lists it as a story mounted live, with no string copy of the
## View in the preview document.
##
## No mocks: the ViewModel has no services; the View is built with the web
## leaves on `MockRenderer`.

import std/[sets, strutils, tables, unittest]

import isonim/editor/types
import editor_chrome/editor_states
import editor_chrome/core/story_ids
import editor_chrome/web/main as chrome_web
import editor/stories
import editor/chrome_mount

proc elements(node: MockNode; cls: string): seq[MockNode] =
  ## Every element under `node` whose class list holds `cls`.
  if node.kind != mnkText and cls in node.attributes.getOrDefault("class").split(' '):
    result.add node
  for child in node.children:
    result.add elements(child, cls)

proc chromeGroup(): StoryGroup =
  for g in buildDemoStoryGroups():
    if g.name == ChromeIconsGroup: return g

suite "editor chrome editor states":
  test "every state's ViewModel is made with the state's schema":
    for state in chromeEditorStates():
      checkpoint state.name
      check state.group == ChromeIconsGroup
      let vm = newChromeIconsVMFor(state)
      check vm.currentSchema == state.schema
      vm.dispose()
      check vm.isDisposed

  test "the states cover every icon set, one chat and eight, and no dots":
    var sets: HashSet[string]
    var names: HashSet[string]
    var counts: seq[int]
    var quiet = false
    for state in chromeEditorStates():
      sets.incl state.schema.iconSet
      names.incl state.name
      counts.add state.schema.chatCount
      if not state.schema.showStatus: quiet = true
    check sets.len == ChromeIconsIconSetIds.len
    for id in ChromeIconsIconSetIds: check id in sets
    check names.len == chromeEditorStates().len
    check ChromeIconsMinChatCount in counts
    check ChromeIconsMaxChatCount in counts
    check quiet
    var baseline: ChromeEditorState
    check findChromeEditorState(EditorChromeSidebarTabBar, baseline)
    check baseline.schema == defaultChromeIconsSchema()

  test "each state's View shows its schema":
    for state in chromeEditorStates():
      checkpoint state.name
      let vm = newChromeIconsVMFor(state)
      let r = MockRenderer()
      let root = buildChromeIconsApp(r, vm)
      let bots = root.elements("ci-bot")
      check bots.len == state.schema.chatCount
      for i, bot in bots:
        check (bot.attributes.getOrDefault("data-active") == "true") ==
          (i == state.schema.activeIndex)
      let dots = root.elements("ci-status")
      check dots.len == (if state.schema.showStatus: state.schema.chatCount else: 0)
      let chosen = iconSetById(state.schema.iconSet)
      check root.elements("legend-label")[0].textContent == chosen.label
      check root.elements("ci-wrench")[0].attributes["data-inner-html"] ==
        chosen.wrench
      vm.dispose()

  test "the editor lists one story per state, mounted live":
    let group = chromeGroup()
    var listed: seq[string]
    for item in group.items: listed.add item.name
    var expected: seq[string]
    for state in chromeEditorStates(): expected.add state.name
    check listed == expected
    for i, item in group.items:
      checkpoint item.name
      let story = StoryRef(group: item.group, name: item.name,
                           kind: item.kind, index: i)
      check isChromeStory(story)
      let preview = demoPreviewHook(story, pbWeb)
      check preview.status == ppsRendered
      check "data-mounted-story=\"true\"" in preview.documentHtml
      check ".chrome-icons-bar" in preview.documentHtml
      # The View is mounted, not copied into the document as HTML.
      check "ci-picker" notin preview.documentHtml
      check "<svg" notin preview.documentHtml
    check not isChromeStory(StoryRef(group: "Task App / Pages",
                                     name: "Inbox", kind: skPage))
