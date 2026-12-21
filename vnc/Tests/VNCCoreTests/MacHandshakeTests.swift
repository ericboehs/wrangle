// Vendored from botsun ios/Packages/BotsunVNC @ 316b457e; local changes are marked "wrangle:".
// wrangle: vendored into the VNCCore test target.
import CommonCrypto
import CryptoKit
import Foundation
import XCTest

@testable import VNCCore

/// The handshake's choice of security type, and type 30 end to end against a scripted Mac
/// (docs/plans/mac-screen.md). A desk (no credentials) is unchanged: None or nothing. A Mac login
/// picks Apple DH, never the VNC password.
final class MacHandshakeTests: XCTestCase {
    static let greeting = Data("RFB 003.889\n".utf8)

    /// The ServerInit from the desk fixture (64x32, "xvnc"), after its greeting and security bytes.
    static func serverInit(width: Int = 64, height: Int = 32) throws -> Data {
        guard let url = Bundle.module.url(forResource: "handshake", withExtension: "bin", subdirectory: "Fixtures")
        else { throw XCTSkip("missing fixture handshake.bin") }
        var bytes = try Data(contentsOf: url).dropFirst(12 + 2 + 4)
        bytes.replaceSubrange(
            bytes.startIndex..<bytes.startIndex + 4,
            with: Data([UInt8(width >> 8), UInt8(width & 0xFF), UInt8(height >> 8), UInt8(height & 0xFF)]))
        return Data(bytes)
    }

    /// What screensharingd sends after the client picks 30: g, the key length, p, then Ys.
    static var challengeBytes: Data {
        var data = Data()
        data.appendBigEndian(UInt16(5))
        data.appendBigEndian(UInt16(512))
        data.append(contentsOf: AppleDHTests.prime)
        data.append(contentsOf: AppleDHTests.serverKey)
        return data
    }

    static let login = RFBClient.Credentials(username: "eric", password: "hunter2 pass")

    func testTheChoice() {
        let choose = { RFBClient.chooseSecurity($0, hasCredentials: $1) }
        XCTAssertEqual(choose([30], true), 30)
        XCTAssertEqual(choose([30, 2], true), 30)
        XCTAssertEqual(choose([30, 33, 36, 35], true), 30, "e14's list")
        XCTAssertNil(choose([2], true), "the VNC password is never chosen")
        XCTAssertNil(choose([33, 35, 36], true))
        XCTAssertEqual(choose([1, 30], true), 1, "None wins: a desk's handshake is unchanged")
        XCTAssertEqual(choose([30, 1], false), 1)
        XCTAssertNil(choose([30], false), "no login, no Apple DH")
        XCTAssertNil(choose([30, 2], false))

        // Nightly 2026-11-23, P1: the Mac's screen never takes None.
        XCTAssertEqual(RFBClient.chooseSecurity([1, 30], hasCredentials: true, allowsNone: false), 30)
        XCTAssertNil(RFBClient.chooseSecurity([1], hasCredentials: true, allowsNone: false))
        XCTAssertFalse(RFBClient.Limits.mac.allowsNone)
        XCTAssertTrue(RFBClient.Limits.desk.allowsNone)
    }

    /// A listener on 5900 offering only None is no screensharingd: refused, and the login never
    /// leaves the phone (nightly 2026-11-23, P1).
    func testAMacRefusesAServerOfferingOnlyNone() async throws {
        let transport = ReplayTransport()
        transport.push(Self.greeting + Data([1, 1]) + Data([0, 0, 0, 0]) + (try Self.serverInit()))
        let client = RFBClient(transport: transport, credentials: Self.login, limits: .mac)
        let error = await assertThrowsAsync { try await client.connect() }
        XCTAssertEqual(error as? RFBError, .security([1]))
        XCTAssertEqual(transport.sent, Data("RFB 003.008\n".utf8))
    }

    func testTheMacVMTakesOnlyALoneNone() {
        let vm = RFBClient.Limits.macVM
        let choose = { RFBClient.chooseSecurity($0, hasCredentials: $1, allowsNone: vm.allowsNone, noneOnly: vm.noneOnly) }
        XCTAssertEqual(choose([1], false), 1)
        XCTAssertNil(choose([1, 30], false))
        XCTAssertNil(choose([30, 1], false))
        XCTAssertNil(choose([2], false))
        XCTAssertNil(choose([30], false))
        XCTAssertNil(choose([1], true))
        XCTAssertNil(RFBClient.chooseSecurity([1], hasCredentials: false, allowsNone: false, noneOnly: true))
        XCTAssertFalse(RFBClient.Limits.mac.noneOnly)
        XCTAssertFalse(RFBClient.Limits.desk.noneOnly)
        XCTAssertEqual(vm.maxArea, RFBClient.Limits.mac.maxArea)
    }

    func testTheMacVMConsoleConnectsWithNone() async throws {
        let transport = ReplayTransport()
        transport.push(Data("RFB 003.008\n".utf8) + Data([1, 1]) + Data([0, 0, 0, 0]) + (try Self.serverInit(width: 1920, height: 1080)))
        let client = RFBClient(transport: transport, limits: .macVM)
        let server = try await client.connect()
        XCTAssertEqual(server.width, 1920)
        XCTAssertEqual(transport.sent[12], 1)
        XCTAssertEqual(transport.sent[13], 1)
    }

    func testTheMacVMRefusesAnythingButALoneNone() async throws {
        for offer: [UInt8] in [[1, 30], [30], [2], [1, 2]] {
            let transport = ReplayTransport()
            transport.push(Self.greeting + Data([UInt8(offer.count)] + offer) + Data([0, 0, 0, 0]) + (try Self.serverInit()))
            let client = RFBClient(transport: transport, limits: .macVM)
            let error = await assertThrowsAsync { try await client.connect() }
            XCTAssertEqual(error as? RFBError, .security(offer))
            XCTAssertEqual(transport.sent, Data("RFB 003.008\n".utf8))
        }
    }

    func testE14StillRefusesALoneNoneWithoutALogin() async throws {
        let transport = ReplayTransport()
        transport.push(Self.greeting + Data([1, 1]) + Data([0, 0, 0, 0]) + (try Self.serverInit()))
        let client = RFBClient(transport: transport, limits: .mac)
        let error = await assertThrowsAsync { try await client.connect() }
        XCTAssertEqual(error as? RFBError, .security([1]))
    }

    func testAMacOfferingNoneAndAppleDHGetsTheLogin() async throws {
        let transport = ReplayTransport()
        transport.push(Self.greeting + Data([2, 1, 30]) + Self.challengeBytes + Data([0, 0, 0, 0]) + (try Self.serverInit()))
        let client = RFBClient(transport: transport, credentials: Self.login, limits: .mac)
        _ = try await client.connect()
        XCTAssertEqual(transport.sent[12], 30)
    }

    func testTheMacAreaIsCapped() async throws {
        XCTAssertTrue(RFBClient.Limits.mac.fits(width: 8192, height: 4608))
        XCTAssertTrue(RFBClient.Limits.mac.fits(width: 4608, height: 8192))
        XCTAssertTrue(RFBClient.Limits.mac.fits(width: 9168, height: 4269))
        XCTAssertTrue(RFBClient.Limits.mac.fits(width: 16384, height: 1))
        XCTAssertFalse(RFBClient.Limits.mac.fits(width: 16385, height: 1))
        XCTAssertTrue(RFBClient.Limits.mac.fits(width: 3 * 5120, height: 2880))
        XCTAssertFalse(RFBClient.Limits.mac.fits(width: 3 * 5120, height: 2881))
        XCTAssertFalse(RFBClient.Limits.mac.fits(width: 8192, height: 8192))
        XCTAssertTrue(RFBClient.Limits.desk.fits(width: 4096, height: 4096))
        XCTAssertFalse(RFBClient.Limits.desk.fits(width: 4096, height: 4097))
        XCTAssertFalse(RFBClient.Limits.desk.fits(width: 5120, height: 1600))
        XCTAssertEqual(RFBClient.Limits.desk.capped(availableMemory: 1), RFBClient.Limits.desk)
        XCTAssertEqual(RFBClient.Limits.mac.capped(availableMemory: nil), RFBClient.Limits.mac)
        XCTAssertEqual(
            RFBClient.Limits.mac.capped(availableMemory: 4 * 1024 * 1024 * 1024).maxArea, RFB.macMaxArea)
        XCTAssertLessThan(
            RFBClient.Limits.mac.capped(availableMemory: 512 * 1024 * 1024).maxArea, 9168 * 4269)
        XCTAssertEqual(RFBClient.Limits.mac.capped(availableMemory: 0).maxArea, 0)
        XCTAssertFalse(RFBClient.Limits.mac.capped(availableMemory: 0).fits(width: 64, height: 32))

        let transport = ReplayTransport()
        transport.push(
            Self.greeting + Data([1, 30]) + Self.challengeBytes + Data([0, 0, 0, 0]) + (try Self.serverInit(width: 8192, height: 8192)))
        let client = RFBClient(transport: transport, credentials: Self.login, limits: .mac, availableMemory: nil)
        let error = await assertThrowsAsync { try await client.connect() }
        guard case let .desktopTooBig(width, height, true)? = error as? RFBError else {
            return XCTFail("expected a refusal, got \(String(describing: error))")
        }
        XCTAssertEqual([width, height], [8192, 8192])
        let message = (error as? RFBError)?.description ?? ""
        XCTAssertTrue(message.contains("8192×8192"), message)
        XCTAssertTrue(message.contains("Turn off a display or mirror it"), message)
        XCTAssertFalse(message.contains("could not read"), message)
    }

    func testASingleUpdatePaintsTheCombinedThreeDisplayDesktop() async throws {
        let width = 9168, height = 4269
        let transport = ReplayTransport()
        transport.push(
            Self.greeting + Data([1, 30]) + Self.challengeBytes + Data([0, 0, 0, 0])
                + (try Self.serverInit(width: width, height: height)))
        let client = RFBClient(transport: transport, credentials: Self.login, limits: .mac, availableMemory: nil)
        let server = try await client.connect()
        XCTAssertEqual(server.width, width)
        XCTAssertEqual(server.height, height)
        XCTAssertEqual(client.server?.width, width)
        XCTAssertEqual(client.server?.height, height)
        client.withFramebuffer { screen in
            XCTAssertEqual(screen.width, width)
            XCTAssertEqual(screen.height, height)
        }

        var update = Data([0, 0, 0, 1])
        update.appendBigEndian(UInt16(width - 2))
        update.appendBigEndian(UInt16(height - 2))
        update.appendBigEndian(UInt16(2))
        update.appendBigEndian(UInt16(2))
        update.appendBigEndian(UInt32(0))
        for _ in 0..<4 { update.append(Data([0x10, 0x20, 0x30, 0xFF])) }
        transport.push(update)
        guard case let .framebufferUpdate(rects) = try await client.readMessage() else { return XCTFail("no update") }
        XCTAssertEqual(rects, [Framebuffer.Rect(x: width - 2, y: height - 2, width: 2, height: 2)])
        client.withFramebuffer { screen in
            XCTAssertEqual(screen.pixel(x: width - 1, y: height - 1), 0xFF30_2010)
        }
    }

    func testADesktopSizeChangeToTheCombinedThreeDisplayDesktopIsTaken() async throws {
        let transport = ReplayTransport()
        transport.push(Self.greeting + Data([1, 30]) + Self.challengeBytes + Data([0, 0, 0, 0]) + (try Self.serverInit()))
        let client = RFBClient(transport: transport, credentials: Self.login, limits: .mac, availableMemory: nil)
        _ = try await client.connect()
        let width = 9168, height = 4269
        var update = Data([0, 0, 0, 1])
        update.appendBigEndian(UInt16(0))
        update.appendBigEndian(UInt16(0))
        update.appendBigEndian(UInt16(width))
        update.appendBigEndian(UInt16(height))
        update.appendBigEndian(UInt32(bitPattern: -223))
        transport.push(update)
        guard case let .framebufferUpdate(rects) = try await client.readMessage() else { return XCTFail("no update") }
        XCTAssertEqual(rects, [])
        client.withFramebuffer { screen in
            XCTAssertEqual(screen.width, width)
            XCTAssertEqual(screen.height, height)
            XCTAssertEqual(screen.pixels.count, width * height)
        }
        XCTAssertEqual(client.server?.width, width)
        XCTAssertEqual(client.server?.height, height)
        XCTAssertEqual(
            [UInt8](try XCTUnwrap(transport.sentChunks.last)),
            [3, 0, 0, 0, 0, 0, 0x23, 0xD0, 0x10, 0xAD])
    }

    func testAMacLoginEndToEnd() async throws {
        let transport = ReplayTransport()
        transport.push(Self.greeting + Data([4, 30, 33, 36, 35]) + Self.challengeBytes + Data([0, 0, 0, 0]) + (try Self.serverInit()))
        let client = RFBClient(transport: transport, credentials: Self.login, limits: .mac)
        let server = try await client.connect()
        XCTAssertEqual(server.width, 64)

        let sent = [UInt8](transport.sent)
        XCTAssertEqual(Array(sent[0..<12]), Array("RFB 003.008\n".utf8))
        XCTAssertEqual(sent[12], 30, "Apple DH chosen")
        let block = Array(sent[13..<141])
        let clientKey = Array(sent[141..<653])
        XCTAssertEqual(sent[653], 1, "ClientInit (shared) right after the login")

        // Play the Mac: its private key is 0x22 x 64, so the shared secret is Yc^y mod p. The
        // block must open to the login under MD5 of it.
        let field = try XCTUnwrap(Montgomery(modulus: AppleDHTests.prime))
        let shared = field.pow(clientKey, [UInt8](repeating: 0x22, count: 64))
        let key = Array(Insecure.MD5.hash(data: shared))
        let plain = try Self.aesDecrypt(key: key, block: block)
        XCTAssertEqual(Array(plain[0..<5]), Array("eric\0".utf8))
        XCTAssertEqual(Array(plain[64..<77]), Array("hunter2 pass\0".utf8))
    }

    func testAMacLoginWithAVncPasswordAlsoOfferedPicks30() async throws {
        let transport = ReplayTransport()
        transport.push(Self.greeting + Data([2, 30, 2]) + Self.challengeBytes + Data([0, 0, 0, 0]) + (try Self.serverInit()))
        let client = RFBClient(transport: transport, credentials: Self.login, limits: .mac)
        _ = try await client.connect()
        XCTAssertEqual(transport.sent[12], 30)
    }

    func testOnlyAVncPasswordIsRefusedEvenWithALogin() async throws {
        let transport = ReplayTransport()
        transport.push(Self.greeting + Data([1, 2]))
        let client = RFBClient(transport: transport, credentials: Self.login, limits: .mac)
        let error = await assertThrowsAsync { try await client.connect() }
        XCTAssertEqual(error as? RFBError, .security([2]))
        XCTAssertEqual(transport.sent, Data("RFB 003.008\n".utf8), "no type and no login sent")
    }

    func testADeskWithoutALoginRefusesAMac() async throws {
        let transport = ReplayTransport()
        transport.push(Self.greeting + Data([4, 30, 33, 36, 35]))
        let client = RFBClient(transport: transport)
        let error = await assertThrowsAsync { try await client.connect() }
        XCTAssertEqual(error as? RFBError, .security([30, 33, 36, 35]))
        XCTAssertEqual(transport.sent, Data("RFB 003.008\n".utf8))
    }

    func testNoneStillWinsWithALogin() async throws {
        let transport = ReplayTransport()
        transport.push(Data("RFB 003.008\n".utf8) + Data([2, 1, 30]) + Data([0, 0, 0, 0]) + (try Self.serverInit()))
        let client = RFBClient(transport: transport, credentials: Self.login)
        _ = try await client.connect()
        XCTAssertEqual(transport.sent[12], 1)
        XCTAssertEqual(transport.sent[13], 1, "ClientInit straight after: no login bytes")
    }

    func testAWrongPasswordCarriesTheMacsReason() async throws {
        let reason = "Authentication failed"
        var refusal = Data([0, 0, 0, 1])
        refusal.appendBigEndian(UInt32(reason.utf8.count))
        refusal.append(Data(reason.utf8))
        let transport = ReplayTransport()
        transport.push(Self.greeting + Data([1, 30]) + Self.challengeBytes + refusal)
        let client = RFBClient(transport: transport, credentials: Self.login, limits: .mac)
        let error = await assertThrowsAsync { try await client.connect() }
        XCTAssertEqual(error as? RFBError, .authFailed(reason))
        XCTAssertTrue((error as? RFBError)?.description.contains("Wrong Mac user name or password") == true)
        XCTAssertTrue((error as? RFBError)?.description.contains(reason) == true)
    }

    func testAKeyLengthOutOfRangeIsRefusedBeforeThePrimeIsRead() async throws {
        let transport = ReplayTransport()
        var challenge = Data()
        challenge.appendBigEndian(UInt16(5))
        challenge.appendBigEndian(UInt16(4096))
        transport.push(Self.greeting + Data([1, 30]) + challenge)
        transport.close()
        let client = RFBClient(transport: transport, credentials: Self.login, limits: .mac)
        let error = await assertThrowsAsync { try await client.connect() }
        guard case let .protocolError(what)? = error as? RFBError else {
            return XCTFail("expected a refusal, got \(String(describing: error))")
        }
        XCTAssertTrue(what.contains("4096-byte Apple DH key"), what)
        XCTAssertEqual(transport.sent.count, 13, "no login bytes went out")
    }

    func testALoginTooLongForTheFieldIsRefused() async throws {
        let transport = ReplayTransport()
        transport.push(Self.greeting + Data([1, 30]) + Self.challengeBytes)
        let login = RFBClient.Credentials(username: String(repeating: "u", count: 64), password: "p")
        let client = RFBClient(transport: transport, credentials: login, limits: .mac)
        let error = await assertThrowsAsync { try await client.connect() }
        XCTAssertEqual(error as? RFBError, .credentialTooLong)
        XCTAssertEqual(transport.sent.count, 13)
    }

    func testTheMacLimitsAllowTwoRetinaScreensADeskDoesNot() async throws {
        let wide = try Self.serverInit(width: 5120, height: 1600)
        let mac = ReplayTransport()
        mac.push(Self.greeting + Data([1, 30]) + Self.challengeBytes + Data([0, 0, 0, 0]) + wide)
        let server = try await RFBClient(transport: mac, credentials: Self.login, limits: .mac).connect()
        XCTAssertEqual(server.width, 5120)

        let desk = ReplayTransport()
        desk.push(Data("RFB 003.008\n".utf8) + Data([1, 1, 0, 0, 0, 0]) + wide)
        let error = await assertThrowsAsync { try await RFBClient(transport: desk).connect() }
        guard case let .desktopTooBig(width, height, false)? = error as? RFBError else {
            return XCTFail("expected a refusal, got \(String(describing: error))")
        }
        XCTAssertEqual([width, height], [5120, 1600])
        XCTAssertTrue(String(describing: error).contains("larger than Botsun can show for a desk"))
        XCTAssertFalse(String(describing: error).contains("Turn off a display"))
        XCTAssertTrue((error as? RFBError)?.description.contains("5120×1600") == true, String(describing: error))
    }

    /// A Raw rect larger than one read (8192 x 2049 x 4 bytes is just over `RFB.maxRead`) lands in
    /// row bands, every row in place.
    func testARawRectLargerThanOneReadLandsInBands() async throws {
        let width = 8192, height = 2049
        let transport = ReplayTransport()
        transport.push(
            Self.greeting + Data([1, 30]) + Self.challengeBytes + Data([0, 0, 0, 0]) + (try Self.serverInit(width: width, height: height)))
        let client = RFBClient(transport: transport, credentials: Self.login, limits: .mac)
        _ = try await client.connect()

        var update = Data([0, 0, 0, 1, 0, 0, 0, 0])
        update.appendBigEndian(UInt16(width))
        update.appendBigEndian(UInt16(height))
        update.appendBigEndian(UInt32(0))
        XCTAssertGreaterThan(width * height * 4, RFB.maxRead)
        var pixels = Data(count: width * height * 4)
        // Each row's first pixel names its row (blue = row & 0xFF, green = row >> 8).
        for row in 0..<height {
            pixels[row * width * 4] = UInt8(row & 0xFF)
            pixels[row * width * 4 + 1] = UInt8(row >> 8)
        }
        transport.push(update + pixels)
        guard case let .framebufferUpdate(rects) = try await client.readMessage() else { return XCTFail("no update") }
        XCTAssertEqual(rects.count, 1)
        for row in [0, 1, 2047, 2048] {
            let pixel = client.withFramebuffer { $0.pixels[row * width] }
            XCTAssertEqual(pixel & 0xFFFF, UInt32((row >> 8) << 8 | (row & 0xFF)), "row \(row)")
        }
    }

    static func aesDecrypt(key: [UInt8], block: [UInt8]) throws -> [UInt8] {
        var out = [UInt8](repeating: 0, count: block.count)
        var moved = 0
        let status = CCCrypt(
            CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionECBMode),
            key, kCCKeySizeAES128, nil, block, block.count, &out, out.count, &moved)
        guard status == kCCSuccess else { throw RFBError.closed }
        return out
    }
}

/// The Mac's blank echo of a whole rotated display (a recording on e14, 2026-11-23).
final class BlankEchoTests: XCTestCase {
    let display = Framebuffer.Rect(x: 3840, y: 78, width: 2880, height: 5042)

    func testADarkCopyOfThePictureJustDrawnIsSkipped() {
        XCTAssertTrue(RFBClient.isBlankEcho(display, dark: true, after: (display, false)))
    }

    func testEverythingElseIsDrawn() {
        XCTAssertFalse(RFBClient.isBlankEcho(display, dark: false, after: (display, false)), "not dark")
        XCTAssertFalse(RFBClient.isBlankEcho(display, dark: true, after: (display, true)), "a second dark one: really black")
        XCTAssertFalse(RFBClient.isBlankEcho(display, dark: true, after: nil), "nothing before it")
        let other = Framebuffer.Rect(x: 0, y: 351, width: 3840, height: 2160)
        XCTAssertFalse(RFBClient.isBlankEcho(display, dark: true, after: (other, false)), "another rect before it")
        let menu = Framebuffer.Rect(x: 10, y: 10, width: 300, height: 200)
        XCTAssertFalse(RFBClient.isBlankEcho(menu, dark: true, after: (menu, false)), "small: always drawn")
    }
}

/// Review 2026-11-23: input before the login is done, and a hostile update's work.
final class StreamGuardTests: XCTestCase {
    func testInputBeforeServerInitIsDropped() async throws {
        let transport = ReplayTransport()
        let client = RFBClient(transport: transport, credentials: MacHandshakeTests.login, limits: .mac)
        try client.pointer(x: 1, y: 1, buttons: 1)
        try client.key(0x61, down: true)
        try client.clientCutText("x")
        XCTAssertEqual(transport.sent, Data(), "nothing before the handshake")
        transport.push(
            MacHandshakeTests.greeting + Data([1, 30]) + MacHandshakeTests.challengeBytes + Data([0, 0, 0, 0])
                + (try MacHandshakeTests.serverInit()))
        _ = try await client.connect()
        let before = transport.sent.count
        try client.pointer(x: 1, y: 1, buttons: 1)
        XCTAssertEqual(transport.sent.count, before + 6, "and sent after it")
    }

    func testAnUpdateOfManyFullScreenCopiesIsRefused() async throws {
        let transport = ReplayTransport()
        transport.push(
            MacHandshakeTests.greeting + Data([1, 30]) + MacHandshakeTests.challengeBytes + Data([0, 0, 0, 0])
                + (try MacHandshakeTests.serverInit()))
        let client = RFBClient(transport: transport, credentials: MacHandshakeTests.login, limits: .mac)
        _ = try await client.connect()
        var update = Data([0, 0])
        update.appendBigEndian(UInt16(10))
        for _ in 0..<10 {
            update.appendBigEndian(UInt16(0)); update.appendBigEndian(UInt16(0))
            update.appendBigEndian(UInt16(64)); update.appendBigEndian(UInt16(32))
            update.appendBigEndian(UInt32(1))
            update.appendBigEndian(UInt16(0)); update.appendBigEndian(UInt16(0))
        }
        transport.push(update)
        transport.close()
        let error = await assertThrowsAsync { try await client.readMessage() }
        guard case let .protocolError(what)? = error as? RFBError else {
            return XCTFail("expected a refusal, got \(String(describing: error))")
        }
        XCTAssertTrue(what.contains("10 rects"), what)
    }

    func testCopyRectOverlapsBothWays() {
        var screen = Framebuffer(width: 4, height: 4)
        for y in 0..<4 { for x in 0..<4 { screen.set(x: x, y: y, color: UInt32(y * 4 + x)) } }
        var down = screen
        down.copyRect(x: 0, y: 1, width: 4, height: 3, srcX: 0, srcY: 0)
        XCTAssertEqual((0..<4).map { down.pixel(x: 1, y: $0)! & 0xFF }, [1, 1, 5, 9], "shifted down a row")
        var right = screen
        right.copyRect(x: 1, y: 0, width: 3, height: 1, srcX: 0, srcY: 0)
        XCTAssertEqual((0..<4).map { right.pixel(x: $0, y: 0)! & 0xFF }, [0, 0, 1, 2], "shifted right")
        var up = screen
        up.copyRect(x: 0, y: 0, width: 4, height: 3, srcX: 0, srcY: 1)
        XCTAssertEqual((0..<4).map { up.pixel(x: 1, y: $0)! & 0xFF }, [5, 9, 13, 13], "shifted up a row")
        var left = screen
        left.copyRect(x: 0, y: 0, width: 3, height: 1, srcX: 1, srcY: 0)
        XCTAssertEqual((0..<4).map { left.pixel(x: $0, y: 0)! & 0xFF }, [1, 2, 3, 3], "shifted left")
    }
}
