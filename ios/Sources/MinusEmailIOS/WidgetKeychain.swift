import Foundation
#if canImport(Security)
import Security

// This file is also compiled into the widget and notification extensions,
// which do not link the package: it uses only Foundation and Security.

/// Where the app leaves what the widgets show (`WidgetSnapshot`): a
/// Keychain group the app and its widget extension share, on this device
/// only and never in iCloud. It holds senders and subjects, so it is kept
/// where the system encrypts it, as the key for sealed alerts is.
public enum WidgetKeychain {
    static let service = "email.minus.app.widgets"
    static let account = "snapshot"
    /// The group's name after the team's prefix, as in the entitlements.
    static let group = "email.minus.app.widgets"

    /// What the app last left, or nil when there is nothing or it cannot
    /// be read.
    public static func read() -> Data? {
        var query = item()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var found: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess else { return nil }
        return found as? Data
    }

    /// Leaves `data` for the widgets. `prefix` is the team's, which every
    /// Keychain group of the app begins with. False when the Keychain
    /// would not keep it: a build without the shared group, for one.
    @discardableResult
    public static func save(_ data: Data, prefix: String) -> Bool {
        var attributes = item()
        attributes[kSecAttrAccessGroup as String] = "\(prefix).\(group)"
        attributes[kSecValueData as String] = data
        // A widget is drawn while the device is locked.
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemDelete(item() as CFDictionary)
        return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
    }

    /// Looked for in every group this program may read, so the extension
    /// needs no name for the group; it is in only one.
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
}

#endif
