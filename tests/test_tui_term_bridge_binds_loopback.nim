## test_tui_term_bridge_binds_loopback — the tui-term launcher's in-process
## bridge listens on loopback only.
##
## The launcher prints `listening on http://127.0.0.1:<port>`; this checks
## that the socket really is bound there and not on every interface. The
## verdict is read back from the listening socket (`boundAddress`, i.e.
## `getsockname`), not from a constant, so a bind that ignores the intended
## address is caught. A positive control shows the port probe sees the port
## the bridge holds, and a real HTTP request over loopback is answered.
##
## Real stack, no mocks: the production bridge object and real sockets. The
## bridge's display/manifest/story closures are never called, because no
## WebSocket connection is made.

import std/[asyncdispatch, asyncnet, net, strutils, unittest]

import editor/backends/tui_term_bridge

proc portIsFree(port: Port; address: string): bool =
  ## Whether a fresh socket can bind `address:port`. No SO_REUSEADDR, so a
  ## listener on the port makes it fail.
  let s = newSocket()
  try:
    s.bindAddr(port, address)
    result = true
  except OSError:
    result = false
  finally:
    s.close()

proc runAcceptLoop(server: TerminalBridgeServer) {.async.} =
  ## The accept loop, with the failure `close` causes swallowed.
  try:
    await server.acceptLoop()
  except CatchableError:
    discard

proc httpGet(port: Port): Future[string] {.async.} =
  ## GET / over loopback with `Connection: close`; the whole reply.
  let sock = newAsyncSocket()
  await sock.connect("127.0.0.1", port)
  await sock.send("GET / HTTP/1.1\r\nHost: 127.0.0.1\r\n" &
                  "Connection: close\r\n\r\n")
  var resp = ""
  while true:
    let chunk = sock.recv(4096)
    if not await withTimeout(chunk, 10_000):
      break
    let data = chunk.read()
    if data.len == 0:
      break
    resp.add(data)
  sock.close()
  result = resp

suite "tui-term bridge: loopback bind":

  test "test_tui_term_bridge_binds_loopback":
    when defined(windows):
      skip()
    else:
      let server = newTerminalBridgeServer(TerminalBridgeConfig(
        port: Port(0), frameIntervalMs: 50))
      server.listen()
      check server.boundAddress() == "127.0.0.1"
      let port = server.boundPort()
      check int(port) != 0
      # Positive control: the probe sees a port the bridge holds.
      check not portIsFree(port, "127.0.0.1")
      asyncCheck runAcceptLoop(server)
      let reply = waitFor httpGet(port)
      check reply.startsWith("HTTP/1.1 200")
      check "WS-only bridge" in reply
      server.close()
