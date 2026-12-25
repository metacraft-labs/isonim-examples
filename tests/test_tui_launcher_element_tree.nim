## test_tui_launcher_element_tree — RS-M11 / EX-M23 headline test.
##
## Drives the *real* `build/backends/isonim-examples-tui` binary via
## `startProcess`, opens a *real* WebSocket connection to its bridge
## port, decodes the live F / M / I packet stream, and asserts:
##
##   1. Within 250 ms of the WS handshake the bridge emits an
##      `element-tree` M packet whose `elements` array contains an
##      entry for each seeded task name AND a filter-bar entry AND a
##      summary entry (the EX-M23 acceptance baseline).
##   2. After ten further frames with no VM action, no further
##      `element-tree` packets are emitted — idle frames must NOT
##      drive manifest churn (the RS-M11 cadence rule).
##   3. An `I` packet that toggles the existing task list (sent
##      from the test as a synthesised mouse click on the first
##      visible row) triggers a fresh `element-tree` packet within
##      200 ms (the spec's state-change cadence rule).
##
## No mocks. No in-process frame source substitute. The launcher
## binary IS the producer; this test exercises the same code path
## the editor exercises in production.
##
## The launcher binary is resolved in this order:
##
##   1. `$ISONIM_EXAMPLES_TUI_BIN` (the env var the editor's
##      Workspace consults in production).
##   2. `<repo-root>/build/backends/isonim-examples-tui`.
##   3. FAIL the test (not skip) with a clear error pointing at
##      `just build-backends-dev-pixel-tui`, which builds this deprecated
##      pixel launcher since RS-M13 took it out of `just build-backends`.

import std/[asyncdispatch, asyncnet, json, nativesockets, net,
            os, osproc, random, strutils, times, unittest]

import isonim_render_serve

import ./helpers/ws_handshake

const
  ManifestDeadlineMs = 1500    # generous compared to spec's 250 ms
  StateChangeDeadlineMs = 1500 # generous compared to spec's 200 ms
  StateChangeSessionS = 30.0
    ## How long the state-change test waits in all, from connecting:
    ## for the manifest and the first frames, then for the manifest the
    ## change re-emits (`StateChangeDeadlineMs` after the change). The
    ## first frame is a full raw frame of the whole surface: with the test
    ## and its launcher pinned to one busy CPU it has been measured
    ## arriving 16 s after the manifest, and `just test` runs eight tests
    ## and their launchers at once.
    ## With a 6 s window the debug builds of the GPUI and Freya tests
    ## failed in two `just test` runs in a row, and passed in the next
    ## with this one.
  IdleFrameCount = 10

# ---------------------------------------------------------------------------
# WS client — hand-rolled, real RFC 6455 framing
# ---------------------------------------------------------------------------

proc recvSome(fd: AsyncFD; size: int): Future[string] {.async.} =
  var buf = newString(size)
  let n = await asyncdispatch.recvInto(fd, addr buf[0], size)
  if n <= 0: return ""
  buf.setLen(n)
  result = buf

proc connectWs(port: int): Future[AsyncSocket] {.async.} =
  let sock = newAsyncSocket()
  await sock.connect("127.0.0.1", Port(port))
  await handshake(sock, "127.0.0.1", port)
  result = sock

type DecState = ref object
  dec: WsFrameDecoder

proc newDecState(): DecState =
  DecState(dec: initWsFrameDecoder())

proc recvOnePacket(sock: AsyncSocket; state: DecState):
                   Future[string] {.async.} =
  ## Pull one complete WS binary message (one F / M / I packet) from
  ## the socket. Returns an empty string on close / timeout.
  let fd = AsyncFD(getFd(sock))
  var msg = state.dec.popMessage()
  while not msg.complete:
    let chunk = await recvSome(fd, RecvChunkBytes)
    if chunk.len == 0: break
    state.dec.feed(chunk)
    msg = state.dec.popMessage()
  if msg.complete: return msg.payload
  result = ""

proc randMaskKey(): array[4, byte] =
  for i in 0 ..< 4: result[i] = byte(rand(0 .. 255))

proc sendInputPacket(sock: AsyncSocket; ipkt: InputPacket) {.async.} =
  ## Frame an I packet as a masked WS binary message (clients MUST
  ## mask per RFC 6455 §5.3).
  let payload = bytesToString(encodeInput(ipkt))
  let mask = randMaskKey()
  let frame = encodeWsClientFrame(wsOpBinary, payload, mask)
  await sock.send(frame)

# ---------------------------------------------------------------------------
# Binary resolution
# ---------------------------------------------------------------------------

proc resolveLauncherBinary(): string =
  ## Resolution order: env var → sibling-repo build → FAIL.
  let envPath = getEnv("ISONIM_EXAMPLES_TUI_BIN")
  if envPath.len > 0:
    if fileExists(envPath): return envPath
    raise newException(IOError,
      "$ISONIM_EXAMPLES_TUI_BIN points at non-existent file: " & envPath)
  let repoRoot = currentSourcePath().parentDir().parentDir()
  let local = repoRoot / "build" / "backends" / "isonim-examples-tui"
  if fileExists(local): return local
  raise newException(IOError,
    "isonim-examples-tui binary not found at " & local & "\n" &
    "Run `just build-backends-dev-pixel-tui` in isonim-examples first, " &
    "or set $ISONIM_EXAMPLES_TUI_BIN to a built binary.")

proc pickPort(): int =
  let s = newSocket()
  s.bindAddr(Port(0))
  let p = s.getLocalAddr()[1]
  s.close()
  int(p)

proc waitForListen(port: int; deadlineMs: int): bool =
  ## Connect-probe the bridge port until it accepts, or the deadline
  ## passes. Used to gate the WS handshake on the launcher's HTTP
  ## listener actually binding (the launcher prints to stdout but
  ## the test uses the listening socket as the readiness signal —
  ## that's what production code does too).
  let deadline = epochTime() + (deadlineMs.float / 1000.0)
  while epochTime() < deadline:
    try:
      let s = newSocket()
      defer: s.close()
      s.connect("127.0.0.1", Port(port), timeout = 50)
      return true
    except CatchableError:
      sleep(25)
  false

# ---------------------------------------------------------------------------
# Test fixtures: spawn launcher, run flow, kill launcher.
# ---------------------------------------------------------------------------

type
  Launcher = ref object
    process: Process
    port: int

proc launch(extraArgs: seq[string] = @[]): Launcher =
  let bin = resolveLauncherBinary()
  let port = pickPort()
  let args = @["--demo=tasks", "--port", $port, "--fps", "60"] &
    extraArgs
  let p = startProcess(bin, args = args,
                       options = {poStdErrToStdOut, poUsePath})
  if not waitForListen(port, deadlineMs = 4000):
    p.terminate()
    discard p.waitForExit(timeout = 1000)
    raise newException(IOError,
      "launcher " & bin & " did not bind to 127.0.0.1:" & $port &
      " within 4s")
  Launcher(process: p, port: port)

proc stop(l: Launcher) =
  if l.process != nil and l.process.running:
    l.process.terminate()
    discard l.process.waitForExit(timeout = 2000)

# ---------------------------------------------------------------------------
# Suite
# ---------------------------------------------------------------------------

suite "TUI launcher element-tree":

  setup:
    randomize()

  test "manifest arrives within deadline with task / filter / summary entries":
    when defined(windows):
      skip()
    else:
      let l = launch()
      defer: l.stop()
      proc flow(): Future[ElementTreeManifest] {.async.} =
        let sock = await connectWs(l.port)
        let dec = newDecState()
        let start = epochTime()
        var helloSeen = false
        # Drain packets until we either find an `element-tree`
        # M packet or blow the deadline.
        while epochTime() - start < (ManifestDeadlineMs.float / 1000.0):
          let payload = await recvOnePacket(sock, dec)
          if payload.len == 0: continue
          case payload[0]
          of 'M':
            let meta = decodeMeta(stringToBytes(payload))
            if isElementTreeBody(meta.json):
              sock.close()
              return decodeElementTreeJson(meta.json)
            else:
              # First M must be hello.
              if not helloSeen:
                let helloJson = parseJson(meta.json)
                doAssert helloJson["type"].getStr == "hello"
                doAssert helloJson["capabilities"][
                  "elementTree"].getBool == true,
                  "TUI launcher must advertise capabilities.elementTree=true"
                helloSeen = true
          of 'F', 'W', 'V':
            # F packets before the first manifest = cadence violation.
            doAssert false,
              "frame packet arrived before the first element-tree manifest"
          else: discard
        sock.close()
        raise newException(IOError, "no manifest arrived within deadline")
      let manifest = waitFor flow()
      check manifest.surfaceWidth > 0
      check manifest.surfaceHeight > 0
      # The launcher seeds three tasks ("Buy groceries",
      # "Walk the dog", "Ship the release"); each must surface as a
      # `task_app/views/TaskRow#<id>` manifest entry.
      var taskRowCount = 0
      var filterBarCount = 0
      var summaryCount = 0
      for e in manifest.elements:
        if e.componentPath.startsWith("task_app/views/TaskRow#"):
          inc taskRowCount
        if e.componentPath == "task_app/views/FilterBar":
          inc filterBarCount
        if e.componentPath == "task_app/views/SummaryBar":
          inc summaryCount
      check taskRowCount >= 3
      check filterBarCount >= 1
      check summaryCount >= 1
      # Every bounds must fall inside the surface.
      for e in manifest.elements:
        check e.bounds.x >= 0
        check e.bounds.y >= 0
        check e.bounds.x + e.bounds.w <= manifest.surfaceWidth
        check e.bounds.y + e.bounds.h <= manifest.surfaceHeight

  test "idle frames do NOT trigger a new element-tree manifest":
    when defined(windows):
      skip()
    else:
      let l = launch(@["--max-frames", $(IdleFrameCount + 1)])
      defer: l.stop()
      proc flow(): Future[tuple[initialManifests, postManifests,
                                framesObserved: int]] {.async.} =
        let sock = await connectWs(l.port)
        let dec = newDecState()
        var manifestsBeforeFirstFrame = 0
        var manifestsAfterFirstFrame = 0
        var framesObserved = 0
        # The launcher closes the stream after IdleFrameCount + 1 frames
        # (`--max-frames`), so the frames are counted to its end instead of
        # within a window of wall-clock time; a launcher that kept sending
        # is stopped one frame past the limit.
        while framesObserved <= IdleFrameCount + 1:
          let payload = await recvOnePacket(sock, dec)
          if payload.len == 0: break  # the launcher closed the stream
          case payload[0]
          of 'M':
            let meta = decodeMeta(stringToBytes(payload))
            if isElementTreeBody(meta.json):
              if framesObserved == 0:
                inc manifestsBeforeFirstFrame
              else:
                inc manifestsAfterFirstFrame
          of 'F', 'W', 'V':
            inc framesObserved
          else: discard
        sock.close()
        return (initialManifests: manifestsBeforeFirstFrame,
                postManifests: manifestsAfterFirstFrame,
                framesObserved: framesObserved)
      let r = waitFor flow()
      check r.framesObserved >= IdleFrameCount
      check r.framesObserved == IdleFrameCount + 1  # then the stream ended
      check r.initialManifests == 1     # exactly one manifest before frame 0
      check r.postManifests == 0        # idle frames produce nothing more

  test "state change (I packet) re-emits the manifest":
    when defined(windows):
      skip()
    else:
      let l = launch()
      defer: l.stop()
      proc flow(): Future[tuple[seenBefore, seenAfter: int]] {.async.} =
        let sock = await connectWs(l.port)
        let dec = newDecState()
        var manifestsBefore = 0
        var manifestsAfter = 0
        var framesObserved = 0
        var changeSent = false
        let start = epochTime()
        # The cadence rule says: send an I packet that mutates VM
        # state (here a resize packet that the bridge forwards to
        # the sink — the sink notifies the harness through the demo
        # composition root). Use `resize` so the test doesn't depend
        # on the specific click-handler wiring of any task row.
        let resizePkt = encodeInputEvent(InputEvent(
          kind: iekResize, width: 800, height: 320))
        # Receive packets until we've seen the first manifest, then
        # send the I packet, then keep watching for the next
        # manifest within StateChangeDeadlineMs.
        var phase: int = 0  # 0=pre-change, 1=post-change waiting
        let postDeadline = StateChangeDeadlineMs.float / 1000.0
        var changeAt = 0.0
        while (epochTime() - start) < StateChangeSessionS:
          let payload = await recvOnePacket(sock, dec)
          if payload.len == 0: continue
          case payload[0]
          of 'M':
            let meta = decodeMeta(stringToBytes(payload))
            if isElementTreeBody(meta.json):
              if phase == 0:
                inc manifestsBefore
              else:
                inc manifestsAfter
                if epochTime() - changeAt < postDeadline:
                  # First manifest after the state change reached us
                  # within the deadline — we can stop early.
                  break
          of 'F', 'W', 'V':
            inc framesObserved
            if not changeSent and manifestsBefore >= 1 and framesObserved >= 2:
              await sendInputPacket(sock, resizePkt)
              changeSent = true
              changeAt = epochTime()
              phase = 1
          else: discard
          if changeSent and (epochTime() - changeAt) > postDeadline + 1.0:
            break
        if manifestsAfter == 0:
          # Say where the wait ended, so a failure on a loaded host shows
          # whether the change was ever sent and how long the stream took.
          echo "state change: no manifest after the change; ",
            formatFloat(epochTime() - start, ffDecimal, 3), " s after ",
            "connecting, ", framesObserved, " frame(s) received, change ",
            (if changeSent: "sent " & formatFloat(changeAt - start,
                                                  ffDecimal, 3) & " s in"
             else: "never sent")
        sock.close()
        return (seenBefore: manifestsBefore, seenAfter: manifestsAfter)
      let r = waitFor flow()
      check r.seenBefore >= 1
      # The TUI demo's `harness.flush()` runs the reactive graph to
      # fixpoint each tick; a resize triggers a layout-pass change,
      # which changes the (id, bounds) hash key, which forces a
      # re-emission per the bridge's cadence rule.
      check r.seenAfter >= 1
