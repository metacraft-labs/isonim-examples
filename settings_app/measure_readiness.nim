## settings_app/measure_readiness.nim — readiness marks of the settings
## app's editor states under chosen network profiles, as JSON.
##
## For agents and for design reviews: load each editor state under each
## profile on simulated time and read off when the settings' values first
## showed real data and when they were complete (the catalog's defaults
## shown before are a placeholder, not real data). Runs headless and takes
## milliseconds of real time.
##
##   nim c -r settings_app/measure_readiness.nim \
##     --profiles:instant,4g,slow-3g "--states:Preferences,Customised (slow 3G)"
##
## Options (all optional):
##   --profiles:<names>  comma-separated network presets (default: each
##                       state's own profile)
##   --states:<names>    comma-separated editor state names (default: all)
##
## Output: one JSON document, {"runs": [{"state", "profile", "status",
## "marks": {...}}]}. `state` is the editor state's group and name,
## `status` where the values ended (`ready` or `failed`), and the marks are
## milliseconds since the load began. A mark that never happened within
## the time limit is absent.

import nim_everywhere

import services/readiness_runs
import settings_app/editor_states

export readiness_runs

proc measure*(state: SettingsEditorState; profile: NetworkProfile): JsonNode =
  ## Load `state` under `profile` on simulated time and report its marks.
  let ctx = newFakeAsyncContext()
  ctx.install()
  defer: ctx.uninstall()
  var run = state
  run.profile = profile
  let vm = newSettingsVMFor(run)
  defer: vm.dispose()
  ctx.runUntil(proc(): bool = vm.valuesState.val != SettingsLoadState.loading)
  %*{"state": state.group & " / " & state.name, "profile": profile.name,
     "status": $vm.valuesState.val, "marks": marksJson(vm.readiness)}

proc measureAll*(stateNames, profileNames: seq[string]): JsonNode =
  ## Every state named in `stateNames` (by name or by "group / name"; all
  ## when empty) under each profile of `profileNames` (each state's own
  ## when empty), in catalog order. Raises `ValueError` for an unknown
  ## profile or a name that matches no state.
  for name in stateNames:
    var known = false
    for state in settingsEditorStates():
      if name == state.name or name == state.group & " / " & state.name:
        known = true
    if not known:
      raise newException(ValueError, "unknown settings editor state: " & name)
  var runs = newJArray()
  for state in settingsEditorStates():
    if stateNames.len > 0 and state.name notin stateNames and
        state.group & " / " & state.name notin stateNames:
      continue
    if profileNames.len == 0:
      runs.add measure(state, state.profile)
    else:
      for name in profileNames:
        runs.add measure(state, networkPreset(name))
  %*{"runs": runs}

when isMainModule:
  import std/[os, parseopt]
  var states, profiles: seq[string]
  for kind, key, value in getopt(commandLineParams()):
    if kind in {cmdLongOption, cmdShortOption}:
      case key
      of "profiles": profiles = splitList(value)
      of "states": states = splitList(value)
      else:
        stderr.writeLine "unknown option --" & key
        quit 2
  try:
    echo measureAll(states, profiles).pretty
  except ValueError as e:
    stderr.writeLine e.msg
    quit 2
