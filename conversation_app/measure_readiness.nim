## conversation_app/measure_readiness.nim — readiness marks of the
## conversation app's editor states under chosen network profiles, as JSON.
##
## For agents and for design reviews: instead of judging by eye how fast a
## screen fills in, load each editor state under each profile on simulated
## time and read off when each element first showed real data and when it
## was complete. Runs headless and takes milliseconds of real time.
##
##   nim c -r conversation_app/measure_readiness.nim \
##     --profiles:instant,4g,slow-3g --states:"Typical (4G),Large (4G)"
##
## Options (all optional):
##   --profiles:<names>  comma-separated network presets (default: each
##                       state's own profile)
##   --states:<names>    comma-separated editor states (default: all)
##   --prompt:<text>     also send this prompt and report the reply's marks
##                       (default: "Plan my week"; empty to skip)
##   --timeline          also report each run's recorded timeline (its
##                       interactions, requests, flights and
##                       acknowledgements), to see why a verdict fired
##
## Output: one JSON document, {"runs": [{"state", "profile", "phase",
## "marks": {...}, "reply": {...}, "verdicts": [...]}]}. Times are
## milliseconds since the load (or, for "reply", since the prompt was sent).
## A mark that never happened within the time limit is absent.
##
## When the list has a second conversation, the run then opens it, as a user
## moving on would, and reports in "select" how long its transcript took
## (`ready`, since the click) and when the click was (`at`, since the load).
##
## "verdicts" lists the perceived-performance verdicts of the run
## (`isonim/services/verdicts`): the load is an interaction called "load",
## the prompt one called "send" and the second conversation one called
## "select", and each verdict has its stable `code`,
## its `level`, when the wait began (`at`, since the load), how long it
## lasted (`duration`), the `limit` it crossed and its `subject`. They are
## recorded only in a build without `-d:release`, which is how this command
## is normally built; a release build reports an empty list.

import std/[json, os, parseopt, strutils]

import nim_everywhere
import nim_everywhere/async_compat

import isonim/services/verdicts

import conversation_app/editor_states

const LimitMs = 120_000

proc settle(ctx: FakeAsyncContext) =
  for _ in 0 ..< 4:
    ctx.runPending()
    drainPlatformCallbacks()

proc runUntil(ctx: FakeAsyncContext; done: proc(): bool) =
  ctx.settle()
  var waited = 0
  while not done() and waited < LimitMs:
    ctx.advance(1)
    ctx.settle()
    inc waited

proc timelineJson(t: PerfTimeline): JsonNode =
  ## The records as they are, for a reader who wants to see why.
  proc cause(c: Cause): JsonNode = %*{"kind": $c.kind, "id": c.id}
  var interactions = newJArray()
  for i in t.interactions:
    interactions.add %*{"id": i.id, "name": i.name, "at": i.atMs}
  var requests = newJArray()
  for q in t.requests:
    requests.add %*{"id": q.id, "op": q.op, "flight": q.flight,
      "cause": cause(q.cause), "start": q.startMs, "first": q.firstMs,
      "end": q.endMs, "failed": q.failed, "cancelled": q.cancelled}
  var flights = newJArray()
  for f in t.flights:
    flights.add %*{"id": f.id, "value": f.value, "element": f.element,
      "cause": cause(f.cause), "start": f.startMs, "first": f.firstMs,
      "end": f.endMs, "waiting": $f.waiting, "ending": $f.ending,
      "repeat": f.repeat, "requests": f.requests}
  var acks = newJArray()
  for a in t.acks: acks.add %*{"at": a.atMs, "what": a.what}
  %*{"interactions": interactions, "requests": requests, "flights": flights,
     "acks": acks}

proc verdictsJson(t: PerfTimeline): JsonNode =
  result = newJArray()
  for v in verdicts(t):
    result.add %*{"code": $v.code, "level": $v.level, "at": v.atMs,
                  "duration": v.durationMs, "limit": v.limitMs,
                  "subject": v.subject}

proc marksJson(r: ReadinessMarks): JsonNode =
  result = newJObject()
  for m in r.marks.value:
    result[m.name] = %m.atMs

proc measure*(state: ConversationEditorState; profile: NetworkProfile;
              prompt: string; withTimeline = false): JsonNode =
  ## Load `state` under `profile` on simulated time and report its marks.
  let ctx = newFakeAsyncContext()
  ctx.install()
  defer: ctx.uninstall()
  var run = state
  run.profile = profile
  discard startTimeline()
  var vm: ConversationVM
  interaction("load", proc() = vm = newConversationVMFor(run))
  defer: vm.dispose()
  ctx.runUntil(proc(): bool =
    vm.phase.val == LoadPhase.failed or
      (vm.readiness.has("conversations") and vm.readiness.has("transcript")))
  result = %*{"state": state.name, "profile": profile.name,
              "phase": $vm.phase.val, "marks": marksJson(vm.readiness)}
  if prompt.len > 0 and vm.phase.val == LoadPhase.ready and
      vm.selectedId.val.len > 0:
    vm.setDraft(prompt)
    interaction("send", proc() = vm.send())
    ctx.runUntil(proc(): bool =
      vm.replyPhase.val in {ReplyPhase.idle, ReplyPhase.failed})
    result["reply"] = marksJson(vm.replyReadiness)
    if vm.replyPhase.val == ReplyPhase.failed:
      result["replyError"] = %vm.replyError.val
  if vm.phase.val == LoadPhase.ready and vm.conversations.val.len >= 2:
    # The first conversation not already open: opening the open one asks
    # nothing.
    var other = vm.conversations.val[0].id
    for c in vm.conversations.val:
      if c.id != vm.selectedId.val:
        other = c.id
        break
    let clickedAt = monotonicNowMs()
    interaction("select", proc() = vm.select(other))
    ctx.runUntil(proc(): bool = not vm.transcriptLoading.val)
    result["select"] = %*{"at": clickedAt - vm.readiness.loadStartMs,
                          "ready": monotonicNowMs() - clickedAt}
  # Stopped before `dispose`, so the disposal's stops are not abandoned
  # flights of the run.
  let recorded = stopTimeline()
  result["verdicts"] = verdictsJson(recorded)
  if withTimeline: result["timeline"] = timelineJson(recorded)

proc measureAll*(stateNames, profileNames: seq[string];
                 prompt: string; withTimeline = false): JsonNode =
  var runs = newJArray()
  for state in conversationEditorStates():
    if stateNames.len > 0 and state.name notin stateNames: continue
    if profileNames.len == 0:
      runs.add measure(state, state.profile, prompt, withTimeline)
    else:
      for name in profileNames:
        runs.add measure(state, networkPreset(name), prompt, withTimeline)
  %*{"runs": runs}

proc splitList(s: string): seq[string] =
  for part in s.split(','):
    let p = part.strip
    if p.len > 0: result.add p

when isMainModule:
  var states, profiles: seq[string]
  var prompt = "Plan my week"
  var withTimeline = false
  for kind, key, value in getopt(commandLineParams()):
    if kind in {cmdLongOption, cmdShortOption}:
      case key
      of "profiles": profiles = splitList(value)
      of "states": states = splitList(value)
      of "prompt": prompt = value
      of "timeline": withTimeline = true
      else:
        stderr.writeLine "unknown option --" & key
        quit 2
  try:
    echo measureAll(states, profiles, prompt, withTimeline).pretty
  except ValueError as e:
    stderr.writeLine e.msg
    quit 2
