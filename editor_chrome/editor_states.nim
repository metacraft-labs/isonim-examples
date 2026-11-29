## editor_chrome/editor_states.nim — the chrome-icons showcase's editor
## states.
##
## This is the editor's whole setup for the showcase's stories: each state
## is the schema the ViewModel is made with (the icon set, how many chats,
## which one is active, whether the status dots show). The editor
## constructs the ViewModel with `newChromeIconsVMFor(state)` and renders
## the View; no state sets ViewModel signals or renders a layout of its
## own.
##
## "Sidebar Tab Bar" is the canonical baseline (the in-house set, three
## chats, the middle one active, status dots on); one state per other icon
## set shows the same bar in that set's glyphs, and three more vary the
## chats and the dots.

import ./core/views

export views

type
  ChromeEditorState* = object
    group*: string         ## The story's group in the editor.
    name*: string          ## The story's name in the editor.
    description*: string
    schema*: ChromeIconsSchema  ## What the ViewModel is made with.

const
  ChromeIconsGroup* = "Editor Chrome / Icons"
    ## The showcase's one story group.
  ChromeStoryGroups* = [ChromeIconsGroup]

proc state(name, description: string;
           schema = defaultChromeIconsSchema()): ChromeEditorState =
  ChromeEditorState(group: ChromeIconsGroup, name: name,
    description: description, schema: schema)

proc withIconSet(id: string): ChromeIconsSchema =
  result = defaultChromeIconsSchema()
  result.iconSet = id

proc chromeEditorStates*(): seq[ChromeEditorState] =
  ## Every chrome-icons story the editor lists, in catalog order.
  result.add state("Sidebar Tab Bar",
    "Wrench + N robots + plus, with status dots, in the in-house icon set.")
  for id in ChromeIconsIconSetIds:
    if id == "in-house": continue
    let icons = iconSetById(id)
    result.add state(icons.label,
      "The tab bar in " & icons.label & " glyphs (" & icons.license & ").",
      withIconSet(id))
  var one = defaultChromeIconsSchema()
  one.chatCount = 1
  one.activeIndex = 0
  result.add state("One Chat", "A single chat, active", one)
  var eight = defaultChromeIconsSchema()
  eight.chatCount = ChromeIconsMaxChatCount
  eight.activeIndex = ChromeIconsMaxChatCount - 1
  result.add state("Eight Chats", "The most chats the bar shows, the last one active",
    eight)
  var quiet = defaultChromeIconsSchema()
  quiet.showStatus = false
  result.add state("No Status Dots", "The chats without their status dots", quiet)

proc findChromeEditorState*(group, name: string;
                            state: var ChromeEditorState): bool =
  for s in chromeEditorStates():
    if s.group == group and s.name == name:
      state = s
      return true

proc findChromeEditorState*(storyId: string;
                            state: var ChromeEditorState): bool =
  ## By the editor's story id, `group & " / " & name`.
  for s in chromeEditorStates():
    if s.group & " / " & s.name == storyId:
      state = s
      return true

proc newChromeIconsVMFor*(state: ChromeEditorState): ChromeIconsReactiveVM =
  ## The ViewModel of `state`: made with the state's schema.
  createChromeIconsVM(state.schema)
