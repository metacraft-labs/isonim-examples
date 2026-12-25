## test_cocoa_launcher_element_tree — RS-M11c / EX-M23c headline test
## (macOS only).
##
## Drives the *real* ``build/backends/isonim-examples-cocoa`` binary
## via ``startProcess``, opens a *real* WebSocket connection to its
## bridge port, decodes the live F / M / I packet stream, and asserts:
##
##   1. The first M is ``hello`` with ``capabilities.elementTree =
##      true``; an ``element-tree`` M packet arrives before the first
##      F packet. The manifest's ``elements`` array contains the
##      three seeded task rows + a filter bar + a summary entry.
##   2. After ten further frames with no VM action, no further
##      ``element-tree`` packets are emitted.
##   3. An I packet that resizes the surface triggers a fresh
##      ``element-tree`` packet within ``StateChangeDeadlineMs``.
##
## No mocks, no in-process frame source substitute. The launcher
## binary IS the producer.
##
## The launcher binary is resolved in this order:
##
##   1. ``$ISONIM_EXAMPLES_COCOA_BIN``.
##   2. ``<repo-root>/build/backends/isonim-examples-cocoa``.
##   3. FAIL the test (not skip) with a clear error pointing at
##      ``just build-backends-macos``.
##
## Compile-time gate. The whole suite body is wrapped in
## ``when defined(macosx):``. On Linux the file compiles as a single
## ``check true`` stub pointing at the gate (mirror of the existing
## ``test_cocoa_launcher_macos_only.nim`` pattern). NEVER skipped at
## runtime; never weakened.

import std/[unittest]

when defined(macosx):
  import std/[asyncdispatch, asyncnet, json, nativesockets, net,
              os, osproc, random, strutils, times]

  import isonim_render_serve

  import ./helpers/ws_handshake

  const
    ManifestDeadlineMs = 1500
    StateChangeDeadlineMs = 1500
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

  # -------------------------------------------------------------------------
  # WS client — hand-rolled, real RFC 6455 framing (mirror of
  # tests/test_gpui_launcher_element_tree.nim).
  # -------------------------------------------------------------------------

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
    let payload = bytesToString(encodeInput(ipkt))
    let mask = randMaskKey()
    let frame = encodeWsClientFrame(wsOpBinary, payload, mask)
    await sock.send(frame)

  # -------------------------------------------------------------------------
  # Binary resolution
  # -------------------------------------------------------------------------

  proc resolveLauncherBinary(): string =
    let envPath = getEnv("ISONIM_EXAMPLES_COCOA_BIN")
    if envPath.len > 0:
      if fileExists(envPath): return envPath
      raise newException(IOError,
        "$ISONIM_EXAMPLES_COCOA_BIN points at non-existent file: " &
          envPath)
    let repoRoot = currentSourcePath().parentDir().parentDir()
    let local = repoRoot / "build" / "backends" / "isonim-examples-cocoa"
    if fileExists(local): return local
    raise newException(IOError,
      "isonim-examples-cocoa binary not found at " & local & "\n" &
      "Run `just build-backends-macos` in isonim-examples first, " &
      "or set $ISONIM_EXAMPLES_COCOA_BIN to a built binary.")

  proc pickPort(): int =
    let s = newSocket()
    s.bindAddr(Port(0))
    let p = s.getLocalAddr()[1]
    s.close()
    int(p)

  proc waitForListen(port: int; deadlineMs: int): bool =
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

  # -------------------------------------------------------------------------
  # Fixtures
  # -------------------------------------------------------------------------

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

  # -------------------------------------------------------------------------
  # Suite
  # -------------------------------------------------------------------------

  suite "Cocoa launcher element-tree":

    setup:
      randomize()

    test "manifest arrives within deadline with task / filter / summary entries":
      let l = launch()
      defer: l.stop()
      proc flow(): Future[ElementTreeManifest] {.async.} =
        let sock = await connectWs(l.port)
        let dec = newDecState()
        let start = epochTime()
        var helloSeen = false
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
              if not helloSeen:
                let helloJson = parseJson(meta.json)
                doAssert helloJson["type"].getStr == "hello"
                doAssert helloJson["capabilities"][
                  "elementTree"].getBool == true,
                  "Cocoa launcher must advertise capabilities.elementTree=true"
                helloSeen = true
          of 'F', 'W', 'V':
            doAssert false,
              "frame packet arrived before the first element-tree manifest"
          else: discard
        sock.close()
        raise newException(IOError, "no manifest arrived within deadline")
      let manifest = waitFor flow()
      check manifest.surfaceWidth > 0
      check manifest.surfaceHeight > 0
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
      for e in manifest.elements:
        check e.bounds.x >= 0
        check e.bounds.y >= 0
        check e.bounds.x + e.bounds.w <= manifest.surfaceWidth
        check e.bounds.y + e.bounds.h <= manifest.surfaceHeight

    test "idle frames do NOT trigger a new element-tree manifest":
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
      check r.initialManifests == 1
      check r.postManifests == 0

    test "state change (I packet) re-emits the manifest":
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
        let resizePkt = encodeInputEvent(InputEvent(
          kind: iekResize, width: 1024, height: 480))
        var phase: int = 0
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
      check r.seenAfter >= 1

else:
  suite "Cocoa launcher element-tree (macOS gate)":
    test "compile-time gated; see test_cocoa_launcher_element_tree.nim header":
      check true
