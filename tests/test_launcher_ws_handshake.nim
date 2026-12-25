## test_launcher_ws_handshake — the launcher tests' WebSocket handshake
## (`helpers/ws_handshake`) must leave in the socket every byte that
## follows the `101 Switching Protocols` response.
##
## A launcher's bridge writes its `hello` and its first element-tree
## manifest right after the `101` response, so they regularly share a
## read with the end of the response. A handshake that dropped the rest of
## its read buffer lost the first manifest (the launcher tests then saw no
## manifest before the first frame), or cut a frame in half so that the
## frame decoder parsed payload bytes as a frame header.
##
## WHY A SCRIPTED SERVER INSTEAD OF A LAUNCHER. Whether a launcher's first
## packets share a read with the response depends on scheduling, which is
## why the defect showed only now and then, on a loaded host. This test
## needs the byte layout that triggers it on every run, so a minimal
## server sends the response and the frames in one `send` (and, in the
## second case, cuts a frame across two sends). It replaces only the
## server's timing: the handshake under test is the one every launcher
## test uses, and the frames are built with the bridge's own
## `encodeWsBinaryFrame` and `encodeMeta`.

import std/[asyncdispatch, asyncnet, nativesockets, net, strutils, unittest]

import isonim_render_serve

import ./helpers/ws_handshake

const SwitchingProtocols = "HTTP/1.1 101 Switching Protocols\r\n" &
                           "Upgrade: websocket\r\n" &
                           "Connection: Upgrade\r\n" &
                           "Sec-WebSocket-Accept: unchecked-by-the-client\r\n" &
                           "\r\n"

proc metaFrame(json: string): string =
  ## One server-to-client binary WebSocket frame carrying an M packet.
  encodeWsBinaryFrame(bytesToString(encodeMeta(MetaPacket(json: json))))

proc serveScripted(listener: AsyncSocket;
                   writes: seq[string]) {.async.} =
  ## Accept one connection, read the upgrade request, then perform
  ## `writes` as separate `send` calls, and close the connection.
  let client = await listener.accept()
  # `recvLine` returns "\r\n" for the empty line that ends the request
  # header, and "" when the peer closed.
  while true:
    let line = await client.recvLine()
    if line.len == 0 or line == "\r\n": break
  for i, w in writes:
    # A turn of the dispatcher between writes, so they are not merged on
    # the sending side.
    if i > 0: await sleepAsync(20)
    await client.send(w)
  client.close()

proc readPackets(writes: seq[string]): Future[seq[string]] {.async.} =
  ## Start the scripted server, connect and hand-shake, then decode M
  ## packets from the socket until the server closes; their JSON, in
  ## order.
  let listener = newAsyncSocket()
  listener.setSockOpt(OptReuseAddr, true)
  listener.bindAddr(Port(0), "127.0.0.1")
  listener.listen()
  let port = int(listener.getLocalAddr()[1])
  let serverFut = serveScripted(listener, writes)
  let sock = newAsyncSocket()
  await sock.connect("127.0.0.1", Port(port))
  await handshake(sock, "127.0.0.1", port)
  # The launcher tests' read loop: feed what the socket gives to one
  # decoder, pop whole messages.
  var dec = initWsFrameDecoder()
  let fd = AsyncFD(getFd(sock))
  var buf = newString(16384)
  result = @[]
  block reading:
    while true:
      var msg = dec.popMessage()
      while not msg.complete:
        let n = await asyncdispatch.recvInto(fd, addr buf[0], buf.len)
        if n <= 0: break reading  # the server closed the connection
        dec.feed(buf[0 ..< n])
        msg = dec.popMessage()
      let raw = stringToBytes(msg.payload)
      check peekPacketKind(raw) == pkMeta
      result.add decodeMeta(raw).json
  sock.close()
  await serverFut
  listener.close()

suite "launcher tests' WebSocket handshake":

  test "response and two whole frames in one write: both frames decoded":
    when defined(windows):
      skip()
    else:
      let hello = """{"type":"hello"}"""
      let manifest = """{"type":"element-tree"}"""
      let packets = waitFor readPackets(@[
        SwitchingProtocols & metaFrame(hello) & metaFrame(manifest)])
      check packets == @[hello, manifest]

  test "the first write ends inside a frame: the frame arrives intact":
    when defined(windows):
      skip()
    else:
      let hello = """{"type":"hello"}"""
      # Long enough that the cut below lands in the payload.
      let manifest = """{"type":"element-tree","pad":"""" &
        repeat('x', 300) & "\"}"
      let manifestFrame = metaFrame(manifest)
      let cut = manifestFrame.len div 2
      let packets = waitFor readPackets(@[
        SwitchingProtocols & metaFrame(hello) & manifestFrame[0 ..< cut],
        manifestFrame[cut .. ^1]])
      check packets == @[hello, manifest]
