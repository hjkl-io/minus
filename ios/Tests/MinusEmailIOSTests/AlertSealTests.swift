import XCTest
@testable import MinusEmailIOS

#if canImport(CryptoKit) || canImport(Crypto)
final class AlertSealTests: XCTestCase {
    /// The bytes 1 to 32: the private key whose public half the server's
    /// `seal::tests::print_a_vector` seals for.
    private let privateKey = Data((1...32).map { UInt8($0) })

    func testThePublicHalfIsWhatTheServerSealsFor() {
        XCTAssertEqual(
            AlertSeal.publicKey(of: privateKey),
            "B6N8vBQgk8i3VdwbEOhstCY3StFqqFPtC9_AsrhtHHw"
        )
    }

    /// Sealed by the server's own code, so the two agree on every step.
    func testAnAlertTheServerSealedOpens() throws {
        let sealed = "AUg84rWRadhoH_TzpHTHMnvCU35lsOjHfWKe1kE35dcFc8vN1bSwU1ly6XmCPah2Sl5L6RLi3PlJ023EkJDzw5xescDra1wlGKEoMuPlj-ZEx269a2s3Irw0gYXsXxgq4mjmwvbkUdtH"
        let opened = try XCTUnwrap(AlertSeal.open(sealed, privateKey: privateKey))
        XCTAssertEqual(
            AlertSeal.fields(opened),
            ["title": "Maya Chen", "body": "Launch review"]
        )
    }

    func testWhatIsSealedForADeviceOnlyThatDeviceOpens() throws {
        let own = AlertSeal.newPrivateKey()
        let other = AlertSeal.newPrivateKey()
        let key = try XCTUnwrap(AlertSeal.publicKey(of: own))
        let text = Data(#"{"title":"Ada","body":"Numbers ✓","threadId":"t1"}"#.utf8)
        let sealed = try XCTUnwrap(AlertSeal.seal(text, for: key))

        XCTAssertEqual(AlertSeal.open(sealed, privateKey: own), text)
        XCTAssertNil(AlertSeal.open(sealed, privateKey: other))
        XCTAssertNotEqual(sealed, AlertSeal.seal(text, for: key))
        XCTAssertFalse(sealed.contains("Ada"))
    }

    func testAChangedOrCutAlertDoesNotOpen() throws {
        let own = AlertSeal.newPrivateKey()
        let key = try XCTUnwrap(AlertSeal.publicKey(of: own))
        let sealed = try XCTUnwrap(AlertSeal.seal(Data("pay 10".utf8), for: key))

        var changed = Array(sealed)
        changed[changed.count - 3] = changed[changed.count - 3] == "A" ? "B" : "A"
        XCTAssertNil(AlertSeal.open(String(changed), privateKey: own))
        XCTAssertNil(AlertSeal.open(String(sealed.prefix(40)), privateKey: own))
        XCTAssertNil(AlertSeal.open("", privateKey: own))
        XCTAssertNil(AlertSeal.open("not sealed at all", privateKey: own))
        // Another version of the form is not guessed at.
        XCTAssertNil(AlertSeal.open("Ag" + sealed.dropFirst(2), privateKey: own))
        XCTAssertNil(AlertSeal.seal(Data(), for: "short"))
    }

    func testOnlyTextFieldsAreTakenFromAnAlert() {
        XCTAssertEqual(
            AlertSeal.fields(Data(#"{"title":"T","n":3,"threadId":"t"}"#.utf8)),
            ["title": "T", "threadId": "t"]
        )
        XCTAssertNil(AlertSeal.fields(Data("[1]".utf8)))
    }
}
#endif
