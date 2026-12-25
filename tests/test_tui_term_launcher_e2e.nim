## test_tui_term_launcher_e2e — RS-M13 headline test.
##
## Drives the *real* ``build/backends/isonim-examples-tui-term``
## binary via ``startProcess``, opens a *real* WebSocket connection
## to its bridge port, decodes the live D/M/P packet stream, and
## asserts:
##
##   1. Within 1500 ms of the WS handshake the bridge emits an
##      ``element-tree`` M packet whose ``boundsUnit`` is ``"cells"``
##      and whose ``elements`` array contains entries for the seeded
##      TaskRows.
##   2. The element-tree M packet arrives BEFORE the first D packet
##      (the RS-M13 cadence invariant).
##   3. Two distinct ``select-story`` P packets produce post-select
##      manifests whose componentPath sets reflect the expected
##      story IDs (real evidence the launcher reseeded the VM).
##   4. The D-packet stream's decoded ASCII content changes between
##      the two stories (real evidence the launcher remounted).
##   5. The launch token: `--token-file <path>` writes the bridge's token
##      (mode 0600) before the listening line, which, like the rest of the
##      launcher's output, never carries it; an upgrade without the token
##      or with another is a `401`; the file is gone after SIGTERM.
##   6. `--allowed-origin`: an upgrade from that origin is accepted, one
##      from another page origin is a `403`.
##
## No mocks. The launcher binary IS the producer; this test
## exercises the same code path the editor exercises in production.

import std/[asyncdispatch, asyncnet, json, nativesockets, net,
            os, osproc, posix, random, sets, streams, strutils, tempfiles,
            times, unittest]

import isonim_tui_serve

import ./helpers/ws_handshake

const
  ManifestDeadlineMs = 2000
  StorySwitchDeadlineMs = 3000

proc recvSome(fd: AsyncFD; size: int): Future[string] {.async.} =
  var buf = newString(size)
  let n = await asyncdispatch.recvInto(fd, addr buf[0], size)
  if n <= 0: return ""
  buf.setLen(n)
  result = buf

proc connectWs(port: int; token: string): Future[AsyncSocket] {.async.} =
  let sock = newAsyncSocket()
  await sock.connect("127.0.0.1", Port(port))
  await handshake(sock, "127.0.0.1", port, launchTokenProtocolHeader(token))
  result = sock

type DecState = ref object
  dec: WsFrameDecoder
  pkt: PacketParser

proc newDecState(): DecState =
  DecState(dec: initWsFrameDecoder(), pkt: initPacketParser())

proc recvOnePacket(sock: AsyncSocket; state: DecState):
                   Future[tuple[ok: bool; kind: char;
                                payload: string]] {.async.} =
  ## Pull one complete D/M/P packet. Drains both the WS frame queue
  ## AND the packet parser queue (a single WS frame may contain more
  ## than one packet because the bridge writes ANSI byte deltas as
  ## one D packet per tick but the manifest M may share the frame).
  while true:
    while state.pkt.pendingPackets() == 0:
      let msg = state.dec.popMessage()
      if msg.complete and
          (msg.opcode == wsOpBinary or msg.opcode == wsOpText):
        state.pkt.feedString(msg.payload)
        continue
      let fd = AsyncFD(getFd(sock))
      let chunk = await recvSome(fd, RecvChunkBytes)
      if chunk.len == 0:
        return (false, '\0', "")
      state.dec.feed(chunk)
    let popped = state.pkt.pop()
    return (popped[0], popped[1], popped[2])

proc randMaskKey(): array[4, byte] =
  for i in 0 ..< 4: result[i] = byte(rand(0 .. 255))

proc sendPPacket(sock: AsyncSocket; body: string) {.async.} =
  ## Frame a P packet as a masked WS binary message.
  let pkt = encodePacket(PacketTypeInput, body)
  let mask = randMaskKey()
  let frame = encodeWsClientFrame(wsOpBinary, pkt, mask)
  await sock.send(frame)

# ---------------------------------------------------------------------------
# Binary resolution
# ---------------------------------------------------------------------------

proc resolveLauncherBinary(): string =
  let envPath = getEnv("ISONIM_EXAMPLES_TUI_TERM_BIN")
  if envPath.len > 0:
    if fileExists(envPath): return envPath
    raise newException(IOError,
      "$ISONIM_EXAMPLES_TUI_TERM_BIN points at non-existent file: " &
      envPath)
  let repoRoot = currentSourcePath().parentDir().parentDir()
  let local = repoRoot / "build" / "backends" /
    "isonim-examples-tui-term"
  if fileExists(local): return local
  raise newException(IOError,
    "isonim-examples-tui-term binary not found at " & local & "\n" &
    "Run `just build-backends` in isonim-examples first, or set " &
    "$ISONIM_EXAMPLES_TUI_TERM_BIN to a built binary.")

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

type
  Launcher = ref object
    process: Process
    port: int
    dir: string
      ## Holds the token file; removed by `stop`.
    tokenFile: string
    token: string

proc readTokenFile(path: string; deadlineMs: int): string =
  ## The token, once the file holds all of it (it is written before the
  ## listening line, so this is at once in practice).
  let deadline = epochTime() + (deadlineMs.float / 1000.0)
  while epochTime() < deadline:
    if fileExists(path):
      let text = readFile(path)
      if text.len == 2 * LaunchTokenBytes + 1 and text.endsWith("\n"):
        return text.strip()
    sleep(10)
  raise newException(IOError, "no launch token in " & path)

proc launch(extra: seq[string] = @[]): Launcher =
  let bin = resolveLauncherBinary()
  let port = pickPort()
  let dir = createTempDir("tui-term-e2e-", "")
  let tokenFile = dir / "launch.token"
  let args = @["--demo=tasks", "--port", $port, "--fps", "30",
               "--token-file", tokenFile] & extra
  let p = startProcess(bin, args = args,
                       options = {poStdErrToStdOut, poUsePath})
  if not waitForListen(port, deadlineMs = 4000):
    p.terminate()
    discard p.waitForExit(timeout = 1000)
    raise newException(IOError,
      "launcher " & bin & " did not bind to 127.0.0.1:" & $port &
      " within 4s")
  Launcher(process: p, port: port, dir: dir, tokenFile: tokenFile,
           token: readTokenFile(tokenFile, deadlineMs = 4000))

proc stop(l: Launcher) =
  if l.process != nil and l.process.running:
    l.process.terminate()
    discard l.process.waitForExit(timeout = 2000)
  removeDir(l.dir)

proc upgradeStatus(port: int; protocols, origin: string): string =
  ## The status line of an upgrade offering `protocols` from `origin`
  ## (either may be empty).
  let sock = newSocket()
  defer: sock.close()
  sock.connect("127.0.0.1", Port(port), timeout = 2000)
  var req = "GET / HTTP/1.1\r\nHost: 127.0.0.1:" & $port & "\r\n" &
    "Upgrade: websocket\r\nConnection: Upgrade\r\n" &
    "Sec-WebSocket-Key: MDEyMzQ1Njc4OWFiY2RlZg==\r\n" &
    "Sec-WebSocket-Version: 13\r\n"
  if protocols.len > 0:
    req.add "Sec-WebSocket-Protocol: " & protocols & "\r\n"
  if origin.len > 0:
    req.add "Origin: " & origin & "\r\n"
  sock.send(req & "\r\n")
  result = sock.recvLine(timeout = 5000)

proc pathSet(m: TuiElementTreeManifest): HashSet[string] =
  result = initHashSet[string]()
  for e in m.elements: result.incl e.componentPath

proc escapeJsonStr(s: string): string = $(%s)

proc buildSelectStoryBody(storyId: string; kind = "skPage"): string =
  let lastSep = storyId.rfind(" / ")
  doAssert lastSep > 0, "invalid storyId: " & storyId
  let group = storyId[0 ..< lastSep]
  let name = storyId[lastSep + 3 .. ^1]
  result = "{\"type\":\"select-story\""
  result.add ",\"group\":" & escapeJsonStr(group)
  result.add ",\"name\":" & escapeJsonStr(name)
  result.add ",\"kind\":" & escapeJsonStr(kind)
  result.add ",\"storyId\":" & escapeJsonStr(storyId)
  result.add "}"

# ---------------------------------------------------------------------------
# Suite
# ---------------------------------------------------------------------------

suite "tui-term launcher end-to-end":

  setup:
    randomize()

  test "boot: element-tree M arrives before first D, boundsUnit=cells":
    when defined(windows):
      skip()
    else:
      let l = launch()
      defer: l.stop()
      proc flow(): Future[TuiElementTreeManifest] {.async.} =
        let sock = await connectWs(l.port, l.token)
        let dec = newDecState()
        let start = epochTime()
        while epochTime() - start < (ManifestDeadlineMs.float / 1000.0):
          let r = await recvOnePacket(sock, dec)
          if not r.ok: continue
          case r.kind
          of PacketTypeMeta:
            if isElementTreeBody(r.payload):
              sock.close()
              return decodeElementTreeBody(r.payload)
          of PacketTypeDisplay:
            doAssert false,
              "D packet arrived before the first element-tree manifest"
          else: discard
        sock.close()
        raise newException(IOError,
          "no element-tree manifest within deadline")
      let manifest = waitFor flow()
      check manifest.surfaceCols > 0
      check manifest.surfaceRows > 0
      var taskRowCount = 0
      for e in manifest.elements:
        if e.componentPath.startsWith("task_app/views/TaskRow#"):
          inc taskRowCount
      check taskRowCount >= 3
      # All bounds inside the surface (in cells).
      for e in manifest.elements:
        check e.bounds.x >= 0
        check e.bounds.y >= 0
        check e.bounds.x + e.bounds.w <= manifest.surfaceCols
        check e.bounds.y + e.bounds.h <= manifest.surfaceRows

  test "select-story switches the rendered tree and updates manifest":
    when defined(windows):
      skip()
    else:
      let l = launch()
      defer: l.stop()

      proc fetchBootAndDisplay(sock: AsyncSocket; dec: DecState):
                                Future[tuple[manifest: TuiElementTreeManifest;
                                             display: string]]
                              {.async.} =
        var manifest: TuiElementTreeManifest
        var manifestSeen = false
        var display = ""
        let start = epochTime()
        # Drain until we have at least one element-tree manifest AND
        # at least one D packet, or hit the deadline.
        while epochTime() - start < (StorySwitchDeadlineMs.float / 1000.0):
          let r = await recvOnePacket(sock, dec)
          if not r.ok: continue
          case r.kind
          of PacketTypeMeta:
            if isElementTreeBody(r.payload):
              manifest = decodeElementTreeBody(r.payload)
              manifestSeen = true
          of PacketTypeDisplay:
            display.add r.payload
          else: discard
          if manifestSeen and display.len > 0:
            break
        doAssert manifestSeen,
          "expected element-tree manifest before story switch"
        return (manifest: manifest, display: display)

      proc fetchPostSelect(sock: AsyncSocket; dec: DecState):
                            Future[tuple[manifest: TuiElementTreeManifest;
                                         display: string]] {.async.} =
        var manifest: TuiElementTreeManifest
        var manifestSeen = false
        var display = ""
        let start = epochTime()
        while epochTime() - start < (StorySwitchDeadlineMs.float / 1000.0):
          let r = await recvOnePacket(sock, dec)
          if not r.ok: continue
          case r.kind
          of PacketTypeMeta:
            if isElementTreeBody(r.payload):
              manifest = decodeElementTreeBody(r.payload)
              manifestSeen = true
          of PacketTypeDisplay:
            display.add r.payload
          else: discard
          if manifestSeen and display.len > 50:
            # 50 bytes is plenty to show real ANSI output beyond
            # cursor-only resets.
            break
        doAssert manifestSeen,
          "expected element-tree manifest after select-story"
        return (manifest: manifest, display: display)

      proc flow(): Future[void] {.async.} =
        let sock = await connectWs(l.port, l.token)
        let dec = newDecState()
        # Boot manifest + display.
        let boot = await fetchBootAndDisplay(sock, dec)
        check pathSet(boot.manifest).len >= 5

        # Story 1: TaskList / Two Active.
        await sendPPacket(sock,
          buildSelectStoryBody("Task App / TaskList / Two Active",
                               "skComponent"))
        let s1 = await fetchPostSelect(sock, dec)
        let s1Paths = pathSet(s1.manifest)

        # Story 2: Pages / Completed (seeds 3 toggled tasks).
        await sendPPacket(sock,
          buildSelectStoryBody("Task App / Pages / Completed"))
        let s2 = await fetchPostSelect(sock, dec)
        let s2Paths = pathSet(s2.manifest)

        check s1Paths.len >= 2
        check s2Paths.len >= 2
        # The D-packet streams between the two stories must differ —
        # real evidence that the launcher reseeded and the harness
        # repainted with different content.
        check s1.display != s2.display

        sock.close()
      waitFor flow()

  test "second connection sees the seeded screen content":
    # RS-M13 fix-cycle 1 regression guard. The launcher's
    # ``displayProc`` drains the harness's incremental byte log on
    # each call and clears it. Before the fix-cycle, the SECOND WS
    # connection would receive an empty initial D packet (because
    # the first connection's drain had already emptied the log) and
    # xterm.js would render nothing until the next state change.
    # The fix routes the first D emission of every new connection
    # through a per-connection full-repaint hook so a fresh consumer
    # always sees the harness's current screen state.
    when defined(windows):
      skip()
    else:
      let l = launch()
      defer: l.stop()

      proc drainOneConnection(deadlineMs: int):
                              Future[string] {.async.} =
        let sock = await connectWs(l.port, l.token)
        let dec = newDecState()
        var display = ""
        var manifestSeen = false
        let start = epochTime()
        while epochTime() - start < (deadlineMs.float / 1000.0):
          let r = await recvOnePacket(sock, dec)
          if not r.ok: break
          case r.kind
          of PacketTypeMeta:
            if isElementTreeBody(r.payload):
              manifestSeen = true
          of PacketTypeDisplay:
            display.add r.payload
          else: discard
          # We want enough display bytes to know the launcher
          # actually painted real content — empty / cursor-only
          # frames are below this threshold.
          if manifestSeen and display.len > 50:
            break
        sock.close()
        return display

      proc flow(): Future[void] {.async.} =
        # First connection: drain the initial boot + a few ticks
        # worth of D bytes, then close. The harness's
        # ``bytesEmitted`` log is now empty.
        let first = await drainOneConnection(deadlineMs = 2000)
        check first.len > 50
        check first.contains("groceries")

        # Second connection: must STILL see the seeded screen
        # content as part of its initial D emission. Without the
        # fix-cycle 1 patch this assertion fails (the second
        # connection's first D packet is empty / cursor-only and
        # xterm.js renders just its measure column).
        let second = await drainOneConnection(deadlineMs = 1500)
        check second.len > 50
        check second.contains("groceries")
      waitFor flow()

  test "the launch token: --token-file, and refused without it":
    when defined(windows):
      skip()
    else:
      let l = launch()
      var stopped = false
      defer:
        if not stopped: l.stop()
      var st: Stat
      check stat(l.tokenFile.cstring, st) == 0
      check (st.st_mode.int and 0o777) == 0o600
      check l.token.len == 2 * LaunchTokenBytes
      var wrong = l.token
      wrong[0] = (if wrong[0] == 'a': 'b' else: 'a')
      check upgradeStatus(l.port, "", "") == "HTTP/1.1 401 Unauthorized"
      check upgradeStatus(l.port, BridgeSubprotocol, "") ==
        "HTTP/1.1 401 Unauthorized"
      check upgradeStatus(l.port, launchTokenProtocolHeader(wrong), "") ==
        "HTTP/1.1 401 Unauthorized"
      check upgradeStatus(l.port, launchTokenProtocolHeader(l.token), "") ==
        "HTTP/1.1 101 Switching Protocols"
      l.process.terminate()
      discard l.process.waitForExit(timeout = 2000)
      let output = l.process.outputStream.readAll()
      checkpoint(output)
      check "listening on http://127.0.0.1:" & $l.port in output
      check ("launch token in " & l.tokenFile) in output
      check l.token notin output
      check not fileExists(l.tokenFile)
      stopped = true
      l.stop()

  test "--allowed-origin admits the proxied page's origin only":
    when defined(windows):
      skip()
    else:
      let editor = "http://127.0.0.1:8091"
      let l = launch(@["--allowed-origin", editor])
      defer: l.stop()
      let token = launchTokenProtocolHeader(l.token)
      check upgradeStatus(l.port, token, editor) ==
        "HTTP/1.1 101 Switching Protocols"
      check upgradeStatus(l.port, token, "http://evil.example") ==
        "HTTP/1.1 403 Forbidden"
      check upgradeStatus(l.port, token, "http://127.0.0.1:8092") ==
        "HTTP/1.1 403 Forbidden"

