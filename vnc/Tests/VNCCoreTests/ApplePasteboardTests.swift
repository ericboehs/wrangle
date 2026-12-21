// Vendored from botsun ios/Packages/BotsunVNC @ 316b457e; local changes are marked "wrangle:".
// wrangle: vendored into the VNCCore test target.
import Foundation
import XCTest

@testable import VNCCore

/// The Mac's clipboard through Apple's pasteboard messages (docs/plans/mac-screen.md, "Clipboard").
final class ApplePasteboardTests: XCTestCase {
    static func counted(_ bytes: Data) -> Data {
        var out = Data()
        out.appendBigEndian(UInt32(bytes.count))
        return out + bytes
    }

    /// One item with an RTF flavor (one tag) and the text flavor.
    static func archive(_ text: String) -> Data {
        var item = Data()
        item.appendBigEndian(UInt32(2))
        item += counted(Data("public.rtf".utf8))
        item.appendBigEndian(UInt32(0))
        item.appendBigEndian(UInt32(1))
        item += counted(Data("key".utf8)) + counted(Data("value".utf8))
        item += counted(Data("{\\rtf1}".utf8))
        item += counted(ApplePasteboard.textFlavor)
        item.appendBigEndian(UInt32(0))
        item.appendBigEndian(UInt32(0))
        item += counted(Data(text.utf8))
        return item
    }

    /// zlib as the Mac sends it: a 2-byte header, then raw deflate.
    static func zlib(_ data: Data) throws -> Data {
        Data([0x78, 0x9C]) + (try (data as NSData).compressed(using: .zlib) as Data)
    }

    func testTheArchiveGivesItsText() throws {
        let archive = Self.archive("hello from e14 ✓")
        XCTAssertEqual(ApplePasteboard.text(archive: archive), "hello from e14 ✓")
        XCTAssertEqual(try ApplePasteboard.inflate(try Self.zlib(archive), limit: 1 << 20), archive)
        XCTAssertNil(ApplePasteboard.text(archive: archive.prefix(10)), "cut short: nothing")
        XCTAssertThrowsError(try ApplePasteboard.inflate(try Self.zlib(archive), limit: 8), "over the limit")
    }

    func testThePreludeSaysWhatThisViewerHandles() {
        let prelude = [UInt8](ApplePasteboard.prelude())
        XCTAssertEqual(prelude.count, 66 + 4 + 8)
        XCTAssertEqual(Array(prelude[0...3]), [0x21, 0, 0, 62])
        XCTAssertEqual(prelude[34], 0xF0, "types 0-3")
        XCTAssertEqual(prelude[36], 0x08, "MiscStatus, 0x14")
        XCTAssertEqual(prelude[37], 0x01, "the pasteboard, 0x1f")
        XCTAssertEqual(Array(prelude[66...69]), [0x0A, 0, 0, 1], "SetMode(control)")
        XCTAssertEqual(Array(prelude[70...]), [0x15, 0, 0, 1, 0, 0, 0, 0], "AutoPasteboard(start)")
    }

    func testAMacLoginFetchesAndReadsThePasteboard() async throws {
        let transport = ReplayTransport()
        transport.push(
            MacHandshakeTests.greeting + Data([1, 30]) + MacHandshakeTests.challengeBytes + Data([0, 0, 0, 0])
                + (try MacHandshakeTests.serverInit()))
        let client = RFBClient(transport: transport, credentials: MacHandshakeTests.login, limits: .mac)
        _ = try await client.connect()
        XCTAssertTrue(transport.sent.suffix(78) == ApplePasteboard.prelude(), "the prelude follows the first request")

        transport.push(Data([0x14, 0, 0, 4, 0, 1, 0, 2]))
        let m1 = try await client.readMessage(); XCTAssertEqual(m1, .status(2))
        XCTAssertEqual(transport.sent.suffix(8), Data([0x0B, 0, 0, 0, 0, 0, 0, 1]), "the fetch, id 1")

        let archive = Self.archive("copied on the Mac")
        let compressed = try Self.zlib(archive)
        var reply = Data([0x1F, 0, 0, 0, 0, 0, 0, 1])
        reply.appendBigEndian(UInt32(archive.count))
        reply.appendBigEndian(UInt32(compressed.count))
        transport.push(reply + compressed)
        let m2 = try await client.readMessage(); XCTAssertEqual(m2, .serverCutText("copied on the Mac"))

        transport.push(Data([0x14, 0, 0, 4, 0, 1, 0, 4]))
        let m3 = try await client.readMessage(); XCTAssertEqual(m3, .status(4), "the heartbeat is read and nothing sent")
        XCTAssertEqual(transport.sent.suffix(8), Data([0x0B, 0, 0, 0, 0, 0, 0, 1]))
    }

    func testADeskNeverSpeaksApple() async throws {
        let transport = ReplayTransport()
        transport.push(
            try Data(contentsOf: XCTUnwrap(Bundle.module.url(forResource: "handshake", withExtension: "bin", subdirectory: "Fixtures"))))
        let client = RFBClient(transport: transport)
        _ = try await client.connect()
        let expected = try Data(
            contentsOf: XCTUnwrap(Bundle.module.url(forResource: "expected-replies", withExtension: "bin", subdirectory: "Fixtures")))
        XCTAssertEqual(transport.sent, expected, "no prelude: a desk's handshake is unchanged")
        transport.push(Data([0x14, 0, 0, 4, 0, 1, 0, 2]))
        let error = await assertThrowsAsync { try await client.readMessage() }
        XCTAssertEqual(error as? RFBError, .unexpected("message type 20"))
    }
}
