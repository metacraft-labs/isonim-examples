## test_tui_term_bridge_launch_token — who may open the tui-term bridge's
## WebSocket.
##
## The bridge is isonim-tui-serve's server with a connection hook, so its
## upgrade passes that server's checks. The claims, against the production
## bridge object bound with `Port(0)`:
##
##   1. An upgrade that offers no launch token, only the bare
##      `isonim-tui-serve` subprotocol, or a token that is not this
##      bridge's is answered `401` before the protocol switch, and no
##      packet is sent.
##   2. An upgrade that offers this bridge's token completes the handshake
##      and receives the element-tree manifest first (the hook ran).
##   3. A foreign `Origin` is answered `403` even with the token; the
##      bridge's own origin and an origin in `allowedOrigins` are accepted.
##   4. Two bridges mint different tokens, and one's token does not open
##      the other.
##
## Real stack, no mocks: the production bridge object and real sockets.
## The harness closures return a fixed manifest and no display bytes.

import std/[asyncdispatch, asyncnet, base64, nativesockets, net, strutils,
            unittest]

import isonim_tui_serve
import editor/backends/tui_term_bridge

const ReplyTimeoutMs = 10_000

proc runAcceptLoop(server: TerminalBridgeServer) {.async.} =
  ## The accept loop, with the failure `close` causes swallowed.
  try:
    await server.acceptLoop()
  except CatchableError:
    discard

proc fixedManifest(): TuiElementTreeManifest {.gcsafe.} =
  TuiElementTreeManifest(surfaceCols: 10, surfaceRows: 2)

proc startBridge(allowedOrigins: seq[string] = @[]): TerminalBridgeServer =
  result = newTerminalBridgeServer(TerminalBridgeConfig(
    port: Port(0),
    frameIntervalMs: 50,
    allowedOrigins: allowedOrigins,
    displaySource: proc (): string {.closure, gcsafe.} = "",
    manifestSource: proc (): TuiElementTreeManifest {.closure, gcsafe.} =
      fixedManifest()))
  result.listen()
  asyncCheck runAcceptLoop(result)

proc upgradeRequest(port: Port; protocols, origin: string): string =
  result = "GET / HTTP/1.1\r\nHost: 127.0.0.1:" & $int(port) & "\r\n" &
    "Upgrade: websocket\r\nConnection: Upgrade\r\n" &
    "Sec-WebSocket-Key: " & encode("0123456789abcdef") & "\r\n" &
    "Sec-WebSocket-Version: 13\r\n"
  if protocols.len > 0:
    result.add "Sec-WebSocket-Protocol: " & protocols & "\r\n"
  if origin.len > 0:
    result.add "Origin: " & origin & "\r\n"
  result.add "\r\n"

proc exchange(port: Port; request: string): Future[string] {.async.} =
  ## Send `request`; return what arrives until the reply's header has been
  ## read and the first frame after it, if any, or until the server closes.
  let sock = newAsyncSocket()
  await sock.connect("127.0.0.1", port)
  await sock.send(request)
  let fd = AsyncFD(getFd(sock))
  var buf = newString(65536)
  while true:
    let head = result.find("\r\n\r\n")
    if head >= 0 and (not result.startsWith("HTTP/1.1 101") or
                      result.len > head + 4):
      break
    let n = asyncdispatch.recvInto(fd, addr buf[0], buf.len)
    if not await withTimeout(n, ReplyTimeoutMs):
      n.callback = proc () = discard
      break
    let got = n.read()
    if got <= 0:
      break
    result.add buf[0 ..< got]
  sock.close()

proc upgrade(port: Port; protocols: string; origin = ""): string =
  waitFor exchange(port, upgradeRequest(port, protocols, origin))

proc firstPacket(port: Port; protocols: string):
    Future[tuple[reply: string, kind: char, payload: string]] {.async.} =
  ## Upgrade, then read until the first D/M/P packet has arrived whole.
  let sock = newAsyncSocket()
  await sock.connect("127.0.0.1", port)
  await sock.send(upgradeRequest(port, protocols, ""))
  let fd = AsyncFD(getFd(sock))
  var buf = newString(65536)
  var decoder = initWsFrameDecoder()
  var parser = initPacketParser()
  var fed = false
  while true:
    if not fed:
      let head = result.reply.find("\r\n\r\n")
      if head >= 0:
        decoder.feed(result.reply[head + 4 .. ^1])
        fed = true
    if fed:
      let msg = decoder.popMessage()
      if msg.complete:
        parser.feedString(msg.payload)
        let (ok, kind, payload) = parser.pop()
        if ok:
          result.kind = kind
          result.payload = payload
          break
        continue
    let n = asyncdispatch.recvInto(fd, addr buf[0], buf.len)
    if not await withTimeout(n, ReplyTimeoutMs):
      n.callback = proc () = discard
      break
    let got = n.read()
    if got <= 0:
      break
    if fed:
      decoder.feed(buf[0 ..< got])
    else:
      result.reply.add buf[0 ..< got]
  sock.close()

proc statusLine(reply: string): string =
  let nl = reply.find("\r\n")
  if nl >= 0: reply[0 ..< nl] else: reply

proc flipped(token: string): string =
  result = token
  result[^1] = (if result[^1] == '0': '1' else: '0')

proc framesAfterHeader(reply: string): string =
  let head = reply.find("\r\n\r\n")
  if head < 0: "" else: reply[head + 4 .. ^1]

suite "tui-term bridge: the launch token":

  test "test_tui_term_bridge_upgrade_without_launch_token_is_refused":
    when defined(windows):
      skip()
    else:
      let bridge = startBridge()
      let port = bridge.boundPort()
      for protocols in ["", BridgeSubprotocol,
                        launchTokenProtocolHeader(flipped(
                          bridge.launchToken()))]:
        checkpoint("offered: " & protocols)
        let reply = upgrade(port, protocols)
        check statusLine(reply) == "HTTP/1.1 401 Unauthorized"
        check "Sec-WebSocket-Accept" notin reply
        # Nothing after the header but the refusal's own body: no frame.
        check framesAfterHeader(reply) in ["", "unauthorized"]
        check bridge.launchToken() notin reply
      bridge.close()

  test "test_tui_term_bridge_upgrade_with_launch_token_is_accepted":
    when defined(windows):
      skip()
    else:
      let bridge = startBridge()
      let port = bridge.boundPort()
      let r = waitFor firstPacket(port, launchTokenProtocolHeader(
        bridge.launchToken()))
      check statusLine(r.reply) == "HTTP/1.1 101 Switching Protocols"
      check "Sec-WebSocket-Protocol: " & BridgeSubprotocol in r.reply
      check bridge.launchToken() notin r.reply
      # The connection hook ran: the element-tree manifest is the first
      # packet on the wire.
      check r.kind == PacketTypeMeta
      check isElementTreeBody(r.payload)
      bridge.close()

  test "test_tui_term_bridge_origin_check_applies":
    when defined(windows):
      skip()
    else:
      let editor = "http://127.0.0.1:8091"
      let bridge = startBridge(allowedOrigins = @[editor])
      let port = bridge.boundPort()
      let token = launchTokenProtocolHeader(bridge.launchToken())
      check statusLine(upgrade(port, token, "http://evil.example")) ==
        "HTTP/1.1 403 Forbidden"
      check statusLine(upgrade(port, token, "http://127.0.0.1:8092")) ==
        "HTTP/1.1 403 Forbidden"
      check statusLine(upgrade(port, token, editor)) ==
        "HTTP/1.1 101 Switching Protocols"
      check statusLine(upgrade(port, token,
                               "http://127.0.0.1:" & $int(port))) ==
        "HTTP/1.1 101 Switching Protocols"
      # The allowed origin does not stand in for the token.
      check statusLine(upgrade(port, "", editor)) ==
        "HTTP/1.1 401 Unauthorized"
      bridge.close()

  test "test_tui_term_bridge_tokens_are_per_bridge":
    when defined(windows):
      skip()
    else:
      let a = startBridge()
      let b = startBridge()
      check a.launchToken().len == 2 * LaunchTokenBytes
      check a.launchToken() != b.launchToken()
      check statusLine(upgrade(b.boundPort(), launchTokenProtocolHeader(
        a.launchToken()))) == "HTTP/1.1 401 Unauthorized"
      a.close()
      b.close()
