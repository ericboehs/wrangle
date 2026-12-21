// Vendored from botsun ios/Packages/BotsunVNC @ 316b457e; local changes are marked "wrangle:".
import Compression
import Foundation

/// ZRLE (encoding 16, RFC 6143 §7.7.6): the rect cut into 64×64 tiles, each one of five
/// subencodings, all of it carried by **one zlib stream for the whole connection** — the stream is
/// not reset between rects, so only the first rect's data begins with zlib's 2-byte header and no
/// later one has one.
///
/// Apple's `COMPRESSION_ZLIB` is raw DEFLATE: no zlib header, no Adler-32 trailer. So the header is
/// stripped off the first rect, and the trailer — the 4 bytes that can follow a server's final
/// block — is dropped rather than fed to the decompressor. One `compression_stream` lives as long
/// as the connection and is driven in streaming mode (`compression_stream_process` with no flags),
/// which is what lets two rects share it.
///
/// Every length here is bounded: the caller caps a rect's compressed data (`RFB.maxZRLE`), the
/// decompressed bytes a rect may produce are capped by its own size, and a tile's runs may never
/// pass its pixels. Malformed data throws; nothing here can trap.
final class ZRLEStream {
    static let tileSize = 64
    /// A pixel can cost four bytes (a three-byte CPIXEL and a one-byte run); a tile adds its
    /// subencoding and a 127-colour palette.
    static func maxDecompressed(width: Int, height: Int) -> Int {
        let tiles = ((width + tileSize - 1) / tileSize) * ((height + tileSize - 1) / tileSize)
        return 4 * width * height + tiles * (1 + 3 * 127)
    }

    /// The `compression_stream` itself, held by pointer: it is a C struct with no Swift initializer.
    private let stream: UnsafeMutablePointer<compression_stream>
    /// False until the first rect's 2-byte zlib header has been taken off.
    private var started = false
    /// True once the server's deflate stream reached its final block: nothing more can come.
    private var finished = false
    /// Only the inflater survives a rect, not its unused tile bytes.
    private var output: [UInt8] = []
    private(set) var peakOutputCount = 0
    private var at = 0
    private var input = Data()
    private var inputAt = 0
    private var rectCap = 0
    private var rectProduced = 0
    private var scratch = [UInt8](repeating: 0, count: ZRLEStream.bufferSize)

    private static let bufferSize = 1 << 16

    init?() {
        let pointer = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        guard compression_stream_init(pointer, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK
        else {
            pointer.deallocate()
            return nil
        }
        stream = pointer
    }

    deinit {
        compression_stream_destroy(stream)
        stream.deallocate()
    }

    private var available: Int { output.count - at }

    // MARK: - decompression

    private func pump() throws -> Bool {
        guard !finished else { return false }
        var status = COMPRESSION_STATUS_OK
        var consumed = 0
        var produced = 0
        let left = max(0, input.count - inputAt)
        let offset = inputAt
        input.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let base = raw.bindMemory(to: UInt8.self).baseAddress
            scratch.withUnsafeMutableBufferPointer { (dst: inout UnsafeMutableBufferPointer<UInt8>) in
                stream.pointee.dst_ptr = dst.baseAddress!
                stream.pointee.dst_size = dst.count
                // src_size 0 never reads src_ptr, but it may not be null either.
                stream.pointee.src_ptr = left > 0 ? base! + offset : UnsafePointer(dst.baseAddress!)
                stream.pointee.src_size = left
                status = compression_stream_process(stream, 0)
                consumed = left - stream.pointee.src_size
                produced = dst.count - stream.pointee.dst_size
            }
        }
        inputAt += consumed
        if produced > 0 {
            rectProduced += produced
            guard rectProduced <= rectCap else {
                throw RFBError.protocolError(
                    "ZRLE data that decompresses past the \(rectCap) bytes a rect this size can hold")
            }
            output.append(contentsOf: scratch[0..<produced])
            peakOutputCount = max(peakOutputCount, output.count)
        }
        if status == COMPRESSION_STATUS_ERROR {
            throw RFBError.protocolError("ZRLE data that is not a zlib stream")
        }
        if status == COMPRESSION_STATUS_END {
            finished = true
            // Only zlib's 4-byte Adler-32 trailer can follow the final block, and it is never fed.
            guard input.count - inputAt <= 4 else {
                throw RFBError.protocolError("\(input.count - inputAt) bytes after the end of a ZRLE zlib stream")
            }
            inputAt = input.count
            return produced > 0 || consumed > 0
        }
        // Nothing consumed and nothing produced: the decompressor wants more input.
        if consumed == 0 && produced == 0 { return false }
        // The input is spent and the output buffer was not filled: nothing more to wring out.
        if inputAt >= input.count && produced < scratch.count { return produced > 0 }
        return true
    }

    private func ensure(_ count: Int) throws {
        while available < count {
            guard try pump() else {
                throw RFBError.protocolError(
                    "ZRLE data cut short: \(available) bytes where a tile needed \(count)")
            }
        }
    }

    // MARK: - tiles

    /// One ZRLE rect as `width * height` pixels (0xFFRRGGBB, row-major).
    func decode(rect: Framebuffer.Rect, data: Data) throws -> [UInt32] {
        guard !finished else { throw RFBError.protocolError("a ZRLE rect after its zlib stream ended") }
        var chunk = data
        if !started {
            guard chunk.count >= 2 else {
                throw RFBError.protocolError("a \(chunk.count)-byte ZRLE rect (zlib's header alone is 2)")
            }
            chunk = chunk.dropFirst(2)
            started = true
        }
        input = chunk
        inputAt = 0
        rectProduced = 0
        rectCap = Self.maxDecompressed(width: rect.width, height: rect.height)
        var pixels = [UInt32](repeating: 0xFF00_0000, count: rect.width * rect.height)
        var tile = [UInt32](repeating: 0, count: Self.tileSize * Self.tileSize)
        for tileY in stride(from: 0, to: rect.height, by: Self.tileSize) {
            for tileX in stride(from: 0, to: rect.width, by: Self.tileSize) {
                let tileWidth = min(Self.tileSize, rect.width - tileX)
                let tileHeight = min(Self.tileSize, rect.height - tileY)
                try decodeTile(width: tileWidth, height: tileHeight, into: &tile)
                for row in 0..<tileHeight {
                    let destination = (tileY + row) * rect.width + tileX
                    pixels.replaceSubrange(
                        destination..<(destination + tileWidth),
                        with: tile[(row * tileWidth)..<((row + 1) * tileWidth)])
                }
                if at >= 1 << 20 { compact() }
            }
        }
        compact()
        while try pump() {
            guard available <= Self.bufferSize else {
                throw RFBError.protocolError("too many unused bytes after the ZRLE tiles")
            }
        }
        output.removeAll(keepingCapacity: true)
        input = Data()
        return pixels
    }

    /// One tile, `width × height` (64×64 except along the rect's ragged right and bottom edges).
    private func decodeTile(width: Int, height: Int, into tile: inout [UInt32]) throws {
        let count = width * height
        let subencoding = try byte()
        switch subencoding {
        case 0: // Raw: one CPIXEL a pixel.
            for i in 0..<count { tile[i] = try cpixel() }
        case 1: // Solid: one CPIXEL for the tile.
            let colour = try cpixel()
            for i in 0..<count { tile[i] = colour }
        case 2...16: // Packed palette: a palette, then 1, 2 or 4 bits an index.
            let size = Int(subencoding)
            let palette = try palette(size)
            let bits = size <= 2 ? 1 : size <= 4 ? 2 : 4
            let mask = UInt8((1 << bits) - 1)
            let perRow = (width * bits + 7) / 8
            let packed = try take(perRow * height)
            for row in 0..<height {
                for column in 0..<width {
                    let bit = column * bits
                    let byte = packed[packed.startIndex + row * perRow + bit / 8]
                    let index = Int((byte >> (8 - bits - bit % 8)) & mask)
                    guard index < size else {
                        throw RFBError.protocolError("a ZRLE palette index of \(index) in a \(size)-colour palette")
                    }
                    tile[row * width + column] = palette[index]
                }
            }
        case 128: // Plain RLE: (CPIXEL, run length) pairs.
            var i = 0
            while i < count {
                let colour = try cpixel()
                let run = try runLength(limit: count - i)
                for _ in 0..<run {
                    tile[i] = colour
                    i += 1
                }
            }
        case 130...255:
            // Palette RLE (RFC 6143 7.7.6): a palette, then a byte per run. Its low 7 bits are the
            // palette index; with the top bit clear that is one pixel, with it set a run length
            // follows, encoded like plain RLE's (1 plus each byte, 255 continuing).
            let size = Int(subencoding) - 128
            let palette = try palette(size)
            var i = 0
            while i < count {
                let byte = try byte()
                let index = Int(byte & 0x7F)
                guard index < size else {
                    throw RFBError.protocolError("a ZRLE palette index of \(index) in a \(size)-colour palette")
                }
                let run = byte & 0x80 == 0 ? 1 : try runLength(limit: count - i)
                for _ in 0..<run {
                    tile[i] = palette[index]
                    i += 1
                }
            }
        default:
            throw RFBError.protocolError("a ZRLE subencoding of \(subencoding)")
        }
    }

    /// A plain-RLE run length: 1 plus a byte, and each byte of 255 continues the sum.
    private func runLength(limit: Int) throws -> Int {
        var length = 1
        while true {
            let byte = try byte()
            length += Int(byte)
            guard length <= limit else {
                throw RFBError.protocolError("a ZRLE run past the tile (\(length) for \(limit) pixels left)")
            }
            if byte != 255 { return length }
        }
    }

    private func palette(_ count: Int) throws -> [UInt32] {
        var palette = [UInt32](repeating: 0, count: count)
        for i in 0..<count { palette[i] = try cpixel() }
        return palette
    }

    /// A CPIXEL: 3 bytes, not 4, because this client's format is 32 bpp, depth 24, true colour and
    /// little-endian — the low three bytes of the pixel, which is B, G, R in that order.
    private func cpixel() throws -> UInt32 {
        let bytes = try take(3)
        let base = bytes.startIndex
        return 0xFF00_0000 | UInt32(bytes[base + 2]) << 16 | UInt32(bytes[base + 1]) << 8 | UInt32(bytes[base])
    }

    // MARK: - the decompressed buffer

    private func byte() throws -> UInt8 {
        let bytes = try take(1)
        return bytes.first ?? 0
    }

    private func take(_ count: Int) throws -> ArraySlice<UInt8> {
        try ensure(count)
        let slice = output[at..<(at + count)]
        at += count
        return slice
    }

    /// Drops what the tiles have taken, so a connection that sends many rects does not keep every
    /// decompressed byte it ever saw.
    private func compact() {
        guard at > 0 else { return }
        if at == output.count {
            output.removeAll(keepingCapacity: true)
        } else {
            output.removeSubrange(0..<at)
        }
        at = 0
    }
}
