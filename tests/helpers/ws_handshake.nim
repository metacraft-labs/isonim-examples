## tests/helpers/ws_handshake.nim — the WebSocket opening handshake of the
## launcher tests' hand-rolled client.
##
## A launcher's bridge writes the `101 Switching Protocols` response and,
## straight after it, its first packets (the `hello` M packet, then the
## first element-tree manifest). On loopback, and nearly always on a
## loaded host, those bytes reach the client in the same read as the end
## of the response. A handshake that reads in large chunks until it has
## seen `\r\n\r\n` and then drops the buffer loses them: the `hello` or the
## manifest goes missing, or the client's frame decoder starts in the
## middle of a frame and reads payload bytes as a frame header.
##
## `handshake` therefore reads the response one byte at a time and stops
## right after the header terminator, so every byte of the frame stream
## stays in the socket for the caller's frame decoder. The response is a
## few hundred bytes, read once per connection.
##
## The opening handshake is RFC 6455 §4.1 (the client's request) and
## §4.2.2 (the server's response):
## https://www.rfc-editor.org/rfc/rfc6455#section-4

import std/[asyncdispatch, asyncnet, base64, nativesockets, strutils]

const HeaderTerminator = "\r\n\r\n"

const RecvChunkBytes* = 1 shl 20
  ## Read size for the frame stream after the handshake. Each launcher
  ## opens with a raw RGBA frame of about 1.9 MB (800x600x4). Read in
  ## 16 KiB pieces, that frame regularly arrived 6-15 s late on an
  ## otherwise idle host: the test socket kept a 24 KiB receive window
  ## and got one 16 KiB read about every 200 ms, consistent with the
  ## receiver deferring each window update to its delayed-ACK timer
  ## because a 16 KiB read frees too little of the window to warrant an
  ## immediate one. Draining the queue with large reads avoids it.
  ## Measured with the Freya launcher test: 9 of 15 runs failed with
  ## 16 KiB reads, 0 of 15 with 1 MiB reads.

proc handshake*(s: AsyncSocket; host: string; port: int;
                protocols = "") {.async.} =
  ## Send the upgrade request on the connected socket `s` and read the
  ## server's response header, up to and including its terminator and not
  ## one byte further; fails unless the response is `101`. `protocols`,
  ## when given, is sent as `Sec-WebSocket-Protocol`: the tui-term
  ## launcher requires its launch token there
  ## (`launchTokenProtocolHeader(token)` from `isonim_tui_serve`).
  let key = encode("0123456789abcdef0123")
  var req = "GET / HTTP/1.1\r\n" &
            "Host: " & host & ":" & $port & "\r\n" &
            "Upgrade: websocket\r\n" &
            "Connection: Upgrade\r\n" &
            "Sec-WebSocket-Key: " & key & "\r\n" &
            "Sec-WebSocket-Version: 13\r\n"
  if protocols.len > 0:
    req.add "Sec-WebSocket-Protocol: " & protocols & "\r\n"
  req.add "\r\n"
  await s.send(req)
  let fd = AsyncFD(getFd(s))
  var resp = ""
  var b = newString(1)
  while not resp.endsWith(HeaderTerminator):
    let n = await asyncdispatch.recvInto(fd, addr b[0], 1)
    if n <= 0: break  # the server closed before the header ended
    resp.add b[0]
  doAssert resp.startsWith("HTTP/1.1 101") and
    resp.endsWith(HeaderTerminator), "handshake failed: " & resp
