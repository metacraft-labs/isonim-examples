## services/tracked_writes.nim — writes that run side by side, with a count
## of those in flight and the last failure, for a ViewModel's screen.
##
## A demo app's ViewModel lets its writes run concurrently (a user may flip
## several settings, or add several tasks, before the first is saved) and
## shows how many are in flight (`pendingOps`) and the message of the last
## one that failed (`lastError`), until a later write succeeds or the user
## dismisses it (`dismissWriteError`). Both signals are written here and
## nowhere else, so every ViewModel that uses `trackWrite` keeps them the
## same way.
##
## Why not an action (`isonim/services/actions`): an action runs its calls
## one at a time per lane and tells only whether it is busy, while these
## screens let writes run side by side and show how many are in flight. So
## the count is kept here, from each write's outcome.

import std/options

import isonim/viewmodel
import isonim/core/[signals, batch]
import isonim/services/async_value
import nim_everywhere/async_compat

export options

proc trackWrite*[T](vm: ViewModel; pendingOps: Signal[int];
                    lastError: Signal[Option[string]];
                    call: proc(): PlatformFuture[T];
                    answered: proc(value: T) = nil) =
  ## Run the write `call` and record its progress. `pendingOps` counts it
  ## until it settles; then, in one batch (so a View sees one frame), an
  ## answer clears `lastError` and runs `answered` with the service's
  ## answer, and a failure sets `lastError` to its message. A `call` that
  ## raises a `CatchableError` or returns nil fails at once. Owned by `vm`:
  ## once `vm` is disposed, a write that settles changes nothing.
  proc settle(outcome: Outcome[T]) =
    batch proc() =
      pendingOps.val = pendingOps.value - 1
      case outcome.kind
      of OutcomeKind.answered:
        lastError.val = none(string)
        if answered != nil: answered(outcome.value)
      else:
        lastError.val = some(outcome.error)

  pendingOps.val = pendingOps.value + 1
  var future: PlatformFuture[T]
  try:
    future = call()
  except CatchableError as e:
    settle(Outcome[T](kind: OutcomeKind.failed, error: e.msg))
    return
  if future.isNil:
    settle(Outcome[T](kind: OutcomeKind.failed,
                      error: "the service returned no future"))
    return
  vm.own(future,
    proc(value: T) =
      settle(Outcome[T](kind: OutcomeKind.answered, value: value)),
    proc(message: string) =
      settle(Outcome[T](kind: OutcomeKind.failed, error: message)))

proc dismissWriteError*(lastError: Signal[Option[string]]) =
  ## The user has read the last failure's message: `lastError` becomes
  ## `none`. The writes in flight, and what a later one reports, are
  ## unchanged.
  lastError.val = none(string)
