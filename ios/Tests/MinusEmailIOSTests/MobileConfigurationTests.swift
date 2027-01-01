import Foundation
import XCTest
@testable import MinusEmailIOS

final class MobileConfigurationTests: XCTestCase {
    private func makeDefaults() -> UserDefaults {
        let suite = "minus-ios-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    func testEndpointNormalizationAcceptsHostsOriginsAndGraphQLURLs() {
        XCTAssertEqual(MobileEndpoint.normalized("minus.example"), "https://minus.example")
        XCTAssertEqual(MobileEndpoint.normalized("https://minus.example/"), "https://minus.example")
        XCTAssertEqual(
            MobileEndpoint.normalized("https://minus.example/graphql"),
            "https://minus.example"
        )
        XCTAssertEqual(MobileEndpoint.normalized("localhost:8080"), "http://localhost:8080")
        XCTAssertEqual(MobileEndpoint.normalized("127.0.0.1:8080/graphql/"), "http://127.0.0.1:8080")
        XCTAssertEqual(MobileEndpoint.normalized("   "), "")
    }

    func testEndpointBuildsTheGraphQLURL() {
        let endpoint = MobileEndpoint(rawValue: "minus.example")
        XCTAssertEqual(endpoint.graphQLURL?.absoluteString, "https://minus.example/graphql")
        XCTAssertTrue(endpoint.isValid)
        XCTAssertFalse(MobileEndpoint(rawValue: "").isValid)
    }

    func testSessionTokenLivesInTheSecretStoreNotUserDefaults() throws {
        let defaults = makeDefaults()
        let secrets = InMemorySecretStore()
        let configuration = MobileConfiguration(defaults: defaults, secrets: secrets)

        try configuration.saveSession(
            token: "session-token",
            accountId: "account-1",
            email: "me@example.com"
        )

        XCTAssertEqual(configuration.sessionToken, "session-token")
        XCTAssertEqual(configuration.accountId, "account-1")
        XCTAssertEqual(configuration.accountEmail, "me@example.com")
        XCTAssertTrue(configuration.hasLaunched)
        XCTAssertFalse(
            defaults.dictionaryRepresentation().values.contains { "\($0)" == "session-token" }
        )

        configuration.clearSession()
        XCTAssertNil(configuration.sessionToken)
        XCTAssertNil(configuration.accountId)
    }

    func testDemoFlagsCanBeCleared() {
        let configuration = MobileConfiguration(defaults: makeDefaults(), secrets: InMemorySecretStore())
        configuration.demoMode = true
        configuration.demoSeeded = true
        configuration.clearDemoFlags()
        XCTAssertFalse(configuration.demoMode)
        XCTAssertFalse(configuration.demoSeeded)
    }

    func testTheSignatureIsAddedUnlessTurnedOff() {
        let configuration = MobileConfiguration(defaults: makeDefaults(), secrets: InMemorySecretStore())
        XCTAssertTrue(configuration.addSignature)
        configuration.addSignature = false
        XCTAssertFalse(configuration.addSignature)
    }

    func testPendingDeviceTokenIsKeptLocallyUntilThePushPipelineExists() {
        let configuration = MobileConfiguration(defaults: makeDefaults(), secrets: InMemorySecretStore())
        XCTAssertNil(configuration.pendingDeviceToken)
        configuration.pendingDeviceToken = "abcd"
        XCTAssertEqual(configuration.pendingDeviceToken, "abcd")
    }

    /// An install from before there were accounts keeps every name it had.
    func testTheFirstAccountUsesTheNamesFromBeforeAccounts() throws {
        let defaults = makeDefaults()
        let secrets = InMemorySecretStore()
        let configuration = MobileConfiguration(defaults: defaults, secrets: secrets)
        XCTAssertEqual(configuration.accountKeys, [MobileConfiguration.primaryAccount])
        XCTAssertEqual(configuration.currentAccountKey, MobileConfiguration.primaryAccount)

        configuration.endpointText = "https://mail.example.com"
        try configuration.saveSession(token: "first-token", accountId: "a1", email: "first@example.com")

        XCTAssertEqual(defaults.string(forKey: "minus.ios.endpoint"), "https://mail.example.com")
        XCTAssertEqual(defaults.string(forKey: "minus.ios.accountEmail"), "first@example.com")
        XCTAssertEqual(try secrets.load("session"), "first-token")
        XCTAssertEqual(try secrets.loadToken(), "first-token")
    }

    func testEachAccountHasItsOwnServerSessionAndAddress() throws {
        let secrets = InMemorySecretStore()
        let configuration = MobileConfiguration(defaults: makeDefaults(), secrets: secrets)
        configuration.endpointText = "https://one.example.com"
        try configuration.saveSession(token: "first-token", accountId: "a1", email: "first@example.com")
        configuration.lastSyncAt = Date(timeIntervalSince1970: 100)

        let second = configuration.addAccount(key: "second")
        // Adding an account does not switch to it.
        XCTAssertEqual(configuration.currentAccountKey, MobileConfiguration.primaryAccount)
        configuration.currentAccountKey = second
        XCTAssertNil(configuration.sessionToken)
        XCTAssertNil(configuration.accountEmail)
        XCTAssertNil(configuration.lastSyncAt)
        XCTAssertEqual(configuration.endpointText, MobileConfiguration.defaultEndpoint)

        configuration.endpointText = "https://two.example.com"
        try configuration.saveSession(token: "second-token", accountId: "a2", email: "second@example.com")
        XCTAssertEqual(try secrets.load("session.second"), "second-token")

        configuration.currentAccountKey = MobileConfiguration.primaryAccount
        XCTAssertEqual(configuration.sessionToken, "first-token")
        XCTAssertEqual(configuration.accountEmail, "first@example.com")
        XCTAssertEqual(configuration.endpointText, "https://one.example.com")
        XCTAssertEqual(configuration.lastSyncAt, Date(timeIntervalSince1970: 100))
        XCTAssertEqual(configuration.accountKeys, [MobileConfiguration.primaryAccount, "second"])
    }

    func testAConfigurationTiedToAnAccountSpeaksOnlyForIt() throws {
        let configuration = MobileConfiguration(defaults: makeDefaults(), secrets: InMemorySecretStore())
        try configuration.saveSession(token: "first-token", accountId: "a1", email: "first@example.com")
        let second = configuration.tied(to: configuration.addAccount(key: "second"))
        try second.saveSession(token: "second-token", accountId: "a2", email: "second@example.com")

        // Each sees its own, whichever account is the one on screen.
        XCTAssertEqual(second.currentAccountKey, "second")
        XCTAssertEqual(second.sessionToken, "second-token")
        XCTAssertEqual(configuration.sessionToken, "first-token")
        XCTAssertEqual(configuration.email(of: "second"), "second@example.com")
        XCTAssertEqual(configuration.accountId(of: "second"), "a2")

        // A tied configuration cannot be pointed elsewhere.
        second.currentAccountKey = MobileConfiguration.primaryAccount
        XCTAssertEqual(second.currentAccountKey, "second")

        configuration.show(accountKey: "second")
        XCTAssertEqual(configuration.lastShownAccountKey, "second")
        XCTAssertEqual(second.lastShownAccountKey, "second")
    }

    func testSigningOutOfOneAccountLeavesTheOther() throws {
        let configuration = MobileConfiguration(defaults: makeDefaults(), secrets: InMemorySecretStore())
        try configuration.saveSession(token: "first-token", accountId: "a1", email: "first@example.com")
        configuration.currentAccountKey = configuration.addAccount(key: "second")
        try configuration.saveSession(token: "second-token", accountId: "a2", email: "second@example.com")

        configuration.clearSession()
        XCTAssertNil(configuration.sessionToken)
        configuration.currentAccountKey = MobileConfiguration.primaryAccount
        XCTAssertEqual(configuration.sessionToken, "first-token")
    }

    func testAForgottenAccountLeavesNothingBehind() throws {
        let defaults = makeDefaults()
        let secrets = InMemorySecretStore()
        let configuration = MobileConfiguration(defaults: defaults, secrets: secrets)
        configuration.currentAccountKey = configuration.addAccount(key: "second")
        configuration.endpointText = "https://two.example.com"
        try configuration.saveSession(token: "second-token", accountId: "a2", email: "second@example.com")

        configuration.removeAccount("second")
        XCTAssertEqual(configuration.accountKeys, [MobileConfiguration.primaryAccount])
        XCTAssertEqual(configuration.currentAccountKey, MobileConfiguration.primaryAccount)
        XCTAssertNil(try secrets.load("session.second"))
        XCTAssertNil(defaults.string(forKey: "minus.ios.endpoint.second"))
        XCTAssertNil(defaults.string(forKey: "minus.ios.accountEmail.second"))
    }

    func testAnAccountIsOnAServerUntilItSignsInOnThePhone() throws {
        let secrets = InMemorySecretStore()
        let configuration = MobileConfiguration(defaults: makeDefaults(), secrets: secrets)
        XCTAssertEqual(configuration.setup, .server)
        XCTAssertFalse(configuration.isSignedIn)

        try configuration.saveSession(token: "session-1", accountId: "a1", email: "me@example.com")
        XCTAssertTrue(configuration.isSignedIn)

        // A Google sign-in for the calendar alone does not move the mail.
        let grant = GoogleGrant(refreshToken: "r", scopes: GoogleScope.calendar, email: "me@example.com")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        try secrets.save(String(decoding: try encoder.encode(grant), as: UTF8.self), as: configuration.googleSecretName)
        XCTAssertEqual(configuration.setup, .server)

        configuration.usePhone(email: "Me@Example.com")
        XCTAssertEqual(configuration.setup, .phone)
        XCTAssertNil(configuration.sessionToken)
        XCTAssertEqual(configuration.accountEmail, "Me@Example.com")
        XCTAssertEqual(configuration.accountId, "me@example.com")
        // The sign-in it has does not cover mail.
        XCTAssertFalse(configuration.isSignedIn)

        let whole = GoogleGrant(refreshToken: "r", scopes: GoogleScope.phone, email: "me@example.com")
        try secrets.save(String(decoding: try encoder.encode(whole), as: UTF8.self), as: configuration.googleSecretName)
        XCTAssertTrue(configuration.isSignedIn)

        configuration.clearSession()
        XCTAssertEqual(configuration.setup, .server)
        XCTAssertFalse(configuration.isSignedIn)
        XCTAssertNil(configuration.googleGrant)
    }

    /// Each account says for itself who does its mail work.
    func testTheSetupIsKeptPerAccount() {
        let configuration = MobileConfiguration(defaults: makeDefaults(), secrets: InMemorySecretStore())
        configuration.usePhone(email: "first@example.com")
        configuration.currentAccountKey = configuration.addAccount(key: "second")
        XCTAssertEqual(configuration.setup, .server)
        configuration.currentAccountKey = MobileConfiguration.primaryAccount
        XCTAssertEqual(configuration.setup, .phone)
    }

    /// The switch is refused for a key that is not an account.
    func testOnlyAnAccountCanBeTheCurrentOne() {
        let configuration = MobileConfiguration(defaults: makeDefaults(), secrets: InMemorySecretStore())
        configuration.currentAccountKey = "nobody"
        XCTAssertEqual(configuration.currentAccountKey, MobileConfiguration.primaryAccount)
    }
}
