## services/readiness_runs.nim — what the demo apps' readiness measurement
## commands share: driving a load on simulated time until it ends, and
## writing its readiness marks as JSON.
##
## Each app's `measure_readiness.nim` builds the ViewModel of an editor
## state under a network profile, then calls `runUntil` with the condition
## that says its load has ended. The clock is a `FakeAsyncContext`, moved
## one millisecond at a time, so each answer fires at the time it was
## scheduled for and the marks are exact; a measurement takes milliseconds
## of real time.

import std/[json, strutils]

import nim_everywhere
import nim_everywhere/async_compat

import isonim/services/readiness

export json

const DefaultLimitMs* = 120_000
  ## How long a load may take, in simulated milliseconds, before the
  ## measurement gives up on it; a mark that did not happen by then is
  ## absent from the report.

proc settle*(ctx: FakeAsyncContext) =
  ## Fire everything due now, including future callbacks, without moving
  ## the clock.
  for _ in 0 ..< 4:
    ctx.runPending()
    drainPlatformCallbacks()

proc runUntil*(ctx: FakeAsyncContext; done: proc(): bool;
               limitMs = DefaultLimitMs) =
  ## Advance the clock one millisecond at a time until `done()` holds, at
  ## most `limitMs`.
  ctx.settle()
  var waited = 0
  while not done() and waited < limitMs:
    ctx.advance(1)
    ctx.settle()
    inc waited

proc marksJson*(r: ReadinessMarks): JsonNode =
  ## The marks of the current load, `{"<mark>": <ms since the load>}`.
  result = newJObject()
  for m in r.marks.value:
    result[m.name] = %m.atMs

proc splitList*(s: string): seq[string] =
  ## A comma-separated command-line list, without blanks.
  for part in s.split(','):
    let p = part.strip
    if p.len > 0: result.add p
