import Foundation
import XCTest

@testable import VNCCore

/// VNC password authentication (type 2), against vectors computed independently with
/// `openssl enc -des-ecb -nopad -K <bit-reversed key hex> -provider legacy -provider default`.
final class VncAuthTests: XCTestCase {
    let challenge = Data((0..<16).map { UInt8($0) })

    func testDesKeyReversesBitsAndPadsToEightBytes() {
        XCTAssertEqual(VncAuth.desKey(for: "secret12"), [0xCE, 0xA6, 0xC6, 0x4E, 0xA6, 0x2E, 0x8C, 0x4C])
        XCTAssertEqual(VncAuth.desKey(for: "abc"), [0x86, 0x46, 0xC6, 0, 0, 0, 0, 0])
        XCTAssertEqual(VncAuth.desKey(for: "more-than-8-bytes"), VncAuth.desKey(for: "more-tha"))
    }

    func testResponseMatchesOpenSSLForAnEightBytePassword() throws {
        let response = try VncAuth.response(password: "secret12", challenge: challenge)
        XCTAssertEqual(response.map { String(format: "%02x", $0) }.joined(), "adcd997f8e16fee575e973f93c2b62b4")
    }

    func testResponseMatchesOpenSSLForAShortPassword() throws {
        let response = try VncAuth.response(password: "abc", challenge: challenge)
        XCTAssertEqual(response.map { String(format: "%02x", $0) }.joined(), "9c22b4f2088c3465a1562c4b9d6edb04")
    }

    func testAChallengeOfTheWrongLengthIsRefused() {
        XCTAssertThrowsError(try VncAuth.response(password: "secret12", challenge: Data([1, 2, 3])))
    }

    func testChooseSecurityPrefersNoneThenAppleDHThenVncPassword() {
        let choose = { (offered: [UInt8], credentials: Bool, vnc: Bool) in
            RFBClient.chooseSecurity(offered, hasCredentials: credentials, hasVncPassword: vnc)
        }
        XCTAssertEqual(choose([1, 30, 2], true, true), RFB.securityNone)
        XCTAssertEqual(choose([30, 2], true, true), RFB.securityAppleDH)
        XCTAssertEqual(choose([30, 2], false, true), RFB.securityVncAuth)
        XCTAssertEqual(choose([2], false, true), RFB.securityVncAuth)
        XCTAssertNil(choose([2], false, false))
        XCTAssertNil(choose([30, 2], false, false))
        XCTAssertNil(choose([30], false, true), "a VNC password is not an Apple login")
    }

    func testVncHandshakeSendsTheDesResponseAndAcceptsTheServer() async throws {
        let transport = ReplayTransport()
        var handshake = Data("RFB 003.008\n".utf8)
        handshake.append(contentsOf: [1, 2])
        handshake.append(challenge)
        handshake.append(contentsOf: [0, 0, 0, 0]) // SecurityResult: ok
        handshake.append(contentsOf: [0, 64, 0, 32])
        handshake.append(Data(repeating: 0, count: 16))
        handshake.appendBigEndian(UInt32(4))
        handshake.append(Data("test".utf8))
        transport.push(handshake)
        let client = RFBClient(transport: transport, vncPassword: "secret12")
        let server = try await client.connect()
        XCTAssertEqual(server.width, 64)
        XCTAssertEqual(server.height, 32)
        let sent = [UInt8](transport.sent)
        XCTAssertEqual(sent[12], RFB.securityVncAuth)
        let response = Data(sent[13..<29])
        XCTAssertEqual(response.map { String(format: "%02x", $0) }.joined(), "adcd997f8e16fee575e973f93c2b62b4")
    }

    func testWrongVncPasswordReadsTheReasonAndSaysRejected() async throws {
        let reason = "Authentication failed"
        var refusal = Data("RFB 003.008\n".utf8)
        refusal.append(contentsOf: [1, 2])
        refusal.append(challenge)
        refusal.append(contentsOf: [0, 0, 0, 1])
        refusal.appendBigEndian(UInt32(reason.utf8.count))
        refusal.append(Data(reason.utf8))
        let transport = ReplayTransport()
        transport.push(refusal)
        let client = RFBClient(transport: transport, vncPassword: "wrong")
        do {
            _ = try await client.connect()
            XCTFail("expected a refusal")
        } catch let error as RFBError {
            XCTAssertEqual(error, .vncAuthFailed(reason))
            XCTAssertTrue(error.description.contains("VNC password rejected"), error.description)
            XCTAssertFalse(error.description.contains("wrong"), "the password is never printed")
        }
    }

    func testDeskLimitsAllow3840x2160() {
        XCTAssertTrue(RFBClient.Limits.desk.fits(width: 3840, height: 2160))
    }
}
