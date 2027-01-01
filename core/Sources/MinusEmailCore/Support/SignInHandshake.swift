#if canImport(CryptoKit)
import CryptoKit
import Foundation

/// One sign-in attempt. The server hands the app a one-time code instead of a
/// session token, and the code is useless without the verifier kept here. That
/// stops another app from using an intercepted callback, and stops a callback
/// from a sign-in this app did not start.
public struct SignInHandshake: Sendable {
    public static let callbackScheme = "minus"

    private let verifier: String

    public init() {
        self.init(verifier: Self.base64URL(Data((0..<32).map { _ in UInt8.random(in: 0...255) })))
    }

    init(verifier: String) {
        self.verifier = verifier
    }

    /// PKCE S256 challenge (RFC 7636).
    public var challenge: String {
        Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    /// `base` is the server origin, for example `https://mail.example.com`.
    public func startURL(base: URL) -> URL {
        base.appendingPathComponent("oauth/google/start")
            .appending(queryItems: [URLQueryItem(name: "challenge", value: challenge)])
    }

    /// Exchanges the callback's code for a session token.
    public func sessionToken(
        callback: URL,
        base: URL,
        session: URLSession = .shared
    ) async throws -> String {
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems
        guard let code = items?.first(where: { $0.name == "code" })?.value, !code.isEmpty else {
            throw SignInError.missingCode
        }

        var request = URLRequest(url: base.appendingPathComponent("oauth/app/token"))
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["code": code, "verifier": verifier])

        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw SignInError.rejected
        }
        return try JSONDecoder().decode(TokenResponse.self, from: data).sessionToken
    }

    private struct TokenResponse: Decodable {
        let sessionToken: String
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

public enum SignInError: Error, Equatable {
    case missingCode
    case rejected
}
#endif
