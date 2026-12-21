# Test fixtures

| file | where it comes from |
|---|---|
| `handshake.bin` | **recorded** from a real Xtigervnc in the workers VM (64x32, `-SecurityTypes None -localhost=1`, `-desktop xvnc`): greeting, `None`, SecurityResult, ServerInit. Byte for byte what the hand-made one was. |
| `expected-replies.bin` | the client's own replies (version, `None`, ClientInit, SetPixelFormat, SetEncodings, the first FramebufferUpdateRequest); the real Xvnc above answered them with `update-raw-real-black.bin`. Since Phase 3.4 SetEncodings is five encodings in order: **ZRLE 16, CopyRect 1, Raw 0, Cursor -239, DesktopSize -223**. |
| `update-raw-real-black.bin` | **recorded**: that Xvnc's first full Raw update of its blank (black) root. |
| `TEMPORARY-update-raw.bin` | hand-made: a Raw update with a known gradient, so pixel positions are checkable. |
| `TEMPORARY-update-copyrect.bin` | hand-made: a CopyRect plus a Raw rect. |
| `TEMPORARY-cut-text.bin` | hand-made: a `ServerCutText` (`hello`). |

The hand-made ones stay until there is a way to draw known content and trigger a CopyRect and a
cut-text in the workers VM (no xdotool/xsetroot there today). The 2026-11-08 version bug (the client
never answered ProtocolVersion) got past the hand-made replies; `expected-replies.bin` now starts
with the version answer, and the real Xvnc's update proves it was accepted.

## ZRLE, the cursor and `DesktopSize` have no fixture files, on purpose

`Tests/BotsunVNCTests/ZRLETests.swift` builds its streams in Swift instead of checking them in, so a
failure names a subencoding ("a ZRLE palette index of 3 in a 3-colour palette") rather than a diff of
a binary blob. Two ways of getting a zlib stream are used there, and the difference is the point:

* `ZRLE.zlib` deflates one rect with Apple's `Compression` and wraps it as zlib (2-byte header,
  Adler-32 trailer) — a real dynamic-Huffman DEFLATE block, which is what the wire carries. It
  finishes the stream, so it is for the last ZRLE rect of a connection.
* `ZRLE.stream` writes **stored** (uncompressed) DEFLATE blocks, one per rect. `Compression` exposes
  no `Z_SYNC_FLUSH`, and stored blocks are the only way to get an exact flush point per rect from
  this side — which is what "two rects, one zlib stream" needs: only the first chunk carries zlib's
  header and only the last carries the trailer, exactly as a server sends it (RFC 6143 §7.7.6 does
  not reset the stream between rects).

### Generating one with `python3` instead

Fine for a one-off; this is a 4x4 solid red tile as a single ZRLE rect:

```sh
python3 - <<'EOF'
import struct, zlib
tile = bytes([1]) + bytes([0x00, 0x00, 0xFF])        # subencoding 1 (solid), one CPIXEL (B, G, R)
co = zlib.compressobj(9)
stream = co.compress(tile) + co.flush(zlib.Z_SYNC_FLUSH)  # one stream, flushed at the rect's end
rect = struct.pack(">HHHHi", 0, 0, 4, 4, 16) + struct.pack(">I", len(stream)) + stream
open("update-zrle-solid.bin", "wb").write(struct.pack(">BBH", 0, 0, 1) + rect)
EOF
```

`Z_SYNC_FLUSH` finishes the rect without finishing the stream: no Adler-32, and the deflate stream
can go on in the next rect (which is why the *first* rect's zlib data starts with `78 9c` and every
later one does not). `ZRLETests.testASyncFlushedZlibStreamDecodes` is those exact bytes.

### Recording a real ZRLE update from Xvnc

The coordinator's live verify does this against the workers VM; if you are recording a fixture,
`Tests/BotsunVNCTests/Fixtures/` wants the raw bytes and nothing else:

1. In the worker VM start Xvnc with the same shape the app sees:
   `Xvnc :N -SecurityTypes None -localhost=1 -depth 24 -geometry 1440x900 -desktop xvnc`.
2. Ask for ZRLE only. Take `expected-replies.bin`'s six messages but write a `SetEncodings` with a
   single encoding, 16 — or, simpler, run the real client (`swift run` a scratch target, or the app
   against a tunnel) with only `.zrle` in `RFB.encodings` and tee the socket.
3. The recorder is a socket, not a screenshot: `socat`/`nc` a Unix socket to `127.0.0.1:590N`
   (`-localhost=1` means no TCP from outside the VM) and save both directions as one file, then cut
   the server's side out from the first `FramebufferUpdate` (message type 0) to the end.
4. Save it as `update-zrle-real.bin` and add a replay test that asserts a handful of pixels — the
   point of a recorded fixture is that the decoder meets bytes it did not write.
5. A second update continues the *same* zlib stream, so record two back-to-back updates in one
   connection if you want a fixture that proves the stream is not reset.

## Real ZRLE vs Raw (`real-xterm-raw.bin`, `real-xterm-zrle.bin`)

Recorded from a real Xtigervnc in the workers VM (200x120, `-depth 24 -SecurityTypes None`, an xterm with
yellow text on #204060) by a Python client that sent the client's own SetPixelFormat, then SetEncodings `[0]`
(Raw) in one session and `[16]` (ZRLE) in another, and a full FramebufferUpdateRequest; each file is the
server's first FramebufferUpdate message. `ZRLETests.testARealXvncZRLEUpdatePaintsTheSamePixelsAsItsRawOne`
requires the two to decode to identical pixels (96,064 bytes against 3,787). It caught a palette-RLE decoder
written from a misreading of the spec that the hand-built tests shared.
