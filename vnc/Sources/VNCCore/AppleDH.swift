// Vendored from botsun ios/Packages/BotsunVNC @ 316b457e; local changes are marked "wrangle:".
import CommonCrypto
import CryptoKit
import Foundation

/// Apple's RFB security type 30 ("Apple DH", what ARD and macOS Screen Sharing call a login with a
/// macOS user name and password), the phone's way into the host Mac's own screen
/// (docs/plans/mac-screen.md). The same exchange libvncclient (`rfbARD`) and noVNC (≥ 1.4)
/// implement:
///
/// 1. The server sends a 2-byte generator, a 2-byte key length, the prime and its public key
///    (each key-length bytes, big-endian).
/// 2. The client picks a private exponent, sends nothing yet, and works out its public key and the
///    shared secret. The AES-128 key is MD5 of the shared secret, padded to the key length.
/// 3. The client sends one 128-byte AES-128-ECB block — the user name in the first 64 bytes and
///    the password in the last 64, each NUL-terminated and the rest random — then its own public
///    key, padded to the key length.
///
/// The exchange runs end to end between the phone and screensharingd: the Botsun server pumps the
/// bytes and never sees the password. On its own the crypto is weak (an unauthenticated DH, MD5 as
/// the KDF, ECB), which is why it only ever rides inside the paired host's TLS WebSocket. macOS
/// sends RFC 3526's 4096-bit group 16 with g = 5 (checked on e14, 2026-11-22).
public enum AppleDH {
    /// What the server sent after the client chose type 30.
    public struct Challenge: Sendable, Equatable {
        public var generator: UInt16
        public var prime: [UInt8]
        public var serverKey: [UInt8]

        public init(generator: UInt16, prime: [UInt8], serverKey: [UInt8]) {
            self.generator = generator
            self.prime = prime
            self.serverKey = serverKey
        }

        public var keyLength: Int { prime.count }
    }

    /// The key length this client accepts: 512 bytes (4096 bits), what macOS sends. Checked before
    /// the prime is read, so a server cannot make the phone allocate or exponentiate a size it chose.
    public static let keyLengths = 512...512
    /// The one group this client logs in over: RFC 3526's 4096-bit MODP group 16 with g = 5, what
    /// screensharingd sends. Pinned rather than range-checked (nightly 2026-11-23, P3 8): a weak or
    /// trapdoored group from a server that isn't screensharingd gets no login.
    public static let generator: UInt16 = 5
    public static let group16: [UInt8] = {
        let hex =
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
            + "93b4ea988d8fddc186ffb7dc90a6c08f4df435c934063199ffffffffffffffff"
        let chars = Array(hex.utf8)
        return stride(from: 0, to: chars.count, by: 2).map { UInt8(String(decoding: chars[$0..<$0 + 2], as: UTF8.self), radix: 16)! }
    }()
    /// The private exponent's size: 512 bits, as libvncclient's short exponent, so a 4096-bit group
    /// still answers in a moment on a phone.
    public static let exponentBytes = 64
    /// Each credential's field is 64 bytes with its NUL: 63 bytes of UTF-8 at most.
    public static let fieldBytes = 64

    public enum Failure: Error, Equatable {
        case keyLength(Int)
        case generator(UInt16)
        case prime
        case serverKey
        case credentialTooLong
        case crypto
    }

    /// The bytes the client sends: the 128-byte encrypted block, then its public key. `privateKey`
    /// and `filler` are for known-answer tests only; left nil, both come from the system's random
    /// generator.
    public static func response(
        to challenge: Challenge, username: String, password: String,
        privateKey: [UInt8]? = nil, filler: [UInt8]? = nil
    ) throws -> Data {
        let length = challenge.keyLength
        guard keyLengths.contains(length), challenge.serverKey.count == length else { throw Failure.keyLength(length) }
        guard challenge.generator == generator else { throw Failure.generator(challenge.generator) }
        guard challenge.prime == group16 else { throw Failure.prime }
        // 1 < Ys < p - 1: a key of 0, 1 or p - 1 pins the shared secret to a value anyone knows.
        guard Self.inRange(challenge.serverKey, below: challenge.prime) else { throw Failure.serverKey }

        var user = Array(username.utf8)
        var pass = Array(password.utf8)
        // Every secret this makes is zeroed before it returns (nightly 2026-11-23, P3 9): the
        // credentials' bytes, the private exponent, the shared secret, the AES key and the block.
        var exponent = [UInt8]()
        var shared = [UInt8]()
        var key = [UInt8]()
        var block = [UInt8]()
        defer {
            Self.zero(&user)
            Self.zero(&pass)
            Self.zero(&exponent)
            Self.zero(&shared)
            Self.zero(&key)
            Self.zero(&block)
        }
        guard user.count < fieldBytes, pass.count < fieldBytes else { throw Failure.credentialTooLong }

        exponent = privateKey ?? Self.random(exponentBytes)
        guard let field = Montgomery(modulus: challenge.prime) else { throw Failure.prime }
        var generator = [UInt8](repeating: 0, count: length)
        generator[length - 2] = UInt8(challenge.generator >> 8)
        generator[length - 1] = UInt8(challenge.generator & 0xFF)
        let clientKey = field.pow(generator, exponent)
        shared = field.pow(challenge.serverKey, exponent)

        block = filler ?? Self.random(2 * fieldBytes)
        guard block.count == 2 * fieldBytes else { throw Failure.crypto }
        block.replaceSubrange(0..<user.count, with: user)
        block[user.count] = 0
        block.replaceSubrange(fieldBytes..<(fieldBytes + pass.count), with: pass)
        block[fieldBytes + pass.count] = 0

        key = Array(Insecure.MD5.hash(data: shared))
        let sealed = try Self.aes128ECB(key: key, block: block)
        return Data(sealed) + Data(clientKey)
    }

    /// Overwrites the array's own storage in place (no copy is made of a uniquely held buffer).
    static func zero(_ bytes: inout [UInt8]) {
        bytes.withUnsafeMutableBufferPointer { buffer in
            guard let base = buffer.baseAddress, !buffer.isEmpty else { return }
            memset_s(base, buffer.count, 0, buffer.count)
        }
    }

    /// 1 < value < modulus - 1, both big-endian and the same length.
    static func inRange(_ value: [UInt8], below modulus: [UInt8]) -> Bool {
        guard value.count == modulus.count else { return false }
        var two = [UInt8](repeating: 0, count: value.count)
        two[two.count - 1] = 2
        var top = modulus
        top[top.count - 1] &-= 1 // p is odd: p - 1 only clears its last bit
        return compare(value, two) >= 0 && compare(value, top) < 0
    }

    static func compare(_ a: [UInt8], _ b: [UInt8]) -> Int {
        for (x, y) in zip(a, b) where x != y { return x < y ? -1 : 1 }
        return 0
    }

    static func random(_ count: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: count)
        var generator = SystemRandomNumberGenerator()
        for i in bytes.indices { bytes[i] = UInt8.random(in: .min ... .max, using: &generator) }
        return bytes
    }

    static func aes128ECB(key: [UInt8], block: [UInt8]) throws -> [UInt8] {
        var out = [UInt8](repeating: 0, count: block.count)
        var moved = 0
        let status = CCCrypt(
            CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionECBMode),
            key, kCCKeySizeAES128, nil, block, block.count, &out, out.count, &moved)
        guard status == kCCSuccess, moved == block.count else { throw Failure.crypto }
        return out
    }
}

/// Modular exponentiation for one odd modulus, in Montgomery form over 32-bit limbs (CIOS). Enough
/// for a DH share and nothing more: it is the one big-number operation type 30 needs, and Apple's
/// frameworks offer no public modpow.
struct Montgomery {
    /// The modulus, least significant limb first.
    let modulus: [UInt32]
    let byteCount: Int
    /// -modulus⁻¹ mod 2³².
    let inverse: UInt32
    /// R² mod modulus, R = 2^(32·limbs): what takes a number into Montgomery form.
    let rSquared: [UInt32]

    init?(modulus bytes: [UInt8]) {
        guard let last = bytes.last, last & 1 == 1 else { return nil }
        byteCount = bytes.count
        let n = Self.limbs(bytes, count: (bytes.count + 3) / 4)
        modulus = n
        // Newton's iteration doubles the correct low bits each round: 5 rounds is 32 bits.
        var inv: UInt32 = 1
        for _ in 0..<5 { inv = inv &* (2 &- n[0] &* inv) }
        inverse = 0 &- inv
        // R² mod n by doubling 1 a total of 2·32·limbs times, each reduced once (x < n before, so
        // 2x < 2n).
        var x = [UInt32](repeating: 0, count: n.count)
        x[0] = 1
        for _ in 0..<(64 * n.count) {
            var carry: UInt32 = 0
            for i in x.indices {
                let next = x[i] >> 31
                x[i] = x[i] << 1 | carry
                carry = next
            }
            if carry == 1 || Self.compare(x, n) >= 0 { x = Self.subtract(x, n) }
        }
        rSquared = x
    }

    /// base^exponent mod modulus, big-endian bytes in and out (out padded to the modulus's length).
    /// Every bit squares and multiplies, so the work does not depend on the exponent's bits.
    func pow(_ base: [UInt8], _ exponent: [UInt8]) -> [UInt8] {
        let count = modulus.count
        let b = multiply(Self.limbs(base, count: count), rSquared)
        var one = [UInt32](repeating: 0, count: count)
        one[0] = 1
        var acc = multiply(one, rSquared)
        for byte in exponent {
            for bit in (0..<8).reversed() {
                acc = multiply(acc, acc)
                let product = multiply(acc, b)
                let take = UInt32(0) &- UInt32((byte >> UInt8(bit)) & 1)
                for i in 0..<count { acc[i] = (product[i] & take) | (acc[i] & ~take) }
            }
        }
        return Self.bytes(multiply(acc, one), count: byteCount)
    }

    /// a·b·R⁻¹ mod modulus (CIOS). Inputs below the modulus (or a below R with b below the
    /// modulus); the output is below the modulus. Through raw buffers with wrapping arithmetic: a
    /// login is two thousand of these on 128 limbs, and checked indexing made a debug build take
    /// seconds per login.
    func multiply(_ a: [UInt32], _ b: [UInt32]) -> [UInt32] {
        let s = modulus.count
        var t = [UInt32](repeating: 0, count: s + 2)
        let inverse = UInt64(self.inverse)
        t.withUnsafeMutableBufferPointer { t in
            a.withUnsafeBufferPointer { a in
                b.withUnsafeBufferPointer { b in
                    modulus.withUnsafeBufferPointer { n in
                        for i in 0..<s {
                            var carry: UInt64 = 0
                            let bi = UInt64(b[i])
                            var j = 0
                            while j < s {
                                let sum = UInt64(t[j]) &+ UInt64(a[j]) &* bi &+ carry
                                t[j] = UInt32(truncatingIfNeeded: sum)
                                carry = sum &>> 32
                                j &+= 1
                            }
                            var sum = UInt64(t[s]) &+ carry
                            t[s] = UInt32(truncatingIfNeeded: sum)
                            t[s + 1] = UInt32(truncatingIfNeeded: sum &>> 32)

                            let m = (UInt64(t[0]) &* inverse) & 0xFFFF_FFFF
                            sum = UInt64(t[0]) &+ m &* UInt64(n[0])
                            carry = sum &>> 32
                            j = 1
                            while j < s {
                                sum = UInt64(t[j]) &+ m &* UInt64(n[j]) &+ carry
                                t[j &- 1] = UInt32(truncatingIfNeeded: sum)
                                carry = sum &>> 32
                                j &+= 1
                            }
                            sum = UInt64(t[s]) &+ carry
                            t[s - 1] = UInt32(truncatingIfNeeded: sum)
                            t[s] = t[s + 1] &+ UInt32(truncatingIfNeeded: sum &>> 32)
                        }
                    }
                }
            }
        }
        var result = Array(t[0..<s])
        if t[s] != 0 || Self.compare(result, modulus) >= 0 { result = Self.subtract(result, modulus) }
        return result
    }

    /// Big-endian bytes as `count` little-endian limbs (the bytes must fit).
    static func limbs(_ bytes: [UInt8], count: Int) -> [UInt32] {
        var out = [UInt32](repeating: 0, count: count)
        for (i, byte) in bytes.reversed().enumerated() where i / 4 < count {
            out[i / 4] |= UInt32(byte) << (8 * UInt32(i % 4))
        }
        return out
    }

    static func bytes(_ limbs: [UInt32], count: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: count)
        for i in 0..<count {
            let limb = limbs[i / 4]
            out[count - 1 - i] = UInt8(truncatingIfNeeded: limb >> (8 * UInt32(i % 4)))
        }
        return out
    }

    static func compare(_ a: [UInt32], _ b: [UInt32]) -> Int {
        for i in stride(from: a.count - 1, through: 0, by: -1) where a[i] != b[i] {
            return a[i] < b[i] ? -1 : 1
        }
        return 0
    }

    /// a - b, wrapping at the top (callers only subtract a smaller number, or one that overflowed
    /// into a carry limb the result drops).
    static func subtract(_ a: [UInt32], _ b: [UInt32]) -> [UInt32] {
        var out = a
        var borrow: UInt64 = 0
        for i in out.indices {
            let diff = UInt64(a[i]) &- UInt64(b[i]) &- borrow
            out[i] = UInt32(truncatingIfNeeded: diff)
            borrow = (diff >> 63) & 1
        }
        return out
    }
}
