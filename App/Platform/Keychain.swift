import Foundation
import Security
import VeszBuszCore

/// Keeps the sign-in. Readable after the first unlock, so a ride followed in
/// the background can still sync.
struct Keychain: KeyValueStore {
    private func query(_ key: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "com.dipa.veszbusz", kSecAttrAccount: key]
    }

    func data(_ key: String) -> Data? {
        var found: CFTypeRef?
        let wanted = query(key).merging([kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]) { $1 }
        return SecItemCopyMatching(wanted as CFDictionary, &found) == errSecSuccess ? found as? Data : nil
    }

    func set(_ key: String, _ value: Data?) {
        guard let value else {
            SecItemDelete(query(key) as CFDictionary)
            return
        }
        let new: [CFString: Any] = [kSecValueData: value, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        if SecItemUpdate(query(key) as CFDictionary, new as CFDictionary) == errSecItemNotFound {
            SecItemAdd(query(key).merging(new) { $1 } as CFDictionary, nil)
        }
    }
}
