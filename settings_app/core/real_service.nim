## settings_app/core/real_service.nim — the settings app's own service
## logic.
##
## Values live in a `SettingsStore`; `newSettingsService` answers the
## operations of `SettingsServices` over it. This is what the product runs
## (with the store backed by its preferences file or database) and what
## tests and the stand-in run over a store seeded from a catalog.
##
## The service has no latency of its own: each answer is settled before
## the operation returns and is delivered on the next turn of the event
## loop, as any future's callbacks are. Delays belong to the connection,
## not to the store, so a slower network is simulated by wrapping the
## services in `network_services.withNetwork`.

import services/answers

import ./services

export services, answers

type
  SettingsStore* = ref object
    ## The values of every item, by id.
    values*: SettingsValues

proc newSettingsStore*(): SettingsStore =
  SettingsStore()

proc seed*(store: SettingsStore; catalog: SettingsCatalog) =
  ## Replace the store's values with `catalog`'s defaults.
  store.values = catalog.defaultValues

proc newSettingsStore*(catalog: SettingsCatalog): SettingsStore =
  ## A store holding `catalog`'s defaults.
  result = newSettingsStore()
  result.seed(catalog)

proc save*(store: SettingsStore; id: string; value: JsonNode): JsonNode =
  ## Store `value` for `id` by its JSON kind and return it. Raises
  ## `ValueError` for a nil value or one that is not a bool, an integer or
  ## a string.
  if value.isNil:
    raise newException(ValueError, "no value for " & id)
  case value.kind
  of JBool: store.values.toggles[id] = value.getBool
  of JInt: store.values.numbers[id] = value.getInt
  of JString: store.values.choices[id] = value.getStr
  else:
    raise newException(ValueError,
      "a value of kind " & $value.kind & " cannot be stored for " & id)
  value

proc newSettingsService*(store: SettingsStore): SettingsServices =
  ## The service the product runs, over `store`.
  SettingsServices(
    loadSettings: proc(): PlatformFuture[SettingsValues] =
      # A copy: the caller cannot change the store through the answer.
      answer(store.values),
    saveSetting: proc(id: string; value: JsonNode): PlatformFuture[JsonNode] =
      try:
        answer(store.save(id, value))
      except ValueError as e:
        answerError[JsonNode](e.msg))
