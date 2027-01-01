import XCTest
@testable import MinusEmailCore

final class PushPayloadTests: XCTestCase {
    func testDecodesVisibleAlertPayload() throws {
        let payload = try XCTUnwrap(PushPayload(userInfo: [
            "aps": [
                "alert": ["title": "Quarterly plan", "body": "Numbers attached"],
                "sound": "default",
                "thread-id": "thread-1",
            ],
            "cursor": "42",
            "accountId": "account-1",
            "eventAt": "2026-11-17T16:00:00.250Z",
            "messageId": "message-1",
            "threadId": "thread-1",
        ]))

        XCTAssertEqual(payload.kind, .alert)
        XCTAssertEqual(payload.cursor, "42")
        XCTAssertEqual(payload.accountId, "account-1")
        XCTAssertEqual(payload.messageId, "message-1")
        XCTAssertEqual(payload.threadId, "thread-1")
        XCTAssertEqual(
            payload.eventAt,
            GraphQLDateTime.parse("2026-11-17T16:00:00.250Z")
        )
    }

    func testDecodesSilentPayloadWithoutVisibleFields() throws {
        let payload = try XCTUnwrap(PushPayload(userInfo: [
            "aps": ["content-available": 1],
            "cursor": "99",
            "accountId": "account-1",
            "eventAt": "2026-11-17T16:00:00+00:00",
        ]))

        XCTAssertEqual(payload.kind, .silent)
        XCTAssertEqual(payload.cursor, "99")
        XCTAssertNil(payload.threadId)
        XCTAssertNil(payload.messageId)
        XCTAssertNotNil(payload.eventAt)
    }

    func testIgnoresPayloadsWithoutAKnownPushKind() {
        XCTAssertNil(PushPayload(userInfo: ["aps": ["badge": 3]]))
        XCTAssertNil(PushPayload(userInfo: [:] as [AnyHashable: Any]))
    }

    func testDeliveryUsesTheServerEventTime() throws {
        let eventAt = Date(timeIntervalSince1970: 1_700_000_000)
        let payload = try XCTUnwrap(PushPayload(userInfo: [
            "aps": ["alert": ["title": "New mail"]],
            "eventAt": "2023-11-14T22:13:20.000Z",
        ]))
        XCTAssertEqual(payload.eventAt, eventAt)
        XCTAssertEqual(
            try XCTUnwrap(
                payload.deliveryMilliseconds(deliveredAt: eventAt.addingTimeInterval(1.25))
            ),
            1_250,
            accuracy: 0.001
        )
    }

    func testDeliveryClampsClockSkewAndRequiresEventAt() throws {
        let eventAt = Date(timeIntervalSince1970: 1_700_000_000)
        let payload = try XCTUnwrap(PushPayload(userInfo: [
            "aps": ["alert": ["title": "New mail"]],
            "eventAt": "2023-11-14T22:13:20.000Z",
        ]))
        XCTAssertEqual(
            payload.deliveryMilliseconds(deliveredAt: eventAt.addingTimeInterval(-4)),
            0
        )

        let withoutEvent = try XCTUnwrap(PushPayload(userInfo: [
            "aps": ["alert": ["title": "New mail"]],
        ]))
        XCTAssertNil(withoutEvent.deliveryMilliseconds(deliveredAt: eventAt))
    }

    func testDeviceTokenUsesLowercaseHex() {
        let data = Data([0x00, 0x0a, 0xab, 0xff])
        XCTAssertEqual(PushToken.hexString(from: data), "000aabff")
    }

    func testPushedCursorIsWatermarkNotTheFetchCursor() {
        let payload = PushPayload(kind: .silent, cursor: "99", eventAt: nil)
        XCTAssertTrue(payload.shouldFetchMailbox(localCursor: "42"))
        XCTAssertTrue(payload.shouldFetchMailbox(localCursor: nil))
        XCTAssertFalse(payload.shouldFetchMailbox(localCursor: "99"))

        let withoutCursor = PushPayload(kind: .silent)
        XCTAssertTrue(withoutCursor.shouldFetchMailbox(localCursor: "42"))
    }

    func testRegistrationRoundTripsThroughJSON() throws {
        let registration = PushDeviceRegistration(
            token: "000aabff",
            platform: .macos,
            environment: .sandbox,
            bundleId: "email.minus.app",
            accountId: "account-1"
        )
        let data = try JSONEncoder().encode(registration)
        XCTAssertEqual(try JSONDecoder().decode(PushDeviceRegistration.self, from: data), registration)
    }
}
