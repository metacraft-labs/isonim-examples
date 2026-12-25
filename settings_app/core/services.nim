## settings_app/core/services.nim — the services the settings app's
## ViewModel is given.
##
## The ViewModel calls these operations and nothing else. Which
## implementation it gets decides where it runs:
##
## - in the product: `real_service.newSettingsService`, the app's own
##   service logic over its `SettingsStore`;
## - in tests: the real service over a store the test seeds, behind the
##   network simulator, with failures scripted by the test where it needs
##   them;
## - in the IsoNim Editor and the demo launchers: `standin.newSettingsStandIn`,
##   the one stand-in implementation, tuned by parameters for each editor
##   state.
##
## Any of them can be put behind `network_services.withNetwork` to see the
## UI under a slower connection.
##
## The catalog (which groups and items exist, their ranges and options) is
## not read through these services: it is the app's schema, given to the
## ViewModel when it is built, so validation and group switching stay
## synchronous. Only the items' values live behind the services.

import std/[json, tables]

import nim_everywhere/async_compat

import ./types

export types, async_compat, json, tables

type
  SettingsValues* = object
    ## Every item's current value, by item id, one table per item kind.
    toggles*: Table[string, bool]
    numbers*: Table[string, int]
    choices*: Table[string, string]

  SettingsServices* = ref object
    loadSettings*: proc(): PlatformFuture[SettingsValues] {.closure.}
      ## Every item's value.
    saveSetting*: proc(id: string; value: JsonNode):
        PlatformFuture[JsonNode] {.closure.}
      ## Store `value` (a JSON bool, integer or string, by the item's kind)
      ## for the item `id`. Answers with the stored value. A value of
      ## another kind fails.

  SettingsServiceOp* {.pure.} = enum
    ## The operations, by name — for stand-in failure switches and reports.
    load = "loadSettings"
    save = "saveSetting"

proc defaultValues*(catalog: SettingsCatalog): SettingsValues =
  ## Every item of `catalog` at its default value.
  for g in catalog.groups:
    for it in g.items:
      case it.kind
      of sikToggle: result.toggles[it.id] = it.toggleDefault
      of sikNumber: result.numbers[it.id] = it.numberDefault
      of sikChoice: result.choices[it.id] = it.choiceDefault

# Sizes on the wire, for simulating transfer time. Rough JSON sizes: the
# text plus a fixed overhead per record.

const RecordOverhead = 16

proc wireSize*(v: JsonNode): int =
  (if v.isNil: 4 else: ($v).len) + RecordOverhead

proc wireSize*(values: SettingsValues): int =
  result = RecordOverhead
  for id, v in values.toggles: result += id.len + 5 + RecordOverhead
  for id, v in values.numbers: result += id.len + ($v).len + RecordOverhead
  for id, v in values.choices: result += id.len + v.len + RecordOverhead
