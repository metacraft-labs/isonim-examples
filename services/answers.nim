## services/answers.nim — futures that are already settled, for service
## implementations that answer from memory.
##
## The demo apps' own service logic (`task_app/core/real_service`,
## `settings_app/core/real_service`) keeps its data in memory and has no
## latency of its own. It still answers with futures, so a caller sees the
## same order of events as over a network: a settled future's callbacks run
## on the next turn of the event loop (a promise's, on the JS backend), not
## inside the call.

import nim_everywhere/async_compat
import isonim/services/deferred

export async_compat

proc answer*[T](value: T): PlatformFuture[T] =
  ## A future already settled with `value`.
  let d = newDeferred[T]()
  d.resolve(value)
  d.future

proc answerError*[T](message: string): PlatformFuture[T] =
  ## A future already failed with `message`.
  let d = newDeferred[T]()
  d.reject(message)
  d.future
