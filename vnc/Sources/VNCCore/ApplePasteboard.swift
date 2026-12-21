// Vendored from botsun ios/Packages/BotsunVNC @ 316b457e; local changes are marked "wrangle:".
import Compression
import Foundation

/// Apple's Screen Sharing pasteboard, the way Apple's own viewer gets the Mac's clipboard
/// (docs/plans/mac-screen.md, "Clipboard"). macOS never sends RFB's ServerCutText; a viewer
/// introduces itself (`ViewerInfo`), asks for control (`SetMode`) and turns on pasteboard
/// monitoring (`AutoPasteboard`), and the Mac then says "the pasteboard changed" with a
/// `MiscStatus` (command 2). The viewer fetches it (`0x0b`) and the Mac answers with a zlib archive
/// of every flavor of every item (`0x1f`), of which only the UTF-8 text is kept.
///
/// The byte formats are from zDesk's measurements of macOS 26 (github.com/andrewtheguy/zdesk,
/// docs/apple-vnc-889.md, MIT) and OpenScreens' notes (github.com/burakgon/OpenScreens).
public enum ApplePasteboard {
    /// The server message types this viewer handles, as ViewerInfo's 32-byte bitmap says: RFB's
    /// four (0-3), MiscStatus (0x14) and the pasteboard (0x1f). Type `t` is bit `7 - t % 8` of
    /// byte `t / 8`; the Mac sends no message type the bitmap leaves out.
    static let handledTypes: [UInt8] = [0, 1, 2, 3, 0x14, 0x1F]

    static let miscStatus: UInt8 = 0x14
    static let pasteboardData: UInt8 = 0x1F
    /// MiscStatus command 2: the Mac's pasteboard changed.
    static let pasteboardChanged: UInt16 = 2

    /// The text flavor, the one thing kept from an archive.
    static let textFlavor = Data("public.utf8-plain-text".utf8)
    /// The largest archive read into memory, compressed or inflated: a copied image can be many
    /// megabytes, and a bigger archive is stepped over unread.
    static let maxArchive = 32 * 1024 * 1024

    /// The prelude, sent once after the first update request: ViewerInfo (66 bytes, numeric
    /// versions, zDesk's measured layout), SetMode(control), AutoPasteboard(start).
    static func prelude() -> Data {
        var info = [UInt8](repeating: 0, count: 66)
        info[0] = 0x21
        info[2] = 0
        info[3] = 62 // body size
        info[5] = 1 // generic viewer
        info[9] = 2 // Screen Sharing
        info[13] = 6 // application version 6.1.0
        info[17] = 1
        // OS version 26.6.2: the Mac handles keys from a viewer it thinks older than 10.15 the
        // old way.
        info[25] = 26
        info[29] = 6
        info[33] = 2
        for type in handledTypes {
            info[34 + Int(type) / 8] |= 0x80 >> (type % 8)
        }
        let setMode: [UInt8] = [0x0A, 0, 0, 1]
        let autoPasteboard: [UInt8] = [0x15, 0, 0, 1, 0, 0, 0, 0]
        return Data(info + setMode + autoPasteboard)
    }

    /// The fetch for the whole pasteboard; the Mac echoes `id`.
    static func fetch(id: UInt32) -> Data {
        var message = Data([0x0B, 0, 0, 0])
        message.appendBigEndian(id)
        return message
    }

    /// A zlib stream (header, deflate, maybe no final block) inflated to at most `limit` bytes.
    static func inflate(_ data: Data, limit: Int) throws -> Data {
        guard data.count > 2 else { return Data() }
        let body = data.dropFirst(2)
        var out = Data()
        let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { stream.deallocate() }
        guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            throw RFBError.protocolError("a pasteboard the phone could not inflate")
        }
        defer { compression_stream_destroy(stream) }
        var buffer = [UInt8](repeating: 0, count: 1 << 16)
        try body.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            stream.pointee.src_ptr = base
            stream.pointee.src_size = raw.count
            var left = raw.count
            while true {
                let status: compression_status = buffer.withUnsafeMutableBufferPointer { dst in
                    stream.pointee.dst_ptr = dst.baseAddress!
                    stream.pointee.dst_size = dst.count
                    return compression_stream_process(stream, 0)
                }
                let produced = buffer.count - stream.pointee.dst_size
                if produced > 0 {
                    guard out.count + produced <= limit else {
                        throw RFBError.protocolError("a pasteboard over \(limit) bytes")
                    }
                    out.append(contentsOf: buffer[0..<produced])
                }
                if status == COMPRESSION_STATUS_ERROR { throw RFBError.protocolError("a pasteboard that is not zlib") }
                if status == COMPRESSION_STATUS_END { break }
                // A sync-flushed stream with no final block: all input taken and nothing more out.
                // And never spin: a pass that takes nothing and makes nothing is the end (review
                // 2026-11-23, P3 14).
                if stream.pointee.src_size == 0, produced == 0 { break }
                if produced == 0, stream.pointee.src_size == left { break }
                left = stream.pointee.src_size
            }
        }
        return out
    }

    /// The first `public.utf8-plain-text` flavor in an archive, or nil. An archive is a run of
    /// items: a u32 flavor count, then per flavor a counted name, a reserved u32, a u32 tag count
    /// with counted key and value per tag, and counted data (every count a big-endian u32).
    static func text(archive: Data) -> String? {
        let bytes = [UInt8](archive)
        var at = 0
        func u32() -> Int? {
            guard at + 4 <= bytes.count else { return nil }
            defer { at += 4 }
            return Int(bytes[at]) << 24 | Int(bytes[at + 1]) << 16 | Int(bytes[at + 2]) << 8 | Int(bytes[at + 3])
        }
        func counted() -> ArraySlice<UInt8>? {
            guard let length = u32(), length >= 0, at + length <= bytes.count else { return nil }
            defer { at += length }
            return bytes[at..<(at + length)]
        }
        while at < bytes.count {
            guard let flavors = u32(), flavors <= 4096 else { return nil }
            for _ in 0..<flavors {
                guard let name = counted(), u32() != nil, let tags = u32(), tags <= 64 else { return nil }
                for _ in 0..<tags {
                    guard counted() != nil, counted() != nil else { return nil }
                }
                guard let data = counted() else { return nil }
                if Data(name) == textFlavor {
                    return String(decoding: data, as: UTF8.self)
                }
            }
        }
        return nil
    }
}
