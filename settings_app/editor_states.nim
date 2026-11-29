## settings_app/editor_states.nim — the settings app's editor states.
##
## This is the editor's whole setup for the settings app's stories: for each
## state, the stand-in's parameters (the catalog, the values that differ
## from its defaults, the failing operations), the network profile it is
## shown under, and the group the screen opens on. The editor constructs the
## ViewModel over `newSettingsStandIn(params).withNetwork(profile)` and
## renders the View (or, for a component story, the one group or item); no
## state sets ViewModel signals or renders a layout of its own. Every
## control works in every state, because the stand-in implements every
## operation over its own store.

import isonim/services/network

import ./core/[standin, network_services, vm, demo_catalog]

export standin, network_services, vm, demo_catalog

type
  SettingsViewPart* {.pure.} = enum
    ## What a story shows: the whole screen, one group, or one item.
    app, group, item

  SettingsEditorState* = object
    group*: string         ## The story's group in the editor.
    name*: string          ## The story's name in the editor.
    description*: string
    params*: SettingsStandInParams
    profile*: NetworkProfile
    activeGroup*: string   ## The settings group the screen opens on.
    part*: SettingsViewPart
    target*: string        ## The group id (`part = group`) or item id (`item`).
    expected*: SettingsLoadState  ## Where the first load ends, for tests.

const
  SettingsPagesGroup* = "Settings App / Pages"
  SettingsGroupGroup* = "Settings App / Group"
  SettingsToggleItemGroup* = "Settings App / ToggleItem"
  SettingsChoiceItemGroup* = "Settings App / ChoiceItem"
  SettingsNumberItemGroup* = "Settings App / NumberItem"
  SettingsStoryGroups* = [SettingsPagesGroup, SettingsGroupGroup,
                          SettingsToggleItemGroup, SettingsChoiceItemGroup,
                          SettingsNumberItemGroup]

proc state(group, name, description: string; part: SettingsViewPart;
           target = ""; activeGroup = "appearance";
           overrides: seq[SettingOverride] = @[];
           failing: set[SettingsServiceOp] = {};
           profile = InstantNetwork): SettingsEditorState =
  SettingsEditorState(group: group, name: name, description: description,
    params: settingsStandInParams(buildDemoSettingsCatalog(), overrides,
                                  failing),
    profile: profile, activeGroup: activeGroup, part: part, target: target,
    expected: (if SettingsServiceOp.load in failing: SettingsLoadState.failed
               else: SettingsLoadState.ready))

proc customised(): seq[SettingOverride] =
  @[(id: "appearance.dark_mode", value: %true),
    (id: "appearance.theme", value: %"Dracula"),
    (id: "appearance.font_size", value: %18)]

proc settingsEditorStates*(): seq[SettingsEditorState] =
  ## Every settings story the editor lists, in catalog order.
  let p = SettingsViewPart.app
  @[
    state(SettingsPagesGroup, "Preferences",
      "All three groups (Appearance, Editor, Notifications)", p),
    state(SettingsPagesGroup, "Appearance Group",
      "Single-group preview: dark mode + theme + font", p),
    state(SettingsPagesGroup, "Editor Group",
      "Tabs-to-spaces, tab width, line endings", p, activeGroup = "editor"),
    state(SettingsPagesGroup, "Customised (slow 3G)",
      "Dark mode, Dracula and 18 pt, loading over a slow mobile connection",
      p, overrides = customised(), profile = Slow3GNetwork),
    state(SettingsPagesGroup, "Load fails (4G)",
      "The values fail to load; the catalog's defaults stay shown", p,
      failing = {SettingsServiceOp.load}, profile = FourGNetwork),
    state(SettingsPagesGroup, "Save fails (4G)",
      "The values load; changing a setting fails", p,
      failing = {SettingsServiceOp.save}, profile = FourGNetwork),

    state(SettingsGroupGroup, "Appearance",
      "Dark mode toggle + theme choice + font number",
      SettingsViewPart.group, target = "appearance"),
    state(SettingsGroupGroup, "Editor",
      "Tabs-to-spaces toggle + tab width + line endings",
      SettingsViewPart.group, target = "editor", activeGroup = "editor"),
    state(SettingsGroupGroup, "Notifications",
      "Two toggles + poll interval (ms)", SettingsViewPart.group,
      target = "notifications", activeGroup = "notifications"),

    state(SettingsToggleItemGroup, "Off",
      "Default value, switch in off position", SettingsViewPart.item,
      target = "appearance.dark_mode"),
    state(SettingsToggleItemGroup, "On", "User flipped it on",
      SettingsViewPart.item, target = "appearance.dark_mode",
      overrides = @[(id: "appearance.dark_mode", value: %true)]),

    state(SettingsChoiceItemGroup, "Default",
      "First option selected (theme=Default)", SettingsViewPart.item,
      target = "appearance.theme"),
    state(SettingsChoiceItemGroup, "Alternate",
      "Second option selected (theme=Solarized)", SettingsViewPart.item,
      target = "appearance.theme",
      overrides = @[(id: "appearance.theme", value: %"Solarized")]),

    state(SettingsNumberItemGroup, "Default", "Initial value (font_size=14)",
      SettingsViewPart.item, target = "appearance.font_size"),
    state(SettingsNumberItemGroup, "Clamped",
      "Value rejected below min, snapped to 10", SettingsViewPart.item,
      target = "appearance.font_size",
      overrides = @[(id: "appearance.font_size", value: %10)]),
  ]

proc findSettingsEditorState*(group, name: string;
                              state: var SettingsEditorState): bool =
  for s in settingsEditorStates():
    if s.group == group and s.name == name:
      state = s
      return true

proc findSettingsEditorState*(storyId: string;
                              state: var SettingsEditorState): bool =
  ## By the editor's story id, `group & " / " & name`.
  for s in settingsEditorStates():
    if s.group & " / " & s.name == storyId:
      state = s
      return true

proc newSettingsVMFor*(state: SettingsEditorState;
                       seed: int64 = 1): SettingsVM =
  ## The ViewModel of `state`: over the stand-in with the state's
  ## parameters, behind the state's network profile, opening on the
  ## state's group.
  newSettingsVM(newSettingsStandIn(state.params).withNetwork(state.profile,
    seed), state.params.catalog, state.activeGroup)
