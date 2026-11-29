## settings_app/core/vm.nim — the settings app's ViewModel (Layer 3.5,
## pure logic).
##
## The ViewModel holds the screen's state and reaches the outside world only
## through the `SettingsServices` it is given (see `services.nim` for which
## implementation runs where). It never sleeps, never builds fixture data
## and never knows whether a network is simulated.
##
## Reactive surface (what the components / leaves read):
##
## - `catalog` — the groups and items, given at construction and never
##   changed: the schema the screen is built from and validated against.
## - `values` — every item's value, an async value
##   (`isonim/services/async_value`) over `loadSettings`. Until the first
##   answer it shows the catalog's defaults (its placeholder), and the
##   values shown stay shown while they are read again.
## - `valuesState` — where the values are: `loading` (no answer yet),
##   `refreshing` (shown, and read again after a write), `ready` or
##   `failed`. Derived from `values`; no action writes it.
## - `activeGroupId` — local state, written by `setActiveGroup` and
##   `collapseGroups` (`""`: no group open).
## - `provisional` — whether the values shown are still the catalog's
##   defaults (the async value's placeholder), not the stored ones: true
##   until the first answer, and after a failed first load. A View does
##   not let the user edit a value meanwhile.
## - `pendingOps` — how many writes are in flight; `lastError` — the
##   message of the last write that failed, `none` once a later write
##   succeeds or `dismissError` is called. Both are written in one place,
##   `services/tracked_writes` (`trackWrite` and `dismissWriteError`).
## - `readiness` — readiness marks (`isonim/services/readiness`) of each
##   load: `values:first` and `values`, in milliseconds since the load
##   began, when the values answer (the catalog's defaults shown before
##   are a placeholder and mark nothing). A load starts at construction
##   and on `reload`; the quiet re-reads after writes are not loads.
##
## Per-item value accessors (`toggleValue`, `numberValue`, `choiceValue`)
## are tracked reads of `values`, so a leaf that reads one in a
## `createRenderEffect` re-runs when the values are read again after a
## write, without a re-mount.
##
## Writes (`setToggle`, `setNumber`, `setChoice`, `resetDefaults`) call the
## service and, once it has answered, read the values again quietly. They
## run side by side. Everything a settled write changes is written in one
## batch, so a View sees it in one frame. The answer to a read that was
## replaced by a newer one is never shown. Once the ViewModel is disposed,
## no answer writes to it.
##
## Validation:
##   * Number writes are *clamped* to the item's range before being sent.
##     Typed text goes through `submitNumberText`, which refuses anything
##     but an integer.
##   * Choice writes are *rejected* when the value is not one of the item's
##     options — the action returns `false` and nothing is sent.
##   * Unknown item ids, or an id of another kind, return `false` and send
##     nothing.

import std/algorithm
import std/json
import std/options
import std/strutils
import std/tables

import isonim/viewmodel
import isonim/core/[signals, computation]
import isonim/services/[async_value, readiness]
import services/[tracked_writes, load_state]

import ./types
import ./services
import ./standin

export types, services, standin, options, viewmodel, signals, computation,
  async_value, load_state, readiness

type
  SettingsLoadState* = LoadState
    ## Where the values are (`services/load_state`): `loading` shows the
    ## catalog's defaults; a failed read's message is `values.error`.

  SettingsVM* = ref object of ViewModel
    ## Reactive ViewModel for the settings demo. `catalog` is shared for
    ## the ViewModel's life and treated as immutable.
    services: SettingsServices
    catalog*: SettingsCatalog
    values*: AsyncValue[SettingsValues]
    valuesState*: Memo[SettingsLoadState]
    activeGroupId*: Signal[string]
    pendingOps*: Signal[int]
      ## Writes in flight. Written only by `trackWrite`.
    lastError*: Signal[Option[string]]
      ## The last failed write's message. Written only by
      ## `services/tracked_writes`.
    readiness*: ReadinessMarks
      ## Element "values", one load at construction and per `reload`.

# ----------------------------------------------------------------------------
# Construction
# ----------------------------------------------------------------------------

proc newSettingsVM*(services: SettingsServices; catalog: SettingsCatalog;
                    activeGroup = ""): SettingsVM =
  ## A ViewModel over `services` for the items of `catalog`, showing the
  ## group `activeGroup` (the first group when it is empty or unknown). The
  ## values are read at once; until they answer, `valuesState` is
  ## `loading` and the catalog's defaults are shown.
  if catalog == nil:
    raise newException(ValueError, "newSettingsVM: no settings catalog")
  if services == nil:
    raise newException(ValueError, "newSettingsVM: no settings services")
  let firstGroup =
    if activeGroup.len > 0 and catalog.hasGroup(activeGroup): activeGroup
    else: catalog.firstGroupId
  result = withViewModel proc(dispose: proc()): SettingsVM =
    let vm = SettingsVM(
      services: services,
      catalog: catalog,
      activeGroupId: createSignal(firstGroup),
      pendingOps: createSignal(0),
      lastError: createSignal(none(string)),
      readiness: newReadinessMarks("settings:"),
      disposeProc: dispose)
    # The first load starts with the read below.
    vm.readiness.beginLoad()
    # The values have no parameter: one question, asked again by `refresh`.
    vm.values = createAsync(
      proc(): bool = true,
      proc(all: bool): PlatformFuture[SettingsValues] =
        services.loadSettings(),
      placeholder = some(catalog.defaultValues),
      marks = vm.readiness, element = "values")
    vm.valuesState = createMemo(proc(): SettingsLoadState =
      vm.values.loadState)
    vm

proc newSettingsVM*(store: SettingsStore; catalog: SettingsCatalog;
                    activeGroup = ""): SettingsVM =
  ## A ViewModel over the real settings service (`real_service`) over
  ## `store`, for the items of `catalog`: what the demo apps' entry points
  ## run. The service answers on the next turn of the event loop.
  newSettingsVM(newSettingsService(store), catalog, activeGroup)

proc newSettingsVM*(catalog: SettingsCatalog): SettingsVM =
  ## A ViewModel over the stand-in with `catalog`'s defaults and no network
  ## delay. The defaults are shown from the start; the stand-in's answer
  ## (the same values) arrives on the next turn of the event loop.
  newSettingsVM(newSettingsStandIn(settingsStandInParams(catalog)), catalog)

# ----------------------------------------------------------------------------
# Internal helpers — find the catalog item for a given id and confirm
# it is of the expected kind; send one write.
# ----------------------------------------------------------------------------

proc lookupItem(vm: SettingsVM; itemId: string;
                expected: SettingsItemKind;
                outItem: var SettingsItem): bool =
  for g in vm.catalog.groups:
    for it in g.items:
      if it.id == itemId:
        if it.kind != expected:
          return false
        outItem = it
        return true
  false

proc write(vm: SettingsVM; itemId: string; value: JsonNode) =
  ## Save `value` for `itemId` (`services/tracked_writes`): `pendingOps`
  ## counts it until it settles; then, in one batch, an answer clears
  ## `lastError` and reads the values again quietly, and a failure sets
  ## `lastError`. After dispose it writes nothing.
  trackWrite(vm, vm.pendingOps, vm.lastError,
    proc(): PlatformFuture[JsonNode] = vm.services.saveSetting(itemId, value),
    proc(stored: JsonNode) = vm.values.refresh())

# ----------------------------------------------------------------------------
# Actions (change the VM through these — never write its signals from
# outside the VM module).
# ----------------------------------------------------------------------------

proc setActiveGroup*(vm: SettingsVM; groupId: string): bool {.discardable.} =
  ## Switch the focused group. Local-only state — no service involved.
  if not vm.catalog.hasGroup(groupId):
    return false
  vm.activeGroupId.val = groupId
  true

proc collapseGroups*(vm: SettingsVM) =
  ## Show no group open: `activeGroupId` becomes `""` and `currentGroup`
  ## an empty group. A shell that lists every group (the TUI accordion)
  ## then shows only their headers. Local-only state.
  vm.activeGroupId.val = ""

proc setToggle*(vm: SettingsVM; itemId: string; value: bool): bool
              {.discardable.} =
  ## Save a toggle item. Returns `false` (and sends nothing) if the id is
  ## unknown or refers to a non-toggle item.
  var item: SettingsItem
  if not vm.lookupItem(itemId, sikToggle, item):
    return false
  vm.write(itemId, %value)
  true

proc setNumber*(vm: SettingsVM; itemId: string; value: int): bool
              {.discardable.} =
  ## Save a number item, clamped to the item's `[numberMin, numberMax]`.
  var item: SettingsItem
  if not vm.lookupItem(itemId, sikNumber, item):
    return false
  var clamped = value
  if clamped < item.numberMin: clamped = item.numberMin
  if clamped > item.numberMax: clamped = item.numberMax
  vm.write(itemId, %clamped)
  true

proc isNumberDraft*(text: string): bool =
  ## Whether `text`, typed so far into a number field, is an integer in
  ## the making: empty, or decimal digits after an optional `+` or `-`. A
  ## field's validator, run on every keystroke.
  if text.len == 0: return true
  var i = 0
  if text[0] in {'-', '+'}:
    if text.len == 1: return false
    i = 1
  while i < text.len:
    if text[i] notin Digits: return false
    inc i
  true

proc submitNumberText*(vm: SettingsVM; itemId: string; text: string): bool
                     {.discardable.} =
  ## Save the number typed into a field as `text`, without its surrounding
  ## whitespace, clamped like `setNumber`. Returns `false` and sends
  ## nothing when `text` is not an integer (empty, a sign alone, another
  ## character, too large for an `int`) or `itemId` is not a number item.
  let raw = text.strip()
  if raw.len == 0 or not isNumberDraft(raw):
    return false
  var parsed: int
  try:
    parsed = parseInt(raw)
  except ValueError:
    return false
  vm.setNumber(itemId, parsed)

proc setChoice*(vm: SettingsVM; itemId: string; value: string): bool
              {.discardable.} =
  ## Save a choice item. Rejects values outside `choiceOptions` with
  ## `false` (nothing sent).
  var item: SettingsItem
  if not vm.lookupItem(itemId, sikChoice, item):
    return false
  if value notin item.choiceOptions:
    return false
  vm.write(itemId, %value)
  true

proc resetDefaults*(vm: SettingsVM) =
  ## Restore every item's value to the catalog default: one write per
  ## item, all in flight at once.
  for g in vm.catalog.groups:
    for it in g.items:
      case it.kind
      of sikToggle:
        discard vm.setToggle(it.id, it.toggleDefault)
      of sikNumber:
        discard vm.setNumber(it.id, it.numberDefault)
      of sikChoice:
        discard vm.setChoice(it.id, it.choiceDefault)

proc dismissError*(vm: SettingsVM) =
  ## The user has read the failed save's message: `lastError` becomes
  ## `none` (a View's Dismiss).
  dismissWriteError(vm.lastError)

proc refreshSnapshot*(vm: SettingsVM) =
  ## Read the values again, quietly: the values shown stay shown until the
  ## new ones arrive.
  vm.values.refresh()

proc reload*(vm: SettingsVM) =
  ## Load the values again as a new load (a View's Retry): the readiness
  ## marks start over, and the values shown stay until the answer.
  vm.readiness.beginLoad()
  vm.values.refresh()

# ----------------------------------------------------------------------------
# Derived state (read-only views over the values and the active group).
# ----------------------------------------------------------------------------

proc currentGroup*(vm: SettingsVM): SettingsGroup =
  ## The open group, or an empty group (no id, no items) when none is
  ## open (`collapseGroups`, or a catalog without groups).
  let id = vm.activeGroupId.val
  if id.len == 0 or not vm.catalog.hasGroup(id): SettingsGroup()
  else: vm.catalog.findGroup(id)

proc toggleValue*(vm: SettingsVM; itemId: string): bool =
  ## A toggle item's current value. A tracked read of `values`, so a
  ## `createRenderEffect` calling it re-runs when the values change.
  vm.values.withVal(proc(v: SettingsValues): bool =
    v.toggles.getOrDefault(itemId))

proc numberValue*(vm: SettingsVM; itemId: string): int =
  vm.values.withVal(proc(v: SettingsValues): int =
    v.numbers.getOrDefault(itemId))

proc choiceValue*(vm: SettingsVM; itemId: string): string =
  vm.values.withVal(proc(v: SettingsValues): string =
    v.choices.getOrDefault(itemId))

proc itemValue*(vm: SettingsVM; itemId: string): JsonNode =
  ## Kind-erased accessor — useful for tests / snapshot helpers.
  let item = vm.catalog.findItem(itemId)
  case item.kind
  of sikToggle: newJBool(vm.toggleValue(itemId))
  of sikNumber: newJInt(vm.numberValue(itemId))
  of sikChoice: newJString(vm.choiceValue(itemId))

proc provisional*(vm: SettingsVM): bool =
  ## The values shown are the catalog's defaults, not the stored values
  ## (tracked): until the first answer, and while a first load has failed.
  vm.values.provisional

proc loading*(vm: SettingsVM): bool =
  ## True while the values are being read: the first read, or a read again
  ## after a write or `refreshSnapshot`. Whether values are shown meanwhile
  ## is `valuesState`.
  vm.values.inFlight

# Whole-table accessors, for callers that read every value of a kind.

proc toggleValues*(vm: SettingsVM): Table[string, bool] =
  vm.values.val.toggles

proc numberValues*(vm: SettingsVM): Table[string, int] =
  vm.values.val.numbers

proc choiceValues*(vm: SettingsVM): Table[string, string] =
  vm.values.val.choices

# ----------------------------------------------------------------------------
# Snapshot — used by tests to assert the VM reached an expected
# state without depending on the rendered tree.
# ----------------------------------------------------------------------------

type
  SettingsVMSnapshot* = object
    activeGroupId*: string
    toggles*: seq[(string, bool)]
    numbers*: seq[(string, int)]
    choices*: seq[(string, string)]

proc sortedEntries[V](t: Table[string, V]): seq[(string, V)] =
  var keys: seq[string] = @[]
  for k in t.keys: keys.add k
  keys.sort(system.cmp)
  for k in keys: result.add (k, t[k])

proc snapshot*(vm: SettingsVM): SettingsVMSnapshot =
  let values = vm.values.val
  SettingsVMSnapshot(
    activeGroupId: vm.activeGroupId.val,
    toggles: sortedEntries(values.toggles),
    numbers: sortedEntries(values.numbers),
    choices: sortedEntries(values.choices))
