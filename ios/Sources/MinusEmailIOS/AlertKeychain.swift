import Foundation
#if canImport(Security) && canImport(CryptoKit)
import Security

// This file is also compiled into the notification extension, which does
// not link the package: it uses only Foundation and Security.

/// Where the device keeps the private half of its key for sealed alerts
/// (`AlertSeal`): a Keychain group the app and its notification extension
/// share, on this device only and never in iCloud. The app makes the key;
/// the extension, which iOS runs when an alert arrives, reads it.
public enum AlertKeychain {
    static let service = "email.minus.app.alerts"
    static let account = "device-key"
    /// The group's name after the team's prefix, as in the entitlements.
    static let group = "email.minus.app.alerts"

    /// The private key, or nil when there is none or it cannot be read.
    public static func privateKey() -> Data? {
        var query = item()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var found: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess else { return nil }
        return found as? Data
    }

    /// The public half of the device's key, making the pair when there is
    /// none yet. Nil when the Keychain will not keep one where the
    /// extension can read it: a build without the shared group, for one.
    /// The device is then told of news without being sent what it says.
    public static func publicKey() -> String? {
        if let kept = privateKey(), let key = AlertSeal.publicKey(of: kept) {
            return key
        }
        guard let prefix = teamPrefix() else { return nil }
        let made = AlertSeal.newPrivateKey()
        var attributes = item()
        attributes[kSecAttrAccessGroup as String] = "\(prefix).\(group)"
        attributes[kSecValueData as String] = made
        // The extension runs while the device is locked.
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemDelete(item() as CFDictionary)
        guard SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess,
              privateKey() == made
        else { return nil }
        return AlertSeal.publicKey(of: made)
    }

    /// The key is looked for in every group this program may read, so the
    /// extension needs no name for the group; it is in only one.
    private static func item() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
            // On the Mac, groups exist only in this kind of Keychain.
            kSecUseDataProtectionKeychain as String: true,
        ]
    }

    /// The team's prefix, which every Keychain group of the app begins
    /// with. It is not known when the code is written, so it is read off
    /// the group the Keychain puts a new item in.
    public static func teamPrefix() -> String? {
        let probe: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "prefix",
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
            kSecUseDataProtectionKeychain as String: true,
            kSecReturnAttributes as String: true,
        ]
        var found: CFTypeRef?
        var status = SecItemCopyMatching(probe as CFDictionary, &found)
        if status == errSecItemNotFound {
            var adding = probe
            adding[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(adding as CFDictionary, &found)
        }
        guard status == errSecSuccess,
              let attributes = found as? [String: Any],
              let whole = attributes[kSecAttrAccessGroup as String] as? String,
              let prefix = whole.split(separator: ".").first, !prefix.isEmpty
        else { return nil }
        return String(prefix)
    }
}

#endif
