import Foundation
import PhoneCore
import Security

/// Keeps the pairing in the keychain, on this device only. It does not travel with a backup or to another device.
struct Keychain: PairingStore {
    private var query: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: Bundle.main.bundleIdentifier ?? "ringpane", kSecAttrAccount: "pairing", kSecUseDataProtectionKeychain: true]
    }

    func read() -> Pairing? {
        var out: CFTypeRef?
        let extra: [CFString: Any] = [kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]
        guard SecItemCopyMatching(query.merging(extra) { $1 } as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return try? JSONDecoder().decode(Pairing.self, from: data)
    }

    func write(_ pairing: Pairing?) throws {
        let gone = SecItemDelete(query as CFDictionary)
        guard gone == errSecSuccess || gone == errSecItemNotFound else { throw Failed(code: gone) }
        guard let pairing else { return }
        let extra: [CFString: Any] = [kSecValueData: try JSONEncoder().encode(pairing), kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let added = SecItemAdd(query.merging(extra) { $1 } as CFDictionary, nil)
        guard added == errSecSuccess else { throw Failed(code: added) }
    }

    struct Failed: Error { let code: OSStatus }
}
