## services/load_state.nim — where a screen's data is, read from the async
## value that holds it.
##
## The demo apps' ViewModels each read their data with one async value
## (`isonim/services/async_value`) and show it with a placeholder until the
## first answer: the task list starts empty, the settings start at the
## catalog's defaults. Their Views need one of four answers about that
## data, and both apps derive it the same way, here.

import isonim/services/async_value

type
  LoadState* {.pure.} = enum
    ## Where the data shown is.
    loading     ## Asked, no answer yet: only the placeholder is shown.
    refreshing  ## An answer is shown, and the data is being read again.
    ready       ## The data shown is the latest answer.
    failed      ## The last read failed; the async value's `error` says why.

proc loadState*[T](data: AsyncValue[T]): LoadState =
  ## A tracked read of `data`'s status: call it in a memo or an effect.
  ## A quiet refresh keeps the status `ready` while the new answer is on
  ## its way, so `inFlight` is what tells `refreshing` from `ready`.
  case data.status
  of AsyncStatus.idle, AsyncStatus.loading: LoadState.loading
  of AsyncStatus.pending: LoadState.refreshing
  of AsyncStatus.ready:
    if data.inFlight: LoadState.refreshing else: LoadState.ready
  of AsyncStatus.failed: LoadState.failed
