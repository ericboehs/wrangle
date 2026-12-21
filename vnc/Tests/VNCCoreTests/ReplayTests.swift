// Vendored from botsun ios/Packages/BotsunVNC @ 316b457e; local changes are marked "wrangle:".
// wrangle: vendored into the VNCCore test target.
import Foundation
import XCTest

@testable import VNCCore

/// The recorded-stream harness (docs/plans/sandbox-workers.md Part 3 Phase 3): every test is a
/// replay of a fixture from `Fixtures/`, asserted twice — on the pixels the framebuffer painted and
/// on the exact bytes the client sent back. The fixtures in the tree today are hand-made and
/// marked TEMPORARY (see `Fixtures/README.md`); the phase's verify replaces them with a real
/// Xvnc's, and these tests then prove the decoder against the desktop Eric actually opens.
final class ReplayTests: XCTestCase {
    enum Fixture {
        static func data(_ name: String) throws -> Data {
            guard let url = Bundle.module.url(forResource: name, withExtension: "bin", subdirectory: "Fixtures")
            else { throw XCTSkip("missing fixture \(name).bin") }
            return try Data(contentsOf: url)
        }
    }

    /// 64×32, the fixture's screen: pixel (x, y) is R = x*4, G = y*8, B = x+y in the *original*
    /// (uncopied) pattern, which is what the assertions below name.
    static let width = 64
    static let height = 32

    func colour(x: Int, y: Int) -> UInt32 {
        let r = UInt32((x * 4) % 256)
        let g = UInt32((y * 8) % 256)
        let b = UInt32((x + y) % 256)
        return 0xFF00_0000 | r << 16 | g << 8 | b
    }

    func client() throws -> (RFBClient, ReplayTransport) {
        let transport = ReplayTransport()
        return (RFBClient(transport: transport), transport)
    }

    // MARK: - handshake

    func testHandshakeSendsExactlyTheFixtureBytes() async throws {
        let (client, transport) = try client()
        transport.push(try Fixture.data("handshake"))
        // The replies the client owes the server, in order: SetPixelFormat, SetEncodings, the
        // first full FramebufferUpdateRequest. Nothing else may be written before the first frame.
        let expected = try Fixture.data("expected-replies")

        let server = try await client.connect()
        XCTAssertEqual(server.width, Self.width)
        XCTAssertEqual(server.height, Self.height)
        XCTAssertEqual(server.name, "xvnc")
        XCTAssertEqual(transport.sent, expected, "the client's handshake bytes are not the fixture's")
    }

    func testHandshakeSplitsAcrossChunks() async throws {
        // A WebSocket frame can split the greeting wherever the network likes: every read must
        // survive a one-byte-at-a-time transport.
        let bytes = try Fixture.data("handshake")
        let transport = ReplayTransport(bytes.map { Data([$0]) })
        let client = RFBClient(transport: transport)
        let server = try await client.connect()
        XCTAssertEqual(server.width, Self.width)
        XCTAssertEqual(transport.sent, try Fixture.data("expected-replies"))
    }

    func testAVncPasswordDesktopFailsClosed() async throws {
        let (client, transport) = try client()
        // Greeting, one security type (VncAuth), and no SecurityResult: the client must refuse
        // before it ever sends a type back. The offered list is in the message, so the sheet can
        // say what the desktop wanted.
        transport.push(Data("RFB 003.008\n".utf8) + Data([1, 2]))
        let error = await assertThrowsAsync { try await client.connect() }
        guard case let RFBError.security(types)? = error as? RFBError else {
            return XCTFail("expected a security refusal, got \(String(describing: error))")
        }
        XCTAssertEqual(types, [2])
        XCTAssertTrue((error as? RFBError)?.description.contains("VNC password") == true)
        XCTAssertEqual(
            transport.sent, Data("RFB 003.008\n".utf8),
            "only the version answer: no security type goes to a desktop the client won't talk to")
    }

    func testARfb33DesktopFailsClosed() async throws {
        let (client, transport) = try client()
        transport.push(Data("RFB 003.003\n".utf8))
        let error = await assertThrowsAsync { try await client.connect() }
        guard case let RFBError.version(version)? = error as? RFBError else {
            return XCTFail("expected a version refusal, got \(String(describing: error))")
        }
        XCTAssertEqual(version, "003.003")
    }

    func testANonzeroSecurityResultFailsClosed() async throws {
        let (client, transport) = try client()
        transport.push(Data("RFB 003.008\n".utf8) + Data([1, 1]) + Data([0, 0, 0, 2]))
        let error = await assertThrowsAsync { try await client.connect() }
        guard case let RFBError.securityResult(code)? = error as? RFBError else {
            return XCTFail("expected a SecurityResult refusal, got \(String(describing: error))")
        }
        XCTAssertEqual(code, 2)
    }

    // MARK: - framebuffer updates

    /// Recorded from a real Xtigervnc (64x32, `-SecurityTypes None -localhost=1`, nothing drawn):
    /// the client's own handshake bytes got this full Raw update back, and a blank root is black.
    func testARealXvncRawUpdatePaintsItsBlackRoot() async throws {
        let (client, transport) = try client()
        transport.push(try Fixture.data("handshake"))
        _ = try await client.connect()
        transport.push(try Fixture.data("update-raw-real-black"))
        let message = try await client.readMessage()
        guard case let .framebufferUpdate(rects) = message else {
            return XCTFail("expected a framebuffer update, got \(message)")
        }
        XCTAssertEqual(rects, [Framebuffer.Rect(x: 0, y: 0, width: Self.width, height: Self.height)])
        client.withFramebuffer { screen in
            XCTAssertEqual(screen.pixel(x: 0, y: 0), screen.pixel(x: 63, y: 31))
            XCTAssertEqual(screen.pixel(x: 0, y: 0), screen.pixel(x: 17, y: 5))
        }
    }

    func testRawUpdatePaintsThePixels() async throws {
        let (client, transport) = try client()
        transport.push(try Fixture.data("handshake"))
        _ = try await client.connect()
        transport.push(try Fixture.data("TEMPORARY-update-raw"))

        let message = try await client.readMessage()
        guard case let .framebufferUpdate(rects) = message else {
            return XCTFail("expected a framebuffer update, got \(message)")
        }
        XCTAssertEqual(rects, [Framebuffer.Rect(x: 0, y: 0, width: Self.width, height: Self.height)])
        client.withFramebuffer { screen in
            XCTAssertEqual(screen.width, Self.width)
            XCTAssertEqual(screen.height, Self.height)
            XCTAssertEqual(screen.pixel(x: 0, y: 0), colour(x: 0, y: 0))
            XCTAssertEqual(screen.pixel(x: 63, y: 31), colour(x: 63, y: 31))
            XCTAssertEqual(screen.pixel(x: 17, y: 5), colour(x: 17, y: 5))
        }
        // The update is answered with one incremental request for the whole screen.
        XCTAssertEqual(
            transport.sentChunks.count, 7,
            "the handshake's six (version, security, ClientInit, pixel format, encodings, request), then the update's answer")
    }

    func testCopyRectMovesPixels() async throws {
        let (client, transport) = try client()
        transport.push(try Fixture.data("handshake"))
        _ = try await client.connect()
        transport.push(try Fixture.data("TEMPORARY-update-raw"))
        _ = try await client.readMessage()
        transport.push(try Fixture.data("TEMPORARY-update-copyrect"))
        _ = try await client.readMessage()

        client.withFramebuffer { screen in
            // The left half now holds what the right half held; the small Raw rect at (28, 12)
            // painted over both.
            XCTAssertEqual(screen.pixel(x: 0, y: 0), colour(x: 32, y: 0))
            XCTAssertEqual(screen.pixel(x: 31, y: 31), colour(x: 63, y: 31))
            XCTAssertEqual(screen.pixel(x: 28, y: 12), colour(x: 28, y: 12))
            // The right half was untouched by the copy.
            XCTAssertEqual(screen.pixel(x: 40, y: 20), colour(x: 40, y: 20))
        }
    }

    func testAnEncodingItDidNotAskForIsADesync() async throws {
        let (client, transport) = try client()
        transport.push(try Fixture.data("handshake"))
        _ = try await client.connect()
        // One 1×1 rect with Hextile's encoding (5), which this client never asks for. ZRLE (16) is
        // asked for now, so it is the wrong witness for this rule.
        let update = Data([0, 0]) + Data([0, 1]) + Data([0, 0, 0, 0, 0, 1, 0, 1]) + Data([0, 0, 0, 5])
        transport.push(update)
        let error = await assertThrowsAsync { try await client.readMessage() }
        guard case let RFBError.unexpected(what)? = error as? RFBError else {
            return XCTFail("expected a desync, got \(String(describing: error))")
        }
        XCTAssertTrue(what.contains("5"))
    }

    func testServerCutTextIsDecodedAndCapped() async throws {
        let (client, transport) = try client()
        transport.push(try Fixture.data("handshake"))
        _ = try await client.connect()
        transport.push(try Fixture.data("TEMPORARY-cut-text"))
        let message = try await client.readMessage()
        XCTAssertEqual(message, .serverCutText("hello"))
    }

    /// QEMU answers the Extended Clipboard encoding with its caps: length -8 (two's complement), then
    /// flags and one size. Clearing the sign bit instead of negating read that as 2 GB and closed.
    func testExtendedClipboardCapsWithANegativeLengthAreRead() async throws {
        let (client, transport) = try client()
        transport.push(try Fixture.data("handshake"))
        _ = try await client.connect()
        transport.push(Data([3, 0, 0, 0, 0xFF, 0xFF, 0xFF, 0xF8, 0x1F, 0, 0, 1, 0, 0, 0, 0]))
        _ = try await client.readMessage()
        XCTAssertEqual(client.clipboardServerActions & ExtendedClipboard.actionProvide, ExtendedClipboard.actionProvide)
        // The stream is still in step: the next message reads normally.
        transport.push(try Fixture.data("TEMPORARY-cut-text"))
        let next = try await client.readMessage()
        XCTAssertEqual(next, .serverCutText("hello"))
    }

    func testAnOversizedExtendedCutTextIsStillRefused() async throws {
        let (client, transport) = try client()
        transport.push(try Fixture.data("handshake"))
        _ = try await client.connect()
        transport.push(Data([3, 0, 0, 0, 0x80, 0, 0, 0]))
        _ = await assertThrowsAsync { try await client.readMessage() }
    }

    // MARK: - a hostile display (review round 1: P2 1 and P3 4)

    /// One rect of an update: x, y, width, height and an encoding.
    func update(rects: [(Int, Int, Int, Int, Int32)]) -> Data {
        var data = Data([0, 0])
        data.appendBigEndian(UInt16(rects.count))
        for (x, y, width, height, encoding) in rects {
            data.appendBigEndian(UInt16(clamping: x))
            data.appendBigEndian(UInt16(clamping: y))
            data.appendBigEndian(UInt16(clamping: width))
            data.appendBigEndian(UInt16(clamping: height))
            data.appendBigEndian(UInt32(bitPattern: encoding))
        }
        return data
    }

    /// The display goes away right after the header, so a client that tries to read bytes it was
    /// never sent fails with `.closed` instead of hanging the test: the assertions below can then
    /// say it was refused *before* the read (a protocol error), which is the whole point.
    func refusalAfter(_ push: (ReplayTransport) throws -> Void) async throws
        -> (RFBError?, ReplayTransport)
    {
        let (client, transport) = try client()
        transport.push(try Fixture.data("handshake"))
        _ = try await client.connect()
        try push(transport)
        transport.close()
        let error = await assertThrowsAsync { try await client.readMessage() }
        return (error as? RFBError, transport)
    }

    func testAHostileRawRectIsRefusedBeforeItsBytesAreRead() async throws {
        // 65535×65535×4 bytes is 17 GB: a display that asks for it is not one to draw, and the
        // client must not allocate (or read) a byte of it.
        let (error, _) = try await refusalAfter { transport in
            transport.push(self.update(rects: [(0, 0, 65_535, 65_535, 0)]))
        }
        guard case let .protocolError(what)? = error else {
            return XCTFail("expected a refusal before the read, got \(String(describing: error))")
        }
        XCTAssertTrue(what.contains("65535×65535"), what)
        XCTAssertTrue(what.contains("64×32"), what)
    }

    func testARectThatRunsPastTheEdgeIsRefusedNotClipped() async throws {
        let (error, _) = try await refusalAfter { transport in
            transport.push(self.update(rects: [(60, 0, 8, 8, 0)]))
        }
        guard case let .protocolError(what)? = error else {
            return XCTFail("expected a refusal, got \(String(describing: error))")
        }
        XCTAssertTrue(what.contains("8×8 rect at 60,0"), what)
    }

    func testACopyRectWithItsSourceOffTheScreenIsRefused() async throws {
        let (error, _) = try await refusalAfter { transport in
            // The destination is fine (8×8 at 0,0); the source starts at 64 — one past the edge.
            transport.push(self.update(rects: [(0, 0, 8, 8, 1)]) + Data([0, 64, 0, 0]))
        }
        guard case let .protocolError(what)? = error else {
            return XCTFail("expected a refusal, got \(String(describing: error))")
        }
        XCTAssertTrue(what.contains("copy from 64,0"), what)
    }

    func testAnOverLongDesktopNameIsRefusedAndLeavesNothingBehind() async throws {
        // Greeting, None, SecurityResult 0, ClientInit, then a ServerInit whose name claims to be
        // 100 KiB: refused, not cut to 4 KiB (the rest would desync every later message).
        let (client, transport) = try client()
        var bytes = Data("RFB 003.008\n".utf8) + Data([1, 1, 0, 0, 0, 0])
        bytes.appendBigEndian(UInt16(Self.width))
        bytes.appendBigEndian(UInt16(Self.height))
        bytes.append(Data(repeating: 0, count: 16)) // the server's pixel format
        bytes.appendBigEndian(UInt32(100 * 1024)) // the name's length
        transport.push(bytes)
        transport.close()
        let error = await assertThrowsAsync { try await client.connect() }
        guard case let .protocolError(what)? = error as? RFBError else {
            return XCTFail("expected a refusal, got \(String(describing: error))")
        }
        XCTAssertTrue(what.contains("desktop name"), what)
        XCTAssertNil(client.server, "a refused ServerInit is no server at all")
    }

    func testAnOverLongCutTextIsRefusedAndLeavesNothingBehind() async throws {
        let (error, _) = try await refusalAfter { transport in
            // ServerCutText, padding, and a length of 4 GiB: refused before any of it is read.
            transport.push(Data([3, 0, 0, 0, 0xFF, 0xFF, 0xFF, 0xFF]))
        }
        guard case let .protocolError(what)? = error else {
            return XCTFail("expected a refusal, got \(String(describing: error))")
        }
        XCTAssertTrue(what.contains("cut text"), what)
    }

    func testAByteCountOverTheReadCapIsRefused() async throws {
        // The ceiling under the rect checks: nothing may ask ByteReader for more than a whole
        // maxWidth×maxHeight Raw frame, whatever the caller.
        XCTAssertEqual(RFB.maxRead, 4096 * 4096 * 4)
        let transport = ReplayTransport()
        let reader = ByteReader(transport)
        var copy = reader
        let error = await assertThrowsAsync { _ = try await copy.read(RFB.maxRead + 1) }
        guard case let .protocolError(what)? = error as? RFBError else {
            return XCTFail("expected a refusal, got \(String(describing: error))")
        }
        XCTAssertTrue(what.contains("byte read"), what)
    }

    // MARK: - one request outstanding

    func testASecondUpdateRequestCoalescesIntoThePendingOne() async throws {
        let (client, transport) = try client()
        transport.push(try Fixture.data("handshake"))
        _ = try await client.connect()
        // The handshake's full request is still outstanding: interest that arrives now is
        // remembered, not queued behind it.
        let before = transport.sentChunks.count
        try client.requestUpdate(x: 0, y: 0, width: 8, height: 8)
        try client.requestUpdate(x: 56, y: 24, width: 8, height: 8)
        XCTAssertEqual(transport.sentChunks.count, before, "nothing may be sent while one is outstanding")

        transport.push(try Fixture.data("TEMPORARY-update-raw"))
        _ = try await client.readMessage()
        let requests = transport.sentChunks.dropFirst(before)
        XCTAssertEqual(requests.count, 1, "the union goes out as the next one request, and only one")
        let last = try XCTUnwrap(requests.last)
        XCTAssertEqual(last.count, 10)
        // The union of the two areas: (0,0)-(64,32) because the second touched the far corner.
        XCTAssertEqual([UInt8](last.suffix(8)), [0, 0, 0, 0, 0, 64, 0, 32])
    }

    // MARK: - input

    func testPointerAndKeyEncoders() throws {
        let (client, transport) = try client()
        try client.pointer(x: 400, y: 300, buttons: 1)
        try client.pointer(x: 400, y: 300, buttons: 0)
        try client.key(Keysyms.return, down: true)
        try client.key(Keysyms.return, down: false)

        XCTAssertEqual(
            Array(transport.sent),
            [
                5, 1, 0x01, 0x90, 0x01, 0x2C,
                5, 0, 0x01, 0x90, 0x01, 0x2C,
                4, 1, 0, 0, 0x00, 0x00, 0xFF, 0x0D,
                4, 0, 0, 0, 0x00, 0x00, 0xFF, 0x0D
            ])
    }

    func testTypingSendsPairedKeyEvents() throws {
        let (client, transport) = try client()
        try client.type("Hi!")
        XCTAssertEqual(
            Array(transport.sent),
            [
                4, 1, 0, 0, 0x00, 0x00, 0x00, 0x48,
                4, 0, 0, 0, 0x00, 0x00, 0x00, 0x48,
                4, 1, 0, 0, 0x00, 0x00, 0x00, 0x69,
                4, 0, 0, 0, 0x00, 0x00, 0x00, 0x69,
                4, 1, 0, 0, 0x00, 0x00, 0x00, 0x21,
                4, 0, 0, 0, 0x00, 0x00, 0x00, 0x21
            ])
    }

    // MARK: - the clipboard (Part 3 Phase 3.5)

    /// ClientCutText (§7.5.6): message type 6, three padding bytes, a U32 byte count, Latin-1 text.
    func testClientCutTextIsTheWireMessage() throws {
        let (client, transport) = try client()
        try client.clientCutText("hello")
        XCTAssertEqual(Array(transport.sent), [6, 0, 0, 0, 0, 0, 0, 5] + Array("hello".utf8))
    }

    /// Latin-1 is all the wire carries: a scalar outside it is one `?`, so the count is the number
    /// of bytes sent and nothing desyncs.
    func testClientCutTextReplacesWhatLatin1CannotCarry() throws {
        let (client, transport) = try client()
        try client.clientCutText("aé😀€")
        XCTAssertEqual(Array(transport.sent), [6, 0, 0, 0, 0, 0, 0, 4, 0x61, 0xE9, 0x3F, 0x3F])
    }

    /// A paste longer than the cap is cut to it, never sent longer: the bytes past the cap would be
    /// read as the next message. A scalar outside Latin-1 is one byte, cap or not.
    func testClientCutTextNeverExceedsTheCap() throws {
        XCTAssertEqual(RFB.maxCutText, 8192)
        let (client, transport) = try client()
        try client.clientCutText(String(repeating: "a", count: RFB.maxCutText + 100))
        let sent = Array(transport.sent)
        XCTAssertEqual(sent.count, 8 + RFB.maxCutText)
        XCTAssertEqual([UInt8](sent[4..<8]), [0, 0, 0x20, 0x00])
        XCTAssertEqual(
            RFBClient.cutTextBytes(String(repeating: "😀", count: RFB.maxCutText + 1)).count,
            RFB.maxCutText)
    }

    func testATransportThatClosedStopsTheClient() async throws {
        let (client, transport) = try client()
        transport.push(try Fixture.data("handshake"))
        _ = try await client.connect()
        client.close()
        XCTAssertTrue(client.isClosed)
        XCTAssertTrue(transport.isClosed)
        let closed = await assertThrowsAsync { try client.requestFullUpdate() }
        XCTAssertEqual(closed as? RFBError, .closed)
    }
}

/// XCTest has no async assertion that returns the error, and the fixtures need the value.
func assertThrowsAsync(
    file: StaticString = #filePath, line: UInt = #line,
    _ body: () async throws -> Void
) async -> Error? {
    do {
        try await body()
        XCTFail("expected a throw", file: file, line: line)
        return nil
    } catch {
        return error
    }
}
