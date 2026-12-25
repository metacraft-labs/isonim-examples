## settings_app/core/standin.nim — the one stand-in implementation of the
## settings services, for the IsoNim Editor, the demo launchers and tests.
##
## Every editor state of the settings app is this stand-in with different
## parameters: the catalog, which values differ from the catalog's
## defaults, and which operations fail. Nothing else differs between
## states, and no state reaches into the ViewModel.
##
## The stand-in keeps state where the product keeps it: it runs the app's
## own service logic (`real_service`) over a store seeded from the
## parameters. A setting changed in the editor therefore stays changed, and
## every control works.
##
## The stand-in never sleeps to imitate a network: wrap it in
## `network_services.withNetwork` for that, so the same profile applies to
## every operation and every state.

import ./services
import ./real_service

export services, real_service

type
  SettingOverride* = tuple[id: string, value: JsonNode]
    ## An item whose stored value is not its default.

  SettingsStandInParams* = object
    catalog*: SettingsCatalog          ## The items, and their defaults.
    overrides*: seq[SettingOverride]   ## Values that differ from the defaults.
    failing*: set[SettingsServiceOp]   ## Operations that fail.
    failure*: string                   ## The error message of a failing operation.

const
  DefaultFailure* = "The settings service is unavailable"

proc settingsStandInParams*(catalog: SettingsCatalog;
                            overrides: seq[SettingOverride] = @[];
                            failing: set[SettingsServiceOp] = {};
                            failure = DefaultFailure): SettingsStandInParams =
  SettingsStandInParams(catalog: catalog, overrides: overrides,
    failing: failing, failure: failure)

proc fixtureStore*(p: SettingsStandInParams): SettingsStore =
  ## A store with `p.catalog`'s defaults and then `p.overrides` applied.
  result = newSettingsStore(p.catalog)
  for o in p.overrides:
    discard result.save(o.id, o.value)

proc newSettingsStandIn*(store: SettingsStore;
                         failing: set[SettingsServiceOp] = {};
                         failure = DefaultFailure): SettingsServices =
  ## The stand-in over `store`, with the operations in `failing` failing
  ## with `failure`. A failing operation does not touch the store.
  let inner = newSettingsService(store)
  SettingsServices(
    loadSettings: proc(): PlatformFuture[SettingsValues] =
      if SettingsServiceOp.load in failing:
        answerError[SettingsValues](failure)
      else: inner.loadSettings(),
    saveSetting: proc(id: string; value: JsonNode): PlatformFuture[JsonNode] =
      if SettingsServiceOp.save in failing: answerError[JsonNode](failure)
      else: inner.saveSetting(id, value))

proc newSettingsStandIn*(p: SettingsStandInParams): SettingsServices =
  ## The stand-in for `p`. Each call builds a fresh store, so two editor
  ## states never share data.
  newSettingsStandIn(p.fixtureStore, p.failing, p.failure)
