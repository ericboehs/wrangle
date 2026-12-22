// Vendored from botsun ios/Packages/BotsunVNC @ 316b457e; local changes are marked "wrangle:".
// wrangle: vendored into the VNCCore test target.
import Compression
import Foundation
import XCTest

@testable import VNCCore

/// ZRLE (encoding 16), the cursor and `DesktopSize` (docs/plans/sandbox-workers.md Part 3 Phase 3.4).
///
/// The streams are hand-built by the helper below, not recorded: a tile's bytes are the spec's
/// (§7.7.6) and nothing else, so a failing assertion names a subencoding rather than a diff. Two
/// ways of getting a zlib stream are used, and the difference matters:
///
/// * `ZRLE.zlib` deflates one rect with Apple's `Compression` — the real thing, a dynamic-Huffman
///   DEFLATE block — and wraps it as zlib (2-byte header, Adler-32 trailer), which is what the wire
///   carries. It finishes the stream, so it is for a rect that is the last one.
/// * `ZRLE.stream` writes *stored* (uncompressed) DEFLATE blocks, one per rect. Stored blocks are
///   the only way to get an exact flush point per rect from this side: `Compression` exposes no
///   `Z_SYNC_FLUSH`, and the flush point is the whole point of "two rects, one stream" — only the
///   first chunk carries zlib's header and only the last carries the trailer.
final class ZRLETests: XCTestCase {
    // MARK: - a screen

    /// A ServerInit for any size, so a test can have tiles past the first one (the recorded
    /// `handshake.bin` is 64×32, which is a single tile and cannot show a ragged edge).
    func handshake(width: Int, height: Int) -> Data {
        var data = Data("RFB 003.008\n".utf8) + Data([1, 1, 0, 0, 0, 0])
        data.appendBigEndian(UInt16(width))
        data.appendBigEndian(UInt16(height))
        data.append(Data(repeating: 0, count: 16)) // the server's pixel format
        data.appendBigEndian(UInt32(4))
        data.append(Data("test".utf8))
        return data
    }

    func connected(width: Int = 64, height: Int = 32) async throws -> (RFBClient, ReplayTransport) {
        let transport = ReplayTransport()
        let client = RFBClient(transport: transport)
        transport.push(handshake(width: width, height: height))
        _ = try await client.connect()
        return (client, transport)
    }

    /// One `FramebufferUpdate` message with any rects in it.
    func update(_ rects: [(x: Int, y: Int, width: Int, height: Int, encoding: Int32, payload: Data)]) -> Data {
        var data = Data([0, 0])
        data.appendBigEndian(UInt16(rects.count))
        for rect in rects {
            data.appendBigEndian(UInt16(rect.x))
            data.appendBigEndian(UInt16(rect.y))
            data.appendBigEndian(UInt16(rect.width))
            data.appendBigEndian(UInt16(rect.height))
            data.appendBigEndian(UInt32(bitPattern: rect.encoding))
            data.append(rect.payload)
        }
        return data
    }

    /// A ZRLE rect: the header, then the 4-byte length of its zlib data and that data.
    func zrle(x: Int, y: Int, width: Int, height: Int, data: Data) -> (
        x: Int, y: Int, width: Int, height: Int, encoding: Int32, payload: Data
    ) {
        var payload = Data()
        payload.appendBigEndian(UInt32(data.count))
        payload.append(data)
        return (x, y, width, height, 16, payload)
    }

    func colour(_ r: UInt32, _ g: UInt32, _ b: UInt32) -> UInt32 {
        0xFF00_0000 | r << 16 | g << 8 | b
    }

    /// A refusal that happens without another byte from the transport: the display goes away right
    /// after the update, so a client that tries to read past it fails with `.closed` and the
    /// assertion can say it refused the data itself, not the socket.
    func refusal(_ data: Data) async throws -> RFBError? {
        let (client, transport) = try await connected()
        transport.push(data)
        transport.close()
        let error = await assertThrowsAsync { try await client.readMessage() }
        return error as? RFBError
    }

    // MARK: - the helper

    enum ZRLE {
        /// A CPIXEL: 3 bytes for a 32 bpp, depth-24, true-colour, little-endian format — B, G, R.
        static func cpixel(_ colour: UInt32) -> [UInt8] {
            [UInt8(colour & 0xFF), UInt8((colour >> 8) & 0xFF), UInt8((colour >> 16) & 0xFF)]
        }

        /// Subencoding 0: one CPIXEL a pixel, row-major.
        static func raw(_ pixels: [UInt32]) -> [UInt8] {
            [0] + pixels.flatMap(cpixel)
        }

        /// Subencoding 1: one CPIXEL for the whole tile.
        static func solid(_ colour: UInt32) -> [UInt8] {
            [1] + cpixel(colour)
        }

        /// Subencoding 2…16: the palette, then `bits` an index (1 for 2, 2 for 3–4, 4 for 5–16),
        /// packed MSB first with every row padded to a byte.
        static func packedPalette(_ palette: [UInt32], width: Int, height: Int, indices: [UInt8]) -> [UInt8] {
            precondition(indices.count == width * height, "one index a pixel")
            let bits = palette.count <= 2 ? 1 : palette.count <= 4 ? 2 : 4
            let perRow = (width * bits + 7) / 8
            var bytes = [UInt8(palette.count)] + palette.flatMap(cpixel)
            for row in 0..<height {
                var packed = [UInt8](repeating: 0, count: perRow)
                for column in 0..<width {
                    let bit = column * bits
                    packed[bit / 8] |= indices[row * width + column] << (8 - bits - bit % 8)
                }
                bytes += packed
            }
            return bytes
        }

        /// Subencoding 128: (CPIXEL, run length) pairs, the length as 1 plus bytes of 255 that
        /// continue and a final byte under 255.
        static func plainRLE(_ runs: [(colour: UInt32, length: Int)]) -> [UInt8] {
            var bytes: [UInt8] = [128]
            for run in runs {
                bytes += cpixel(run.colour)
                var remaining = run.length - 1
                while remaining >= 255 {
                    bytes.append(255)
                    remaining -= 255
                }
                bytes.append(UInt8(remaining))
            }
            return bytes
        }

        /// Subencoding 130…255 (RFC 6143 7.7.6): the palette, then per run its index, alone for a
        /// single pixel, or with the top bit set and a plain-RLE run length (1 + bytes, 255 going on).
        static func paletteRLE(_ palette: [UInt32], runs: [(index: UInt8, length: Int)]) -> [UInt8] {
            var bytes = [UInt8(128 + palette.count)] + palette.flatMap(cpixel)
            for run in runs {
                precondition(Int(run.index) < palette.count, "a palette index the palette has not got")
                if run.length == 1 {
                    bytes.append(run.index)
                    continue
                }
                bytes.append(run.index | 0x80)
                var remaining = run.length - 1
                while remaining >= 255 {
                    bytes.append(255)
                    remaining -= 255
                }
                bytes.append(UInt8(remaining))
            }
            return bytes
        }

        /// One zlib stream for all the rects, as chunks: header on the first, Adler-32 on the last,
        /// and each rect starting at a DEFLATE block boundary (which is what a server's flush gives).
        static func stream(_ rects: [[UInt8]]) -> [Data] {
            var chunks: [Data] = []
            let everything = rects.flatMap { $0 }
            for (index, rect) in rects.enumerated() {
                var chunk = Data()
                if index == 0 { chunk += Data([0x78, 0x9C]) } // zlib: CMF, FLG
                var offset = 0
                repeat {
                    // A stored block holds 65535 bytes at most.
                    let count = min(65_535, rect.count - offset)
                    let final = index == rects.count - 1 && offset + count >= rect.count
                    chunk.append(final ? 1 : 0) // BFINAL, BTYPE 00 (stored)
                    chunk.append(UInt8(count & 0xFF))
                    chunk.append(UInt8((count >> 8) & 0xFF))
                    let complement = ~UInt16(count)
                    chunk.append(UInt8(complement & 0xFF))
                    chunk.append(UInt8((complement >> 8) & 0xFF))
                    chunk.append(contentsOf: rect[offset..<(offset + count)])
                    offset += count
                } while offset < rect.count
                if index == rects.count - 1 { chunk.append(contentsOf: adler32(everything)) }
                chunks.append(chunk)
            }
            return chunks
        }

        /// One rect's tile bytes through Apple's `Compression`, wrapped as zlib. The stream is
        /// finished, so this is the last (or only) ZRLE rect of a connection.
        static func zlib(_ tileBytes: [UInt8]) -> Data {
            Data([0x78, 0x9C]) + rawDeflate(Data(tileBytes)) + Data(adler32(tileBytes))
        }

        static func rawDeflate(_ data: Data) -> Data {
            let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
            defer {
                compression_stream_destroy(stream)
                stream.deallocate()
            }
            guard compression_stream_init(stream, COMPRESSION_STREAM_ENCODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK
            else { return Data() }
            var out = Data()
            var buffer = [UInt8](repeating: 0, count: 1 << 16)
            data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                let base = raw.bindMemory(to: UInt8.self).baseAddress
                var offset = 0
                while true {
                    var status = COMPRESSION_STATUS_OK
                    var consumed = 0
                    var produced = 0
                    buffer.withUnsafeMutableBufferPointer { (dst: inout UnsafeMutableBufferPointer<UInt8>) in
                        stream.pointee.dst_ptr = dst.baseAddress!
                        stream.pointee.dst_size = dst.count
                        let left = max(0, raw.count - offset)
                        stream.pointee.src_ptr = left > 0 ? base! + offset : UnsafePointer(dst.baseAddress!)
                        stream.pointee.src_size = left
                        status = compression_stream_process(stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                        consumed = left - stream.pointee.src_size
                        produced = dst.count - stream.pointee.dst_size
                    }
                    offset += consumed
                    if produced > 0 { out.append(contentsOf: buffer[0..<produced]) }
                    if status != COMPRESSION_STATUS_OK || (consumed == 0 && produced == 0) { break }
                }
            }
            return out
        }

        static func adler32(_ bytes: [UInt8]) -> [UInt8] {
            var a: UInt32 = 1
            var b: UInt32 = 0
            for byte in bytes {
                a = (a + UInt32(byte)) % 65_521
                b = (b + a) % 65_521
            }
            let value = (b << 16) | a
            return [
                UInt8(value >> 24), UInt8((value >> 16) & 0xFF),
                UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)
            ]
        }
    }

    // MARK: - every subencoding

    /// One update, seven ZRLE rects, every subencoding the spec has, all of them on one zlib stream.
    func testCombinedDesktopZRLEPaintsTheLastPixel() async throws {
        let transport = ReplayTransport()
        let client = RFBClient(transport: transport, limits: .macVM, availableMemory: nil)
        transport.push(handshake(width: 9168, height: 4269))
        _ = try await client.connect()
        let corner = colour(1, 2, 3)
        var tiles = Array(repeating: ZRLE.solid(colour(4, 5, 6)), count: 144 * 67)
        tiles[tiles.count - 1] = ZRLE.solid(corner)
        let data = ZRLE.zlib(tiles.flatMap { $0 })
        transport.push(update([zrle(x: 0, y: 0, width: 9168, height: 4269, data: data)]))
        _ = try await client.readMessage()
        client.withFramebuffer { screen in
            XCTAssertEqual(screen.pixel(x: 9167, y: 4268), corner)
        }
    }

    func testLargeRawTilesKeepInflatedOutputBounded() throws {
        let stream = try XCTUnwrap(ZRLEStream())
        let rect = Framebuffer.Rect(x: 0, y: 0, width: 1024, height: 512)
        let bytes = [UInt8](repeating: 0, count: 128 * (1 + 64 * 64 * 3))
        _ = try stream.decode(rect: rect, data: ZRLE.zlib(bytes))
        XCTAssertGreaterThan(stream.peakOutputCount, 0)
        XCTAssertLessThanOrEqual(stream.peakOutputCount, (1 << 20) + (1 << 16))
    }

    func testResizeReleasesOldStorageBeforeAllocation() {
        var screen = Framebuffer(width: 1024, height: 512)
        var priorCapacity: Int?
        screen.resize(width: 512, height: 256) { priorCapacity = $0 }
        XCTAssertEqual(priorCapacity, 0)
        XCTAssertEqual(screen.pixels.count, 512 * 256)
    }

    func testMegabytePastSolidTilesIsRefused() throws {
        let stream = try XCTUnwrap(ZRLEStream())
        let rect = Framebuffer.Rect(x: 0, y: 0, width: 1024, height: 512)
        let tiles = Array(repeating: ZRLE.solid(0), count: 128).flatMap { $0 }
        let data = ZRLE.zlib(tiles + [UInt8](repeating: 0, count: 1 << 20))
        XCTAssertThrowsError(try stream.decode(rect: rect, data: data)) { error in
            guard case RFBError.protocolError(let reason) = error else { return XCTFail("\(error)") }
            XCTAssertTrue(reason.contains("unused"), reason)
        }
        XCTAssertLessThanOrEqual(stream.peakOutputCount, 2 << 16)
    }

    func testUnusedBytesDoNotBecomeTheNextRect() throws {
        let stream = try XCTUnwrap(ZRLEStream())
        let rect = Framebuffer.Rect(x: 0, y: 0, width: 64, height: 64)
        let first = colour(1, 2, 3), second = colour(4, 5, 6)
        let chunks = ZRLE.stream([ZRLE.solid(first) + ZRLE.solid(first), ZRLE.solid(second)])
        _ = try stream.decode(rect: rect, data: chunks[0])
        XCTAssertEqual(try stream.decode(rect: rect, data: chunks[1]).last, second)
    }

    func testPlainRLEBoundsInflationAtFourBytesPerPixelPlusTileHeaders() {
        XCTAssertEqual(ZRLEStream.maxDecompressed(width: 65, height: 65), 4 * 65 * 65 + 4 * (1 + 3 * 127))
    }

    func testA2048x1RectOfFullPaletteRLETilesDecodes() throws {
        let stream = try XCTUnwrap(ZRLEStream())
        let rect = Framebuffer.Rect(x: 0, y: 0, width: 2048, height: 1)
        // Spelled out: an older compiler gives up on the same thing as one closure.
        let palette = (UInt32(0)..<127).map { (i: UInt32) in colour(i, 254 - i, (i * 2) % 256) }
        var tiles: [[UInt8]] = []
        for tile in 0..<32 {
            let runs = (0..<64).map { (index: UInt8((tile + $0) % 127), length: 1) }
            tiles.append(ZRLE.paletteRLE(palette, runs: runs))
        }
        let pixels = try stream.decode(rect: rect, data: ZRLE.zlib(tiles.flatMap { $0 }))
        XCTAssertEqual(pixels.count, 2048)
        XCTAssertEqual(pixels.last, palette[(31 + 63) % 127])
    }

    func testA2048x1RectPastTheNewCapIsRefused() throws {
        let stream = try XCTUnwrap(ZRLEStream())
        let rect = Framebuffer.Rect(x: 0, y: 0, width: 2048, height: 1)
        let palette = (0..<127).map { colour(UInt32($0), UInt32($0), UInt32($0)) }
        let runs = (0..<64).map { (index: UInt8($0 % 127), length: 1) }
        let tile = ZRLE.paletteRLE(palette, runs: runs)
        let data = ZRLE.zlib(Array(repeating: tile, count: 46).flatMap { $0 })
        XCTAssertThrowsError(try stream.decode(rect: rect, data: data)) { error in
            guard case RFBError.protocolError(let reason) = error else { return XCTFail("\(error)") }
            XCTAssertTrue(reason.contains("decompresses past"), reason)
        }
    }

    func testEverySubencodingPaintsItsPixels() async throws {
        let (client, transport) = try await connected()
        let red = colour(255, 0, 0), green = colour(0, 255, 0), blue = colour(0, 0, 255)

        // (0,0) 16×16 solid.
        let solid = ZRLE.solid(red)
        // (16,0) 16×16 raw: pixel (x,y) is its own colour.
        var rawPixels: [UInt32] = []
        for y in 0..<16 { for x in 0..<16 { rawPixels.append(colour(UInt32(x * 16), UInt32(y * 16), 7)) } }
        let raw = ZRLE.raw(rawPixels)
        // (32,0) 16×16, a two-colour packed palette (1 bit an index).
        let twoColour = ZRLE.packedPalette(
            [red, blue], width: 16, height: 16,
            indices: (0..<256).map { UInt8($0 % 2) })
        // (48,0) 16×16, a four-colour packed palette (2 bits an index).
        let fourColour = ZRLE.packedPalette(
            [red, green, blue, colour(9, 9, 9)], width: 16, height: 16,
            indices: (0..<256).map { UInt8($0 % 4) })
        // (0,16) 16×16, a sixteen-colour packed palette (4 bits an index).
        let sixteenColour = ZRLE.packedPalette(
            (0..<16).map { colour(UInt32($0) * 16, 0, 0) }, width: 16, height: 16,
            indices: (0..<256).map { UInt8($0 % 16) })
        // (16,16) 16×16 plain RLE: a run of 200 reds (two length bytes), then 56 greens.
        let plain = ZRLE.plainRLE([(red, 200), (green, 56)])
        // (32,16) 32×16 palette RLE: alternating indices with runs past 255.
        let paletteRLE = ZRLE.paletteRLE(
            [red, green, blue],
            runs: [(0, 100), (1, 300), (2, 112)])

        let chunks = ZRLE.stream([solid, raw, twoColour, fourColour, sixteenColour, plain, paletteRLE])
        XCTAssertEqual(chunks.count, 7)

        transport.push(
            update([
                zrle(x: 0, y: 0, width: 16, height: 16, data: chunks[0]),
                zrle(x: 16, y: 0, width: 16, height: 16, data: chunks[1]),
                zrle(x: 32, y: 0, width: 16, height: 16, data: chunks[2]),
                zrle(x: 48, y: 0, width: 16, height: 16, data: chunks[3]),
                zrle(x: 0, y: 16, width: 16, height: 16, data: chunks[4]),
                zrle(x: 16, y: 16, width: 16, height: 16, data: chunks[5]),
                zrle(x: 32, y: 16, width: 32, height: 16, data: chunks[6])
            ]))
        let message = try await client.readMessage()
        guard case let .framebufferUpdate(rects) = message else {
            return XCTFail("expected a framebuffer update, got \(message)")
        }
        XCTAssertEqual(rects.count, 7)
        XCTAssertEqual(rects[1], Framebuffer.Rect(x: 16, y: 0, width: 16, height: 16))

        client.withFramebuffer { screen in
            // Solid.
            XCTAssertEqual(screen.pixel(x: 0, y: 0), red)
            XCTAssertEqual(screen.pixel(x: 15, y: 15), red)
            // Raw: the pixel's own colour, so the bottom-right corner proves the row stride.
            XCTAssertEqual(screen.pixel(x: 16, y: 0), colour(0, 0, 7))
            XCTAssertEqual(screen.pixel(x: 31, y: 15), colour(15 * 16, 15 * 16, 7))
            // Two-colour packed palette: even columns red, odd columns blue.
            XCTAssertEqual(screen.pixel(x: 32, y: 3), red)
            XCTAssertEqual(screen.pixel(x: 33, y: 3), blue)
            XCTAssertEqual(screen.pixel(x: 46, y: 15), red)
            // Four-colour packed palette (2 bits): index is x % 4.
            XCTAssertEqual(screen.pixel(x: 48, y: 1), red)
            XCTAssertEqual(screen.pixel(x: 49, y: 1), green)
            XCTAssertEqual(screen.pixel(x: 50, y: 1), blue)
            XCTAssertEqual(screen.pixel(x: 51, y: 1), colour(9, 9, 9))
            // Sixteen-colour packed palette (4 bits): the index is the red channel / 16.
            XCTAssertEqual(screen.pixel(x: 0, y: 16), colour(0, 0, 0))
            XCTAssertEqual(screen.pixel(x: 5, y: 16), colour(5 * 16, 0, 0))
            XCTAssertEqual(screen.pixel(x: 15, y: 31), colour(15 * 16, 0, 0))
            // Plain RLE: 200 reds then 56 greens over 16×16 = 256 pixels.
            XCTAssertEqual(screen.pixel(x: 16, y: 16), red)
            XCTAssertEqual(screen.pixel(x: 16 + 199 % 16, y: 16 + 199 / 16), red)
            XCTAssertEqual(screen.pixel(x: 16 + 200 % 16, y: 16 + 200 / 16), green)
            XCTAssertEqual(screen.pixel(x: 31, y: 31), green)
            // Palette RLE: 100 red, 300 green (a run past 255), 112 blue.
            XCTAssertEqual(screen.pixel(x: 32, y: 16), red)
            XCTAssertEqual(screen.pixel(x: 32 + 99 % 32, y: 16 + 99 / 32), red)
            XCTAssertEqual(screen.pixel(x: 32 + 100 % 32, y: 16 + 100 / 32), green)
            XCTAssertEqual(screen.pixel(x: 32 + 399 % 32, y: 16 + 399 / 32), green)
            XCTAssertEqual(screen.pixel(x: 63, y: 31), blue)
        }
    }

    /// The stream is not reset between rects (RFC 6143 §7.7.6): the second rect's data has no zlib
    /// header and only decodes because the decompressor was kept alive.
    func testTwoRectsShareOneZlibStream() async throws {
        let (client, transport) = try await connected()
        let red = colour(255, 0, 0), blue = colour(0, 0, 255)
        let chunks = ZRLE.stream([ZRLE.solid(red), ZRLE.solid(blue)])
        XCTAssertFalse([UInt8](chunks[1]).starts(with: [0x78, 0x9C]), "only the first rect carries the header")

        transport.push(update([zrle(x: 0, y: 0, width: 8, height: 8, data: chunks[0])]))
        _ = try await client.readMessage()
        transport.push(update([zrle(x: 8, y: 8, width: 8, height: 8, data: chunks[1])]))
        _ = try await client.readMessage()

        client.withFramebuffer { screen in
            XCTAssertEqual(screen.pixel(x: 0, y: 0), red)
            XCTAssertEqual(screen.pixel(x: 8, y: 8), blue)
            XCTAssertEqual(screen.pixel(x: 15, y: 15), blue)
        }
    }

    /// A whole screen's rect is many tiles, and the rightmost and bottom ones are ragged: 200×140 is
    /// 64+64+64+8 across and 64+64+12 down.
    func testTilesAtTheRaggedRightAndBottomEdges() async throws {
        let (client, transport) = try await connected(width: 200, height: 140)
        var tiles: [[UInt8]] = []
        for tileY in stride(from: 0, to: 140, by: 64) {
            for tileX in stride(from: 0, to: 200, by: 64) {
                let width = min(64, 200 - tileX), height = min(64, 140 - tileY)
                var pixels: [UInt32] = []
                for y in 0..<height {
                    for x in 0..<width {
                        pixels.append(colour(UInt32(tileX + x), UInt32(tileY + y), 3))
                    }
                }
                tiles.append(ZRLE.raw(pixels))
            }
        }
        XCTAssertEqual(tiles.count, 4 * 3)

        let chunks = ZRLE.stream(tiles)
        transport.push(
            update([zrle(x: 0, y: 0, width: 200, height: 140, data: chunks.reduce(Data()) { $0 + $1 })]))
        _ = try await client.readMessage()

        client.withFramebuffer { screen in
            XCTAssertEqual(screen.width, 200)
            XCTAssertEqual(screen.height, 140)
            // A pixel in each tile, and the very last one: an off-by-one in a ragged tile's stride
            // shows up as a shifted row here.
            XCTAssertEqual(screen.pixel(x: 0, y: 0), colour(0, 0, 3))
            XCTAssertEqual(screen.pixel(x: 63, y: 63), colour(63, 63, 3))
            XCTAssertEqual(screen.pixel(x: 64, y: 0), colour(64, 0, 3))
            XCTAssertEqual(screen.pixel(x: 128, y: 64), colour(128, 64, 3))
            XCTAssertEqual(screen.pixel(x: 192, y: 128), colour(192, 128, 3))
            XCTAssertEqual(screen.pixel(x: 199, y: 139), colour(199, 139, 3))
            XCTAssertEqual(screen.pixel(x: 199, y: 127), colour(199, 127, 3))
        }
    }

    /// The same tile bytes through Apple's `Compression` instead of stored blocks: a real
    /// dynamic-Huffman DEFLATE block, wrapped as zlib and finished.
    func testACompressionDeflatedRectDecodes() async throws {
        let (client, transport) = try await connected()
        let count: UInt32 = 64 * 32
        let pixels = (0..<count).map { (i: UInt32) in colour(i % 7, i / 7 % 5, 1) }
        let compressed = ZRLE.zlib(ZRLE.raw(pixels))
        XCTAssertLessThan(compressed.count, pixels.count * 4, "it should actually have compressed something")

        transport.push(update([zrle(x: 0, y: 0, width: 64, height: 32, data: compressed)]))
        _ = try await client.readMessage()

        client.withFramebuffer { screen in
            for i in [0, 1, 63, 64, 1000, 64 * 32 - 1] {
                XCTAssertEqual(screen.pixel(x: i % 64, y: i / 64), pixels[i])
            }
        }
    }

    /// The bytes the fixtures README's `python3` snippet produces: a zlib stream flushed with
    /// `Z_SYNC_FLUSH`, so it has a header, an empty stored block and **no** Adler-32 trailer — the
    /// shape a server's per-rect flush has, and the shape a decoder that insisted on a trailer
    /// would hang on.
    func testASyncFlushedZlibStreamDecodes() async throws {
        let compressed = Data([
            0x78, 0xDA, 0x62, 0x64, 0x60, 0xF8, 0x0F, 0x00, 0x00, 0x00, 0xFF, 0xFF
        ])
        let (client, transport) = try await connected()
        transport.push(update([zrle(x: 0, y: 0, width: 4, height: 4, data: compressed)]))
        _ = try await client.readMessage()
        client.withFramebuffer { screen in
            XCTAssertEqual(screen.pixel(x: 0, y: 0), colour(255, 0, 0))
            XCTAssertEqual(screen.pixel(x: 3, y: 3), colour(255, 0, 0))
        }
    }

    // MARK: - malformed data

    func testATruncatedRectIsRefused() async throws {
        // The length prefix and the zlib stream are both honest; the tiles are not: a 64×32 raw tile
        // needs 6144 CPIXEL bytes and this stream holds three.
        let data = ZRLE.zlib(ZRLE.raw([colour(1, 2, 3)]))
        let error = try await refusal(update([zrle(x: 0, y: 0, width: 64, height: 32, data: data)]))
        guard case let .protocolError(what)? = error else {
            return XCTFail("expected a refusal, got \(String(describing: error))")
        }
        XCTAssertTrue(what.contains("cut short"), what)
    }

    func testAPaletteIndexPastThePaletteIsRefused() async throws {
        // A two-colour palette (1 bit an index) whose row is all ones: index 1 is fine, but make it a
        // 1-colour palette… the spec's smallest packed palette is 2, so the witness is a 3-colour
        // palette (2 bits) with an index of 3.
        let palette = ZRLE.packedPalette(
            [colour(1, 0, 0), colour(2, 0, 0), colour(3, 0, 0)],
            width: 4, height: 1, indices: [0, 1, 2, 0])
        var broken = palette
        // The packed row is the last byte; 0b11 in the last two bits is index 3 in a 3-colour palette.
        broken[broken.count - 1] = 0b11_00_01_00
        let error = try await refusal(
            update([zrle(x: 0, y: 0, width: 4, height: 1, data: ZRLE.zlib(broken))]))
        guard case let .protocolError(what)? = error else {
            return XCTFail("expected a refusal, got \(String(describing: error))")
        }
        XCTAssertTrue(what.contains("palette index"), what)
    }

    func testAnRleRunPastTheTileIsRefused() async throws {
        // An 8×8 tile is 64 pixels; this run claims 65.
        let data = ZRLE.zlib(ZRLE.plainRLE([(colour(1, 1, 1), 65)]))
        let error = try await refusal(update([zrle(x: 0, y: 0, width: 8, height: 8, data: data)]))
        guard case let .protocolError(what)? = error else {
            return XCTFail("expected a refusal, got \(String(describing: error))")
        }
        XCTAssertTrue(what.contains("run"), what)
    }

    func testAPaletteRleRunPastTheTileIsRefused() async throws {
        let bytes: [UInt8] =
            [130] + ZRLE.cpixel(colour(1, 1, 1)) + ZRLE.cpixel(colour(2, 2, 2))
            + [0, 0, 0x81, 127] // two pixels, then a run of 128 of index 1 in a 4×4 tile
        let error = try await refusal(
            update([zrle(x: 0, y: 0, width: 4, height: 4, data: ZRLE.zlib(bytes))]))
        guard case let .protocolError(what)? = error else {
            return XCTFail("expected a refusal, got \(String(describing: error))")
        }
        XCTAssertTrue(what.contains("run"), what)
    }

    func testAnUnknownSubencodingIsRefused() async throws {
        let error = try await refusal(
            update([zrle(x: 0, y: 0, width: 4, height: 4, data: ZRLE.zlib([17]))]))
        guard case let .protocolError(what)? = error else {
            return XCTFail("expected a refusal, got \(String(describing: error))")
        }
        XCTAssertTrue(what.contains("subencoding"), what)
    }

    func testAZlibLengthOverTheCapIsRefusedBeforeItIsRead() async throws {
        var payload = Data()
        payload.appendBigEndian(UInt32(RFB.maxZRLE + 1))
        let (client, transport) = try await connected()
        transport.push(update([(0, 0, 4, 4, 16, payload)]))
        transport.close()
        let error = await assertThrowsAsync { try await client.readMessage() }
        guard case let .protocolError(what)? = error as? RFBError else {
            return XCTFail("expected a refusal, got \(String(describing: error))")
        }
        XCTAssertTrue(what.contains("ZRLE"), what)
    }

    /// A stream that claims more pixels than the rect can hold is refused rather than decoded into
    /// memory: the cap is the rect's own size, not a megabyte count.
    func testAZipBombOfARectIsRefused() async throws {
        // 64 MiB of zeroes compresses to almost nothing; a 4×4 rect may hold 5×16+1 bytes.
        let bomb = ZRLE.zlib([UInt8](repeating: 0, count: 1 << 20))
        let error = try await refusal(update([zrle(x: 0, y: 0, width: 4, height: 4, data: bomb)]))
        guard case let .protocolError(what)? = error else {
            return XCTFail("expected a refusal, got \(String(describing: error))")
        }
        XCTAssertTrue(what.contains("decompresses past"), what)
    }

    // MARK: - the cursor

    func testACursorRectLandsInItsOwnBitmapAndNotTheFramebuffer() async throws {
        let (client, transport) = try await connected()
        // Something on screen first, so "the cursor did not dirty the framebuffer" has a picture to
        // be untouched.
        transport.push(try ReplayTests.Fixture.data("TEMPORARY-update-raw"))
        _ = try await client.readMessage()
        client.withFramebuffer { $0.clearDirty() }
        let before = client.withFramebuffer { $0.pixels }
        XCTAssertNil(client.cursor, "no cursor before the desktop sends one")

        // 4×3, hotspot at (1, 2). Pixels are BGRA; the mask decides the alpha, MSB first.
        let colours = [
            colour(255, 0, 0), colour(0, 255, 0), colour(0, 0, 255), colour(9, 9, 9),
            colour(1, 1, 1), colour(2, 2, 2), colour(3, 3, 3), colour(4, 4, 4),
            colour(5, 5, 5), colour(6, 6, 6), colour(7, 7, 7), colour(8, 8, 8)
        ]
        var payload = Data()
        for pixel in colours {
            payload.append(contentsOf: [UInt8(pixel & 0xFF), UInt8((pixel >> 8) & 0xFF), UInt8((pixel >> 16) & 0xFF), 0])
        }
        payload.append(contentsOf: [0b1010_0000, 0b1111_0000, 0b0000_0000])

        transport.push(update([(1, 2, 4, 3, -239, payload)]))
        let message = try await client.readMessage()
        XCTAssertEqual(message, .framebufferUpdate([]), "a cursor rect is not a framebuffer rect")

        let cursor = try XCTUnwrap(client.cursor)
        XCTAssertEqual(cursor.width, 4)
        XCTAssertEqual(cursor.height, 3)
        XCTAssertEqual(cursor.hotspotX, 1)
        XCTAssertEqual(cursor.hotspotY, 2)
        XCTAssertEqual(cursor.pixel(x: 0, y: 0), colour(255, 0, 0), "opaque: the mask's high bit")
        XCTAssertEqual(cursor.pixel(x: 1, y: 0), 0x0000_FF00, "transparent: the alpha comes from the mask")
        XCTAssertEqual(cursor.pixel(x: 2, y: 0), colour(0, 0, 255))
        XCTAssertEqual(cursor.pixel(x: 3, y: 0), 0x0009_0909)
        XCTAssertEqual(cursor.pixel(x: 0, y: 1), colour(1, 1, 1))
        XCTAssertEqual(cursor.pixel(x: 3, y: 1), colour(4, 4, 4))
        XCTAssertEqual(cursor.pixel(x: 0, y: 2), 0x0005_0505)
        XCTAssertNil(cursor.pixel(x: 4, y: 0))

        // Nothing of it reached the screen, and nothing of it is dirty.
        client.withFramebuffer { screen in
            XCTAssertEqual(screen.pixels, before)
            XCTAssertTrue(screen.dirty.isEmpty, "a cursor rect dirtied the framebuffer")
        }
    }

    func testAnEmptyCursorHidesThePointer() async throws {
        let (client, transport) = try await connected()
        // 2×1: two BGRA pixels and a one-byte mask row, both opaque.
        let payload = Data([1, 2, 3, 0, 4, 5, 6, 0, 0b1100_0000])
        transport.push(update([(0, 0, 2, 1, -239, payload)]))
        _ = try await client.readMessage()
        XCTAssertNotNil(client.cursor)

        // 0×0 is how a server hides the pointer: no bytes follow it.
        transport.push(update([(0, 0, 0, 0, -239, Data())]))
        _ = try await client.readMessage()
        XCTAssertNil(client.cursor)
    }

    func testAnOversizedCursorIsRefusedBeforeItsBytesAreRead() async throws {
        let error = try await refusal(update([(0, 0, 65_535, 65_535, -239, Data())]))
        guard case let .protocolError(what)? = error else {
            return XCTFail("expected a refusal, got \(String(describing: error))")
        }
        XCTAssertTrue(what.contains("cursor"), what)
    }

    /// A Mac's DisplayInfo2 pseudo-rect is read whole and kept, and the stream stays in step.
    func testAMacsDisplayInfo2IsReadAndKept() async throws {
        let (client, transport) = try await connected()
        let info = DisplayCropTests.displayInfo2([(id: 4, x: 0, y: 351, w: 3840, h: 2160)])
        transport.push(update([(0, 0, 0, 0, 1105, info)]))
        let message = try await client.readMessage()
        XCTAssertEqual(message, .framebufferUpdate([]))
        XCTAssertEqual(client.displayLayout, [DisplayCrop.Display(id: 4, x: 0, y: 351, width: 3840, height: 2160)])
    }

    // MARK: - DesktopSize

    func testADesktopSizeRectResizesAndReRequestsTheWholeScreen() async throws {
        let (client, transport) = try await connected()
        XCTAssertEqual(transport.sentChunks.count, 6, "the handshake's six messages")
        // A guest resolution change: width and height are the new size, x and y are zero.
        transport.push(update([(0, 0, 100, 50, -223, Data())]))
        let message = try await client.readMessage()
        XCTAssertEqual(message, .framebufferUpdate([]), "a resize draws no rect")

        client.withFramebuffer { screen in
            XCTAssertEqual(screen.width, 100)
            XCTAssertEqual(screen.height, 50)
            XCTAssertEqual(screen.pixels.count, 5000)
            XCTAssertEqual(
                screen.dirty, [Framebuffer.Rect(x: 0, y: 0, width: 100, height: 50)],
                "a new size means every pixel is new")
        }
        XCTAssertEqual(client.server?.width, 100)
        XCTAssertEqual(client.server?.height, 50)

        // A full, non-incremental request for the new screen — not the incremental answer an
        // ordinary update gets.
        XCTAssertEqual(transport.sentChunks.count, 7)
        XCTAssertEqual(
            [UInt8](try XCTUnwrap(transport.sentChunks.last)),
            [3, 0, 0, 0, 0, 0, 0, 100, 0, 50])
    }

    func testADesktopSizeBiggerThanTheClientDrawsIsRefused() async throws {
        let error = try await refusal(update([(0, 0, 65_535, 65_535, -223, Data())]))
        guard case let .desktopTooBig(width, height, false)? = error else {
            return XCTFail("expected a refusal, got \(String(describing: error))")
        }
        XCTAssertEqual([width, height], [65_535, 65_535])
        let message = error?.description ?? ""
        XCTAssertTrue(message.contains("65535×65535"), message)
        XCTAssertTrue(message.contains("larger than Botsun can show for a desk"), message)
        XCTAssertFalse(message.contains("Turn off a display"), message)
        let misplaced = try await refusal(update([(1, 0, 64, 32, -223, Data())]))
        guard case let .protocolError(what)? = misplaced else {
            return XCTFail("expected a refusal, got \(String(describing: misplaced))")
        }
        XCTAssertTrue(what.contains("desktop size"), what)
    }

    // MARK: - what the client asks for

    func testSetEncodingsAsksForZRLEThenCopyRectRawCursorAndDesktopSize() throws {
        let transport = ReplayTransport()
        let client = RFBClient(transport: transport)
        try client.setEncodings(RFB.encodings)
        XCTAssertEqual(
            [UInt8](transport.sent),
            [
                2, 0, 0, 5, // SetEncodings, five of them
                0, 0, 0, 16, // ZRLE
                0, 0, 0, 1, // CopyRect
                0, 0, 0, 0, // Raw
                0xFF, 0xFF, 0xFF, 0x11, // Cursor (-239)
                0xFF, 0xFF, 0xFF, 0x21 // DesktopSize (-223)
            ])
    }

    // MARK: - against a real Xvnc

    /// Recorded from a real Xtigervnc (200x120, an xterm with text on a coloured background) twice:
    /// once asking for Raw only, once for ZRLE only. The two decodes must be the same picture, and
    /// ZRLE must cost a fraction of Raw's bytes (96,064 against 3,787 here).
    func testARealXvncZRLEUpdatePaintsTheSamePixelsAsItsRawOne() async throws {
        func paint(_ fixture: String) async throws -> [UInt32] {
            let (client, transport) = try await connected(width: 200, height: 120)
            transport.push(try ReplayTests.Fixture.data(fixture))
            _ = try await client.readMessage()
            return client.withFramebuffer { $0.pixels }
        }
        let raw = try await paint("real-xterm-raw")
        let zrle = try await paint("real-xterm-zrle")
        XCTAssertEqual(raw.count, 200 * 120)
        XCTAssertGreaterThan(Set(raw).count, 3, "the recording has text, not a blank screen")
        XCTAssertEqual(zrle, raw, "ZRLE and Raw decode to the same pixels")
        let rawBytes = try ReplayTests.Fixture.data("real-xterm-raw").count
        let zrleBytes = try ReplayTests.Fixture.data("real-xterm-zrle").count
        XCTAssertLessThan(zrleBytes * 10, rawBytes)
    }

}
