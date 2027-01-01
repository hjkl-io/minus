#if canImport(CryptoKit)
import CryptoKit
import Foundation

extension MobileFormatting {
    /// Gravatar's picture for an address, or a 404 when it has none. Only a
    /// hash of the address is sent.
    public static func gravatarURL(for email: String, size: Int = 96) -> URL? {
        let address = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard address.contains("@"), !address.contains(" ") else { return nil }
        let hash = SHA256.hash(data: Data(address.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        return URL(string: "https://gravatar.com/avatar/\(hash)?s=\(size)&d=404")
    }
}
#endif
