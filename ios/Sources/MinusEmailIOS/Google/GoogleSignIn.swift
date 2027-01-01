import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(CryptoKit)
import CryptoKit
#endif

/// The app as Google knows it: an OAuth client of the iOS kind, which has an
/// id and no secret. Google hands the sign-in back to the app through an
/// address made from the id backwards.
public struct GoogleClient: Equatable, Sendable {
    private static let suffix = ".apps.googleusercontent.com"

    public let clientID: String

    /// Nil unless the text is an id as Google hands them out.
    public init?(clientID: String) {
        let trimmed = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasSuffix(Self.suffix), trimmed.count > Self.suffix.count,
              !trimmed.contains(" "), !trimmed.contains("/")
        else { return nil }
        self.clientID = trimmed
    }

    /// The scheme of the address Google returns to.
    public var callbackScheme: String {
        "com.googleusercontent.apps." + String(clientID.dropLast(Self.suffix.count))
    }

    public var redirectURI: String {
        "\(callbackScheme):/oauth2redirect"
    }
}

public enum GoogleScope {
    /// Which account signed in.
    public static let email = "email"
    /// The account's name and picture, so its picture can be shown.
    public static let profile = "profile"
    public static let calendarRead = "https://www.googleapis.com/auth/calendar.readonly"
    /// Creating, changing, answering and deleting events.
    public static let calendarEvents = "https://www.googleapis.com/auth/calendar.events"

    /// Reading mail and changing its labels, and sending.
    public static let gmailModify = "https://www.googleapis.com/auth/gmail.modify"

    public static let calendar = [email, calendarRead, calendarEvents]
    /// Everything an account kept on this phone is asked for at once.
    public static let phone = [email, profile, gmailModify, calendarRead, calendarEvents]
}

/// What an account let this phone do, and the tokens that prove it. Kept in
/// the Keychain and nowhere else.
public struct GoogleGrant: Codable, Equatable, Sendable {
    public var refreshToken: String
    public var accessToken: String?
    public var expiresAt: Date?
    /// What the account agreed to, which may be less than was asked.
    public var scopes: [String]
    public var email: String?

    public init(
        refreshToken: String,
        accessToken: String? = nil,
        expiresAt: Date? = nil,
        scopes: [String],
        email: String? = nil
    ) {
        self.refreshToken = refreshToken
        self.accessToken = accessToken
        self.expiresAt = expiresAt
        self.scopes = scopes
        self.email = email
    }

    public func has(_ scope: String) -> Bool {
        scopes.contains(scope)
    }
}

public enum GoogleSignInError: Error, Equatable, Sendable {
    /// There is no sign-in on this phone for the account.
    case signedOut
    /// Google no longer accepts the sign-in; it has to be done again.
    case refused
    /// What came back from the sign-in page was not an answer to this attempt.
    case badCallback
    /// The account closed the page or said no.
    case declined
    case failed(String)
}

/// The steps of signing in to Google from the phone itself: the page to
/// open, reading what it returns, and trading that for tokens. No server
/// takes part and there is no client secret; the proof that the same app
/// finishes what it started is the verifier (PKCE, RFC 7636).
public enum GoogleOAuth {
    static let authorizeURL = "https://accounts.google.com/o/oauth2/v2/auth"
    static let tokenURL = "https://oauth2.googleapis.com/token"
    static let revokeURL = "https://oauth2.googleapis.com/revoke"

    public static func authorizationURL(
        client: GoogleClient,
        scopes: [String],
        challenge: String,
        state: String,
        loginHint: String? = nil
    ) -> URL? {
        var components = URLComponents(string: authorizeURL)
        var items = [
            URLQueryItem(name: "client_id", value: client.clientID),
            URLQueryItem(name: "redirect_uri", value: client.redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: scopes.joined(separator: " ")),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
        ]
        if let loginHint, !loginHint.isEmpty {
            items.append(URLQueryItem(name: "login_hint", value: loginHint))
        }
        components?.queryItems = items
        return components?.url
    }

    /// The one-time code in the address Google returned to.
    public static func code(from callback: URL, state: String) throws -> String {
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? {
            items.first(where: { $0.name == name })?.value
        }
        if value("error") != nil {
            throw GoogleSignInError.declined
        }
        guard value("state") == state, let code = value("code"), !code.isEmpty else {
            throw GoogleSignInError.badCallback
        }
        return code
    }

    public static func exchangeRequest(client: GoogleClient, code: String, verifier: String) -> URLRequest {
        tokenRequest([
            ("grant_type", "authorization_code"),
            ("client_id", client.clientID),
            ("code", code),
            ("code_verifier", verifier),
            ("redirect_uri", client.redirectURI),
        ])
    }

    public static func refreshRequest(client: GoogleClient, refreshToken: String) -> URLRequest {
        tokenRequest([
            ("grant_type", "refresh_token"),
            ("client_id", client.clientID),
            ("refresh_token", refreshToken),
        ])
    }

    /// Gives the permission back: Google forgets the grant and every token
    /// made under it, and the app is gone from the account's list of apps
    /// that may reach it.
    public static func revokeRequest(refreshToken: String) -> URLRequest {
        var request = tokenRequest([("token", refreshToken)])
        request.url = URL(string: revokeURL)
        return request
    }

    private static func tokenRequest(_ fields: [(String, String)]) -> URLRequest {
        var request = URLRequest(url: URL(string: tokenURL)!)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = GoogleJSON.form(fields)
        return request
    }

    /// Reads Google's answer to either request. A refresh answers without a
    /// refresh token and often without the account, so those carry over from
    /// `previous`.
    public static func grant(
        from response: GoogleHTTPResponse,
        previous: GoogleGrant?,
        now: Date
    ) throws -> GoogleGrant {
        let object = GoogleJSON.object(response.body)
        guard response.status == 200 else {
            // `invalid_grant`: the sign-in was withdrawn, or has run out.
            if response.status == 400, GoogleJSON.text(object, "error") == "invalid_grant" {
                throw GoogleSignInError.refused
            }
            throw GoogleSignInError.failed(GoogleJSON.errorMessage(response.body))
        }
        guard let access = GoogleJSON.text(object, "access_token"),
              let refresh = GoogleJSON.text(object, "refresh_token") ?? previous?.refreshToken
        else {
            throw GoogleSignInError.failed("Google did not return a sign-in.")
        }
        let lifetime = (object?["expires_in"] as? Double) ?? 3600
        let scopes = GoogleJSON.text(object, "scope")?
            .split(separator: " ")
            .map(String.init)
            ?? previous?.scopes
            ?? []
        let address = GoogleJSON.text(object, "id_token").flatMap { Self.email(fromIDToken: $0) }
            ?? previous?.email
        return GoogleGrant(
            refreshToken: refresh,
            accessToken: access,
            expiresAt: now.addingTimeInterval(lifetime),
            scopes: scopes,
            email: address
        )
    }

    /// The address in an id token. It came straight from Google over TLS, so
    /// it is read, not verified.
    static func email(fromIDToken token: String) -> String? {
        let parts = token.split(separator: ".")
        guard parts.count == 3 else { return nil }
        var payload = String(parts[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while payload.count % 4 != 0 {
            payload.append("=")
        }
        guard let data = Data(base64Encoded: payload) else { return nil }
        return GoogleJSON.text(GoogleJSON.object(data), "email")
    }
}

#if canImport(CryptoKit)
/// One sign-in attempt: what must be remembered between opening Google's
/// page and reading what it returns.
public struct GoogleSignInAttempt: Sendable {
    public let verifier: String
    public let state: String

    public init() {
        self.init(verifier: Self.random(), state: Self.random())
    }

    init(verifier: String, state: String) {
        self.verifier = verifier
        self.state = state
    }

    /// PKCE S256 challenge (RFC 7636).
    public var challenge: String {
        Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    private static func random() -> String {
        base64URL(Data((0..<32).map { _ in UInt8.random(in: 0...255) }))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
#endif

/// The account's Google sign-in on this phone: reads and keeps the grant,
/// and hands out a token that works, asking Google for a new one when the
/// last has run out.
public actor GoogleTokenSource {
    /// A token this close to running out is replaced before it is used.
    static let margin: TimeInterval = 60

    private let client: GoogleClient
    private let secrets: MobileSecretStore
    private let secretName: String
    private let send: GoogleHTTPSend
    private let now: @Sendable () -> Date
    /// A refresh under way, so two callers do not both ask Google.
    private var refreshing: Task<GoogleGrant, Error>?

    public init(
        client: GoogleClient,
        secrets: MobileSecretStore,
        secretName: String,
        send: @escaping GoogleHTTPSend,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.client = client
        self.secrets = secrets
        self.secretName = secretName
        self.send = send
        self.now = now
    }

    /// The grant kept under a name; nil when there is none.
    public static func storedGrant(in secrets: MobileSecretStore, named name: String) -> GoogleGrant? {
        guard let text = (try? secrets.load(name)) ?? nil else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(GoogleGrant.self, from: Data(text.utf8))
    }

    public func grant() -> GoogleGrant? {
        Self.storedGrant(in: secrets, named: secretName)
    }

    public func save(_ grant: GoogleGrant) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let data = try encoder.encode(grant)
        try secrets.save(String(decoding: data, as: UTF8.self), as: secretName)
    }

    public func clear() {
        try? secrets.clear(secretName)
    }

    /// Finishes a sign-in: trades the code for tokens and keeps them.
    public func finishSignIn(code: String, verifier: String) async throws -> GoogleGrant {
        let response = try await send(GoogleOAuth.exchangeRequest(client: client, code: code, verifier: verifier))
        let grant = try GoogleOAuth.grant(from: response, previous: nil, now: now())
        try save(grant)
        return grant
    }

    /// A token Google accepts now.
    public func accessToken() async throws -> String {
        guard let grant = grant() else { throw GoogleSignInError.signedOut }
        if let token = grant.accessToken, let expiresAt = grant.expiresAt,
           expiresAt.timeIntervalSince(now()) > Self.margin {
            return token
        }
        if let refreshing {
            return try await Self.token(of: refreshing.value)
        }
        let task = Task { [client, send, now] in
            let response = try await send(
                GoogleOAuth.refreshRequest(client: client, refreshToken: grant.refreshToken)
            )
            return try GoogleOAuth.grant(from: response, previous: grant, now: now())
        }
        refreshing = task
        defer { refreshing = nil }
        let fresh = try await task.value
        try save(fresh)
        return try Self.token(of: fresh)
    }

    /// Proof of who the account is, for a service that has to know the
    /// address without being able to read its mail: Google's signed
    /// statement of it. Asked for afresh, since one lasts an hour.
    public func idToken() async throws -> String {
        guard let grant = grant() else { throw GoogleSignInError.signedOut }
        let response = try await send(
            GoogleOAuth.refreshRequest(client: client, refreshToken: grant.refreshToken)
        )
        // The same answer carries a new access token, which is kept.
        try save(try GoogleOAuth.grant(from: response, previous: grant, now: now()))
        guard let token = GoogleJSON.text(GoogleJSON.object(response.body), "id_token"), !token.isEmpty else {
            throw GoogleSignInError.failed("Google did not say who is signed in.")
        }
        return token
    }

    private static func token(of grant: GoogleGrant) throws -> String {
        guard let token = grant.accessToken else { throw GoogleSignInError.signedOut }
        return token
    }
}
