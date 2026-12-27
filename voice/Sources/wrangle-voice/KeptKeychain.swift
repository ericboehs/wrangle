import Foundation
import Security
import VoiceCore

/// The saved steps' key: 32 random bytes in the login keychain, made and read by this app alone. A key that
/// would need a password prompt (another program made it, or the keychain is locked) counts as a wrong one.
struct KeychainKeptKey: KeptKey {
    private let service = "com.ericboehs.wrangle.voice.kept"
    private let account = "signing-key"

    func key(create: Bool) throws -> Data? {
        // kSecUseAuthenticationUIFail does not stop the login keychain's password window, and the read waits behind it. This
        // does, for the whole app, which reads nothing else there.
        guard SecKeychainSetUserInteractionAllowed(false) == errSecSuccess else { return nil }
        var item: CFTypeRef?
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecUseAuthenticationUI as String: kSecUseAuthenticationUIFail,
        ]
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecSuccess {
            guard let data = item as? Data, data.count == 32 else { return nil }
            return data
        }
        guard status == errSecItemNotFound, create else { return nil }
        return make()
    }

    private func make() -> Data? {
        var bytes = Data(count: 32)
        let random = bytes.withUnsafeMutableBytes { buffer in
            SecRandomCopyBytes(kSecRandomDefault, 32, buffer.baseAddress!)
        }
        guard random == errSecSuccess else { return nil }
        var access: SecAccess?
        // NULL trusted list means just the application creating the item.
        guard SecAccessCreate("Wrangle Voice saved steps" as CFString, nil, &access) == errSecSuccess,
              let access else { return nil }
        let add: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrLabel as String: "Wrangle Voice saved steps",
            kSecValueData as String: bytes,
            kSecAttrAccess as String: access,
            kSecUseAuthenticationUI as String: kSecUseAuthenticationUIFail,
        ]
        guard SecItemAdd(add as CFDictionary, nil) == errSecSuccess else { return nil }
        return bytes
    }
}
