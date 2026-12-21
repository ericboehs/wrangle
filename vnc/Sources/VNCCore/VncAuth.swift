import CommonCrypto
import Foundation

/// VNC password authentication (RFB security type 2): DES-ECB over the server's 16-byte challenge
/// with the password's first 8 bytes, zero-padded and bit-reversed as the key.
public enum VncAuth {
    public static func desKey(for password: String) -> [UInt8] {
        var key = [UInt8](repeating: 0, count: 8)
        for (index, byte) in password.utf8.prefix(8).enumerated() {
            key[index] = reverseBits(byte)
        }
        return key
    }

    static func reverseBits(_ byte: UInt8) -> UInt8 {
        var value = byte
        var reversed: UInt8 = 0
        for _ in 0..<8 {
            reversed = (reversed << 1) | (value & 1)
            value >>= 1
        }
        return reversed
    }

    public static func response(password: String, challenge: Data) throws -> Data {
        guard challenge.count == 16 else {
            throw RFBError.protocolError("a \(challenge.count)-byte VNC challenge")
        }
        let key = desKey(for: password)
        var output = [UInt8](repeating: 0, count: 16)
        var moved = 0
        let status: CCCryptorStatus = key.withUnsafeBytes { keyBytes in
            challenge.withUnsafeBytes { challengeBytes in
                output.withUnsafeMutableBytes { outBytes in
                    CCCrypt(
                        CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmDES), CCOptions(kCCOptionECBMode),
                        keyBytes.baseAddress, kCCKeySizeDES, nil,
                        challengeBytes.baseAddress, 16,
                        outBytes.baseAddress, 16, &moved)
                }
            }
        }
        guard status == kCCSuccess, moved == 16 else {
            throw RFBError.protocolError("DES encryption failed (\(status))")
        }
        return Data(output)
    }
}
