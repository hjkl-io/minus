import MinusEmailCore
import XCTest
@testable import MinusEmailIOS
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Answers requests from a list, and remembers what was asked.
final class ScriptedGoogle: @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [GoogleHTTPResponse]
    private var requests: [URLRequest] = []

    init(_ answers: [GoogleHTTPResponse]) {
        self.answers = answers
    }

    static func json(_ object: [String: Any], status: Int = 200) -> GoogleHTTPResponse {
        GoogleHTTPResponse(status: status, body: try! JSONSerialization.data(withJSONObject: object))
    }

    var send: GoogleHTTPSend {
        { [self] request in answer(request) }
    }

    private func answer(_ request: URLRequest) -> GoogleHTTPResponse {
        lock.lock()
        defer { lock.unlock() }
        requests.append(request)
        guard !answers.isEmpty else {
            return GoogleHTTPResponse(status: 500, body: Data("nothing scripted".utf8))
        }
        return answers.removeFirst()
    }

    var asked: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return requests
    }

    static func body(_ request: URLRequest) -> String {
        String(decoding: request.httpBody ?? Data(), as: UTF8.self)
    }
}

final class GoogleSignInTests: XCTestCase {
    private let client = GoogleClient(clientID: "1234-abc.apps.googleusercontent.com")!
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testAClientIDGivesTheAddressGoogleReturnsTo() {
        XCTAssertEqual(client.callbackScheme, "com.googleusercontent.apps.1234-abc")
        XCTAssertEqual(client.redirectURI, "com.googleusercontent.apps.1234-abc:/oauth2redirect")
        XCTAssertNil(GoogleClient(clientID: ""))
        XCTAssertNil(GoogleClient(clientID: "not a client id"))
        XCTAssertNil(GoogleClient(clientID: ".apps.googleusercontent.com"))
    }

    func testTheSignInPageIsAskedForWithTheChallengeAndNoSecret() throws {
        let url = try XCTUnwrap(GoogleOAuth.authorizationURL(
            client: client,
            scopes: GoogleScope.calendar,
            challenge: "challenge-1",
            state: "state-1",
            loginHint: "me@example.com"
        ))
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first(where: { $0.name == name })?.value }
        XCTAssertEqual(url.host, "accounts.google.com")
        XCTAssertEqual(value("client_id"), client.clientID)
        XCTAssertEqual(value("redirect_uri"), client.redirectURI)
        XCTAssertEqual(value("response_type"), "code")
        XCTAssertEqual(value("code_challenge"), "challenge-1")
        XCTAssertEqual(value("code_challenge_method"), "S256")
        XCTAssertEqual(value("state"), "state-1")
        XCTAssertEqual(value("login_hint"), "me@example.com")
        XCTAssertEqual(value("scope"), GoogleScope.calendar.joined(separator: " "))
        XCTAssertNil(value("client_secret"))
    }

    func testOnlyAnAnswerToThisAttemptIsAccepted() throws {
        let good = URL(string: "com.googleusercontent.apps.1234-abc:/oauth2redirect?state=state-1&code=4%2Fabc")!
        XCTAssertEqual(try GoogleOAuth.code(from: good, state: "state-1"), "4/abc")

        XCTAssertThrowsError(try GoogleOAuth.code(from: good, state: "another")) { error in
            XCTAssertEqual(error as? GoogleSignInError, .badCallback)
        }
        let refused = URL(string: "com.googleusercontent.apps.1234-abc:/oauth2redirect?error=access_denied&state=state-1")!
        XCTAssertThrowsError(try GoogleOAuth.code(from: refused, state: "state-1")) { error in
            XCTAssertEqual(error as? GoogleSignInError, .declined)
        }
    }

    func testTheCodeIsTradedWithTheVerifier() {
        let request = GoogleOAuth.exchangeRequest(client: client, code: "4/abc", verifier: "verifier-1")
        let body = ScriptedGoogle.body(request)
        XCTAssertEqual(request.url?.absoluteString, "https://oauth2.googleapis.com/token")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertTrue(body.contains("grant_type=authorization_code"))
        XCTAssertTrue(body.contains("code=4%2Fabc"))
        XCTAssertTrue(body.contains("code_verifier=verifier-1"))
        XCTAssertTrue(body.contains("redirect_uri=com.googleusercontent.apps.1234-abc%3A%2Foauth2redirect"))
        XCTAssertFalse(body.contains("client_secret"))
    }

    func testThePermissionIsGivenBackByItsRefreshToken() {
        let request = GoogleOAuth.revokeRequest(refreshToken: "refresh-1")

        XCTAssertEqual(request.url?.absoluteString, "https://oauth2.googleapis.com/revoke")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.httpBody.map { String(decoding: $0, as: UTF8.self) }, "token=refresh-1")
    }

    func testGooglesAnswerBecomesAGrantWithWhatWasAgreedTo() throws {
        // header.payload.signature; the payload is {"email":"me@example.com"}.
        let idToken = "e30.eyJlbWFpbCI6Im1lQGV4YW1wbGUuY29tIn0.sig"
        let response = ScriptedGoogle.json([
            "access_token": "access-1",
            "refresh_token": "refresh-1",
            "expires_in": 3599,
            "scope": "email \(GoogleScope.calendarRead)",
            "id_token": idToken,
        ])
        let grant = try GoogleOAuth.grant(from: response, previous: nil, now: now)
        XCTAssertEqual(grant.refreshToken, "refresh-1")
        XCTAssertEqual(grant.accessToken, "access-1")
        XCTAssertEqual(grant.expiresAt, now.addingTimeInterval(3599))
        XCTAssertEqual(grant.email, "me@example.com")
        // The account may agree to less than was asked.
        XCTAssertTrue(grant.has(GoogleScope.calendarRead))
        XCTAssertFalse(grant.has(GoogleScope.calendarEvents))
    }

    func testAWithdrawnSignInIsToldApartFromAFailure() {
        let withdrawn = ScriptedGoogle.json(["error": "invalid_grant", "error_description": "Token has been expired or revoked."], status: 400)
        XCTAssertThrowsError(try GoogleOAuth.grant(from: withdrawn, previous: nil, now: now)) { error in
            XCTAssertEqual(error as? GoogleSignInError, .refused)
        }
        let broken = ScriptedGoogle.json(["error": "internal_failure"], status: 500)
        XCTAssertThrowsError(try GoogleOAuth.grant(from: broken, previous: nil, now: now)) { error in
            XCTAssertEqual(error as? GoogleSignInError, .failed("internal_failure"))
        }
    }

    func testATokenThatStillWorksIsUsedWithoutAskingGoogle() async throws {
        let secrets = InMemorySecretStore()
        let google = ScriptedGoogle([])
        let now = self.now
        let tokens = GoogleTokenSource(client: client, secrets: secrets, secretName: "google", send: google.send, now: { now })
        try await tokens.save(GoogleGrant(
            refreshToken: "refresh-1",
            accessToken: "access-1",
            expiresAt: now.addingTimeInterval(600),
            scopes: [GoogleScope.calendarRead]
        ))
        let token = try await tokens.accessToken()
        XCTAssertEqual(token, "access-1")
        XCTAssertTrue(google.asked.isEmpty)
    }

    func testATokenThatRanOutIsReplacedAndKept() async throws {
        let secrets = InMemorySecretStore()
        let google = ScriptedGoogle([
            ScriptedGoogle.json(["access_token": "access-2", "expires_in": 3600]),
        ])
        let now = self.now
        let tokens = GoogleTokenSource(client: client, secrets: secrets, secretName: "google", send: google.send, now: { now })
        try await tokens.save(GoogleGrant(
            refreshToken: "refresh-1",
            accessToken: "access-1",
            expiresAt: now.addingTimeInterval(30),
            scopes: [GoogleScope.calendarRead],
            email: "me@example.com"
        ))

        let token = try await tokens.accessToken()
        XCTAssertEqual(token, "access-2")
        XCTAssertEqual(google.asked.count, 1)
        XCTAssertTrue(ScriptedGoogle.body(google.asked[0]).contains("refresh_token=refresh-1"))

        // The refresh token, what was agreed to and the account carry over.
        let kept = GoogleTokenSource.storedGrant(in: secrets, named: "google")
        XCTAssertEqual(kept?.refreshToken, "refresh-1")
        XCTAssertEqual(kept?.accessToken, "access-2")
        XCTAssertEqual(kept?.scopes, [GoogleScope.calendarRead])
        XCTAssertEqual(kept?.email, "me@example.com")
    }

    func testWithoutASignInThereIsNoToken() async {
        let tokens = GoogleTokenSource(
            client: client,
            secrets: InMemorySecretStore(),
            secretName: "google",
            send: ScriptedGoogle([]).send
        )
        do {
            _ = try await tokens.accessToken()
            XCTFail("there is no sign-in to make a token from")
        } catch {
            XCTAssertEqual(error as? GoogleSignInError, .signedOut)
        }
    }

    func testTheGoogleSignInIsKeptPerAccountAndGoesWithIt() async throws {
        let secrets = InMemorySecretStore()
        let configuration = MobileConfiguration(
            defaults: UserDefaults(suiteName: "google-sign-in-\(UUID().uuidString)")!,
            secrets: secrets
        )
        XCTAssertEqual(configuration.googleSecretName, "google")
        XCTAssertNil(configuration.googleGrant)

        let tokens = GoogleTokenSource(
            client: client,
            secrets: configuration.secretStore,
            secretName: configuration.googleSecretName,
            send: ScriptedGoogle([]).send
        )
        try await tokens.save(GoogleGrant(refreshToken: "refresh-1", scopes: []))
        XCTAssertEqual(configuration.googleGrant?.refreshToken, "refresh-1")

        configuration.currentAccountKey = configuration.addAccount(key: "second")
        XCTAssertEqual(configuration.googleSecretName, "google.second")
        XCTAssertNil(configuration.googleGrant)

        configuration.currentAccountKey = MobileConfiguration.primaryAccount
        configuration.clearSession()
        XCTAssertNil(configuration.googleGrant)
    }

    #if canImport(CryptoKit)
    /// The example from RFC 7636, appendix B.
    func testTheChallengeIsTheVerifiersHash() {
        let attempt = GoogleSignInAttempt(
            verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk",
            state: "state-1"
        )
        XCTAssertEqual(attempt.challenge, "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        XCTAssertNotEqual(GoogleSignInAttempt().verifier, GoogleSignInAttempt().verifier)
    }
    #endif
}
