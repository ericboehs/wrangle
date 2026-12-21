// Vendored from botsun ios/Packages/BotsunVNC @ 316b457e; local changes are marked "wrangle:".
// wrangle: vendored into the VNCCore test target.
import Foundation
import XCTest

@testable import VNCCore

/// Apple DH (RFB type 30), the host Mac's login (docs/plans/mac-screen.md). The known answers come
/// from Ruby's OpenSSL (`BN#mod_exp`, `aes-128-ecb`) over the prime e14's Screen Sharing sent on
/// 2026-11-22: RFC 3526's 4096-bit group 16, g = 5, a 512-byte key. The private exponents are
/// fixed (0x11 and 0x22 repeated, 64 bytes each) and so is the block's filler, so every byte the
/// client sends is known.
final class AppleDHTests: XCTestCase {
    static let prime = Hex.bytes(
        "ffffffffffffffffc90fdaa22168c234c4c6628b80dc1cd129024e088a67cc74020bbea63b139b22514a08798e3404dd"
            + "ef9519b3cd3a431b302b0a6df25f14374fe1356d6d51c245e485b576625e7ec6f44c42e9a637ed6b0bff5cb6f406b7ed"
            + "ee386bfb5a899fa5ae9f24117c4b1fe649286651ece45b3dc2007cb8a163bf0598da48361c55d39a69163fa8fd24cf5f"
            + "83655d23dca3ad961c62f356208552bb9ed529077096966d670c354e4abc9804f1746c08ca18217c32905e462e36ce3b"
            + "e39e772c180e86039b2783a2ec07a28fb5c55df06f4c52c9de2bcbf6955817183995497cea956ae515d2261898fa0510"
            + "15728e5a8aaac42dad33170d04507a33a85521abdf1cba64ecfb850458dbef0a8aea71575d060c7db3970f85a6e1e4c7"
            + "abf5ae8cdb0933d71e8c94e04a25619dcee3d2261ad2ee6bf12ffa06d98a0864d87602733ec86a64521f2b18177b200c"
            + "bbe117577a615d6c770988c0bad946e208e24fa074e5ab3143db5bfce0fd108e4b82d120a92108011a723c12a787e6d7"
            + "88719a10bdba5b2699c327186af4e23c1a946834b6150bda2583e9ca2ad44ce8dbbbc2db04de8ef92e8efc141fbecaa6"
            + "287c59474e6bc05d99b2964fa090c3a2233ba186515be7ed1f612970cee2d7afb81bdd762170481cd0069127d5b05aa9"
            + "93b4ea988d8fddc186ffb7dc90a6c08f4df435c934063199ffffffffffffffff")
    /// g^y mod p with y = 0x22 x 64: the "server's" public key.
    static let serverKey = Hex.bytes(
        "ef5b510a6e7919494e20d086db4ef17f2129736320aae167c87a8d074ef42619b2b0715a75a7645fdb4e960b8759b2fd"
            + "2fed4ac4400d8bc7aae56a7368f252bef149a285aba5df4268ac9fdaa66f00e36e0b6c4018490522e276f150b0be9c93"
            + "fa7786ebaf5f1fec745ad1b4763682978e36d03773dbc228d2ad314168a0c207ac1ba63c5f3b8e9d766e0092a7394481"
            + "cf50b84fd33bfdad6d4d8db23d376aa24513777d0fba358fc5cf22eca946e96af61c987beadde441ef490e317cfc0164"
            + "185877f3e6b0948a2cc3ae2583cfe853d0cc47f01b5498708086450b630ae553fc5225dfc29cce46143f29fe18775859"
            + "adb4834b805cd3a7c5eb5e1df302baeb2ab981544feb23c99acaec341550a2913ddc8e716b406dea8174a99bdd071ef6"
            + "0ab22e87bf478d281c2d30796aeff05a1c513e1d3ca70c2875e16ece5b1a38d19fbbde43f83b8a752565a80ebb3689af"
            + "1a9b608ff23c7990663f9ee41cd28f4568d97ce9e101c60841a12102fd4d50e3dcd6fdc68af1f7923aff90bf711b703a"
            + "391231e93074cb65632132686fce856259b1e078de4b0e247fa9440178ee776d880cd509d112b7ed7322eb3c42011404"
            + "8d941268220ec02b2ab32cf87cc36cbcbd4132304f49e643cfdf98289c7cedd485b33fa43cfab285ffc0221135be8fdf"
            + "4f650b3f1974a72c55205b3ff58c904f04bffb633f542bec06d0c67f820814ea")
    /// g^x mod p with x = 0x11 x 64: the client's public key.
    static let clientKey = Hex.bytes(
        "b7ec1ed000fc9945445e22ef1a613ad7a984113aba3c306f33464be2932f5e4d38f5680ba088a96b2eff51454e631821"
            + "04e0d00eb30480ce989484d251b3ebd66d64e052fa395271482b5d8a53b55cd08925e147810382a2604e35a3f71f5916"
            + "3f398d013f358cff574a66de0cca989d73ae6190ffe995214a28042aec674490f5e76bc4987cce99e2e3718b18140c50"
            + "0ed202516a71a69dccade3fa1fb978cc35fbbe5480a0c759a95713f4d0a0d63b904707a73af8858f9f6cfe5661805343"
            + "9601176467a73fb8f015a7126519055657d04e166dbe0e1428cd959b1aae383eaf6a5cc5658b43cc44846d2a5e0395a0"
            + "3f4bc4e70a0a571fe7e6e7e96b0e34f49682182d149945e627085db0a9160196361092e618755b1927329548b803ee33"
            + "737c83e35cf37db43d85bd4efab18584a55571d7925dc273edc98fdbb3b6eeb6d84c3d52a4d9afc96b86dac629defa28"
            + "c3e5355d2f53a57926ebfeaa469fc928c92b3f33cfa58f712d4b858e4139f58aec50749987812b7d1fa43f41c678ee2c"
            + "3d2294ecb6d85d2482d05909e587fb0adc9698ce71227f9a2a30c1cb73ecd1374d1d599da49190ab7094b8ce66aa466b"
            + "ac30d6e1e0ab813a6569b0b9d5876b6fd861a0e10f7eaebca3b0ba5f31f6a8bf9a1ea275fc392084fa50de4efef1c7cc"
            + "4325801fc036594bb8eb8218737ac5faac46828717e3a78ffa043f3baa2b5102")
    /// The 128-byte block for "eric" / "hunter2 pass", AES-128-ECB under MD5(shared secret).
    static let sealed = Hex.bytes(
        "1cf45c2dffc908aa3cc0fdc90f598dfb2669176135530a42875327dc2b1c8ee14f124aedd78bedee738bfb23d0d3a264"
            + "2624fb0119c5fd73191850d1bcdbe8eb27b02b139f1cbe7c91520bbd93af6430ca94b569226de106ff6130684f37fee0"
            + "86746024202a9b450c8d6101b86f19832abb5635db82361c90c337b99ba66f0c")
    static let md5 = Hex.bytes("7df17effcbea52820e65177919d5f83b")

    static let privateKey = [UInt8](repeating: 0x11, count: 64)
    static let filler = (0..<128).map { UInt8(($0 * 7 + 3) & 0xFF) }

    static var challenge: AppleDH.Challenge {
        AppleDH.Challenge(generator: 5, prime: prime, serverKey: serverKey)
    }

    func testTheReplyIsTheKnownAnswer() throws {
        let reply = try AppleDH.response(
            to: Self.challenge, username: "eric", password: "hunter2 pass",
            privateKey: Self.privateKey, filler: Self.filler)
        XCTAssertEqual(reply.count, 128 + 512)
        XCTAssertEqual([UInt8](reply.prefix(128)), Self.sealed, "the AES block is not OpenSSL's")
        XCTAssertEqual([UInt8](reply.suffix(512)), Self.clientKey, "the client key is not g^x mod p")
    }

    func testModpowMatchesOpenSSL() throws {
        let field = try XCTUnwrap(Montgomery(modulus: Self.prime))
        var g = [UInt8](repeating: 0, count: 512)
        g[511] = 5
        XCTAssertEqual(field.pow(g, Self.privateKey), Self.clientKey)
        XCTAssertEqual(field.pow(g, [UInt8](repeating: 0x22, count: 64)), Self.serverKey)
    }

    func testAESBlockMatchesOpenSSL() throws {
        var block = Self.filler
        block.replaceSubrange(0..<4, with: Array("eric".utf8))
        block[4] = 0
        block.replaceSubrange(64..<76, with: Array("hunter2 pass".utf8))
        block[76] = 0
        XCTAssertEqual(try AppleDH.aes128ECB(key: Self.md5, block: block), Self.sealed)
    }

    func testKeyLengthBounds() {
        let short = AppleDH.Challenge(generator: 5, prime: [UInt8](repeating: 0xFF, count: 32), serverKey: [UInt8](repeating: 2, count: 32))
        XCTAssertThrowsError(try AppleDH.response(to: short, username: "a", password: "b")) {
            XCTAssertEqual($0 as? AppleDH.Failure, .keyLength(32))
        }
        let mismatched = AppleDH.Challenge(generator: 5, prime: Self.prime, serverKey: Array(Self.serverKey.prefix(256)))
        XCTAssertThrowsError(try AppleDH.response(to: mismatched, username: "a", password: "b")) {
            XCTAssertEqual($0 as? AppleDH.Failure, .keyLength(512))
        }
    }

    func testABadGroupOrKeyIsRefused() {
        var even = Self.prime
        even[511] &= 0xFE
        XCTAssertThrowsError(
            try AppleDH.response(to: .init(generator: 5, prime: even, serverKey: Self.serverKey), username: "a", password: "b")
        ) {
            XCTAssertEqual($0 as? AppleDH.Failure, .prime)
        }
        XCTAssertThrowsError(
            try AppleDH.response(to: .init(generator: 1, prime: Self.prime, serverKey: Self.serverKey), username: "a", password: "b")
        ) {
            XCTAssertEqual($0 as? AppleDH.Failure, .generator(1))
        }
        var one = [UInt8](repeating: 0, count: 512)
        one[511] = 1
        var pMinusOne = Self.prime
        pMinusOne[511] &-= 1
        for key in [one, pMinusOne, Self.prime] {
            XCTAssertThrowsError(
                try AppleDH.response(to: .init(generator: 5, prime: Self.prime, serverKey: key), username: "a", password: "b")
            ) {
                XCTAssertEqual($0 as? AppleDH.Failure, .serverKey)
            }
        }
    }

    /// Nightly 2026-11-23, P3 8: group 16 with g = 5 or nothing. A 2048-bit group (a valid odd
    /// prime, a real length) and another generator over group 16 both get no login.
    func testOnlyGroup16WithGenerator5IsAccepted() {
        XCTAssertEqual(AppleDH.group16, Self.prime, "the pinned group is the one e14 sent")
        XCTAssertEqual(AppleDH.keyLengths, 512...512)
        var other = Self.prime
        other[100] ^= 0x01
        XCTAssertThrowsError(
            try AppleDH.response(to: .init(generator: 5, prime: other, serverKey: Self.serverKey), username: "a", password: "b")
        ) {
            XCTAssertEqual($0 as? AppleDH.Failure, .prime)
        }
        XCTAssertThrowsError(
            try AppleDH.response(to: .init(generator: 2, prime: Self.prime, serverKey: Self.serverKey), username: "a", password: "b")
        ) {
            XCTAssertEqual($0 as? AppleDH.Failure, .generator(2))
        }
        let smaller = Array(Self.prime.prefix(256))
        XCTAssertThrowsError(
            try AppleDH.response(
                to: .init(generator: 5, prime: smaller, serverKey: Array(Self.serverKey.prefix(256))), username: "a", password: "b")
        ) {
            XCTAssertEqual($0 as? AppleDH.Failure, .keyLength(256), "a 2048-bit group is refused by length")
        }
    }

    /// Nightly 2026-11-23, P3 9: `zero` clears the array's own storage.
    func testZeroClearsTheBytes() {
        var secret: [UInt8] = Array("hunter2".utf8)
        AppleDH.zero(&secret)
        XCTAssertEqual(secret, [UInt8](repeating: 0, count: 7))
        var empty = [UInt8]()
        AppleDH.zero(&empty)
        XCTAssertEqual(empty, [])
    }

    func testCredentialsLongerThanTheFieldAreRefused() {
        let long = String(repeating: "x", count: 64)
        XCTAssertThrowsError(try AppleDH.response(to: Self.challenge, username: long, password: "b")) {
            XCTAssertEqual($0 as? AppleDH.Failure, .credentialTooLong)
        }
        XCTAssertThrowsError(try AppleDH.response(to: Self.challenge, username: "a", password: long)) {
            XCTAssertEqual($0 as? AppleDH.Failure, .credentialTooLong)
        }
        // 63 bytes is the most that fits beside the NUL.
        XCTAssertNoThrow(try AppleDH.response(to: Self.challenge, username: String(long.dropFirst()), password: "b", privateKey: [1]))
    }

    /// How long one login's two 4096-bit exponentiations take here (the phone is in the same
    /// range in a release build; a debug build is several times slower).
    func testTimingOfOneLogin() throws {
        let start = Date()
        _ = try AppleDH.response(to: Self.challenge, username: "eric", password: "pw")
        let seconds = Date().timeIntervalSince(start)
        print("AppleDH: one type-30 login (two 4096-bit modpows, 512-bit exponent) took \(String(format: "%.3f", seconds)) s")
        XCTAssertLessThan(seconds, 30)
    }
}

enum Hex {
    static func bytes(_ hex: String) -> [UInt8] {
        var out: [UInt8] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            out.append(UInt8(hex[index..<next], radix: 16)!)
            index = next
        }
        return out
    }
}
