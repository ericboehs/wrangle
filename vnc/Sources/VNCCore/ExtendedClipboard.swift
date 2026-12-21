// wrangle: Extended Clipboard (TigerVNC/RealVNC pseudo-encoding 0xC0A1E5CE), the UTF-8 path for
// `type` pasting. Flags put the action in the top byte and the format bits in the low 16 bits;
// a caps message carries a u32 max size per format bit, and Provide carries a zlib stream of
// (u32 length, UTF-8 text, NUL) per format.
import Compression
import Foundation

public enum ExtendedClipboard {
    public static let actionCaps: UInt32 = 1 << 24
    public static let actionRequest: UInt32 = 1 << 25
    public static let actionPeek: UInt32 = 1 << 26
    public static let actionNotify: UInt32 = 1 << 27
    public static let actionProvide: UInt32 = 1 << 28
    public static let formatText: UInt32 = 1

    /// The client's caps: the actions this viewer supports and the text format (max size 0).
    public static func caps() -> Data {
        let flags = actionCaps | actionRequest | actionPeek | actionNotify | actionProvide
        var data = Data([UInt8(flags >> 24), 0, 0, UInt8(formatText)])
        data.appendBigEndian(UInt32(0))
        return clientCutText(data, extended: true)
    }

    /// A Provide message with the text format (UTF-8, NUL-terminated, newlines as CRLF).
    public static func provide(_ text: String) -> Data {
        var normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        normalized = normalized.replacingOccurrences(of: "\r", with: "\n")
        normalized = normalized.replacingOccurrences(of: "\n", with: "\r\n")
        var body = Data(normalized.utf8)
        body.append(0)
        var sized = Data()
        sized.appendBigEndian(UInt32(body.count))
        sized.append(body)
        let compressed = zlib(sized)
        let flags = actionProvide
        var data = Data([UInt8(flags >> 24), 0, 0, UInt8(formatText)])
        data.append(compressed)
        return clientCutText(data, extended: true)
    }

    /// ClientCutText (§7.5.6), with a negative length for the extended payload.
    static func clientCutText(_ payload: Data, extended: Bool) -> Data {
        var message = Data([RFB.ClientMessage.clientCutText.rawValue, 0, 0, 0])
        let length = extended ? (0x1_0000_0000 - UInt64(payload.count)) : UInt64(payload.count)
        message.appendBigEndian(UInt32(truncatingIfNeeded: length))
        message.append(payload)
        return message
    }

    /// A zlib stream (2-byte header + raw deflate) as zlib's deflateInit makes it.
    static func zlib(_ data: Data) -> Data {
        let source = [UInt8](data)
        let capacity = max(64, source.count + source.count / 2 + 64)
        var out = Data([0x78, 0x9C])
        var buffer = [UInt8](repeating: 0, count: capacity)
        let n = compression_encode_buffer(
            &buffer, capacity, source, source.count, nil, COMPRESSION_ZLIB)
        if n > 0 { out.append(contentsOf: buffer[0..<n]) }
        return out
    }

    /// The text format from a Provide payload: u32 byte length, UTF-8 text, trailing NUL.
    public static func parseProvidedText(_ inflated: Data) -> String? {
        let bytes = [UInt8](inflated)
        guard bytes.count >= 4 else { return nil }
        let length = Int(bytes[0]) << 24 | Int(bytes[1]) << 16 | Int(bytes[2]) << 8 | Int(bytes[3])
        guard length >= 0, 4 + length <= bytes.count else { return nil }
        var body = Array(bytes[4..<(4 + length)])
        if body.last == 0 { body.removeLast() }
        return String(decoding: body, as: UTF8.self)
    }
}
