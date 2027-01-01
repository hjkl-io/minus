import Foundation
#if canImport(CryptoKit)
import CryptoKit
#elseif canImport(Crypto)
import Crypto
#endif

// This file is also compiled into the notification extension, which does
// not link the package: it uses only Foundation and CryptoKit.
#if canImport(CryptoKit) || canImport(Crypto)

/// An alert only this device can read.
///
/// A mail server reaches the app through the relay, which must not learn
/// what a message says. So the device makes a key pair, keeps the private
/// half in its Keychain and gives the public half to its server; the server
/// seals each alert's text with it (`server/src/seal.rs`), and the
/// notification extension opens it here before the alert is shown.
///
/// The form: base64url of `0x01`, the server's one-time public key (32
/// bytes), a nonce (12), then the ciphertext and its tag (16). X25519
/// between the two keys, through HKDF-SHA256 (salt: the one-time public key
/// then the device's; info: `minus alert v1`), gives the AES-256-GCM key.
public enum AlertSeal {
    static let version: UInt8 = 1
    static let keyBytes = 32
    static let nonceBytes = 12
    static let tagBytes = 16
    static let info = Data("minus alert v1".utf8)

    /// The private half of a new key pair, to be kept in the Keychain.
    public static func newPrivateKey() -> Data {
        Curve25519.KeyAgreement.PrivateKey().rawRepresentation
    }

    /// The public half, as the server is given it.
    public static func publicKey(of privateKey: Data) -> String? {
        guard let key = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: privateKey) else {
            return nil
        }
        return encode(key.publicKey.rawRepresentation)
    }

    /// What was sealed, or nil when it was not sealed for this key or has
    /// been changed on the way.
    public static func open(_ sealed: String, privateKey: Data) -> Data? {
        guard let envelope = decode(sealed),
              envelope.count > 1 + keyBytes + nonceBytes + tagBytes,
              envelope[envelope.startIndex] == version,
              let own = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: privateKey)
        else { return nil }
        let bytes = Data(envelope)
        let ephemeral = bytes.subdata(in: 1..<(1 + keyBytes))
        let nonce = bytes.subdata(in: (1 + keyBytes)..<(1 + keyBytes + nonceBytes))
        let ciphertext = bytes.subdata(in: (1 + keyBytes + nonceBytes)..<(bytes.count - tagBytes))
        let tag = bytes.subdata(in: (bytes.count - tagBytes)..<bytes.count)
        guard let theirs = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: ephemeral),
              let shared = try? own.sharedSecretFromKeyAgreement(with: theirs),
              let gcmNonce = try? AES.GCM.Nonce(data: nonce),
              let box = try? AES.GCM.SealedBox(nonce: gcmNonce, ciphertext: ciphertext, tag: tag)
        else { return nil }
        let key = shared.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: ephemeral + own.publicKey.rawRepresentation,
            sharedInfo: info,
            outputByteCount: keyBytes
        )
        return try? AES.GCM.open(box, using: key)
    }

    /// Seals as the server does. The app never sends an alert; this is here
    /// so the two halves can be checked against each other.
    public static func seal(_ plaintext: Data, for publicKey: String) -> String? {
        guard let raw = decode(publicKey), raw.count == keyBytes,
              let device = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: raw)
        else { return nil }
        let ephemeral = Curve25519.KeyAgreement.PrivateKey()
        let ours = ephemeral.publicKey.rawRepresentation
        guard let shared = try? ephemeral.sharedSecretFromKeyAgreement(with: device) else { return nil }
        let key = shared.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: ours + raw,
            sharedInfo: info,
            outputByteCount: keyBytes
        )
        guard let box = try? AES.GCM.seal(plaintext, using: key) else { return nil }
        return encode(Data([version]) + ours + Data(box.nonce) + box.ciphertext + box.tag)
    }

    /// The alert's fields as the server wrote them: its title and body, who
    /// it is from, and the thread and account it belongs to.
    public static func fields(_ opened: Data) -> [String: String]? {
        guard let object = try? JSONSerialization.jsonObject(with: opened) as? [String: Any] else {
            return nil
        }
        return object.compactMapValues { $0 as? String }
    }

    static func encode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func decode(_ text: String) -> Data? {
        var padded = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while padded.count % 4 != 0 {
            padded.append("=")
        }
        return Data(base64Encoded: padded)
    }
}

#endif
