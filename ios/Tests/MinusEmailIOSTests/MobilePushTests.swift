import XCTest
@testable import MinusEmailIOS

final class MobilePushTests: XCTestCase {
    func testThreadEventCarriesItsThreadID() {
        let payload = MobilePush.parse(userInfo: [
            "minus": ["event": "thread", "threadId": "thread-42"],
        ])
        XCTAssertEqual(payload?.event, .thread("thread-42"))
    }

    func testMailboxEventOnlyNeedsTheEventName() {
        let payload = MobilePush.parse(userInfo: ["minus": ["event": "mailbox"]])
        XCTAssertEqual(payload?.event, .mailbox)
    }

    func testOutboxEventCarriesAnOptionalQueueID() {
        let withID = MobilePush.parse(userInfo: [
            "minus": ["event": "outbox", "queueId": "queue-9"],
        ])
        XCTAssertEqual(withID?.event, .outbox(queueId: "queue-9"))

        let withoutID = MobilePush.parse(userInfo: ["minus": ["event": "outbox"]])
        XCTAssertEqual(withoutID?.event, .outbox(queueId: nil))
    }

    func testServerAlertOpensItsThread() {
        let payload = MobilePush.event(userInfo: [
            "aps": ["alert": ["title": "Lunch", "body": "Friday?"], "sound": "default"],
            "cursor": "42",
            "threadId": "thread-7",
            "messageId": "message-9",
        ])
        XCTAssertEqual(payload?.event, .thread("thread-7"))
    }

    func testServerSilentPushOnlyRefreshes() {
        let payload = MobilePush.event(userInfo: [
            "aps": ["content-available": 1],
            "cursor": "42",
        ])
        XCTAssertEqual(payload?.event, .mailbox)
    }

    func testOwnEnvelopeStillWinsAndUnknownIsDropped() {
        let own = MobilePush.event(userInfo: ["minus": ["event": "outbox", "queueId": "q"]])
        XCTAssertEqual(own?.event, .outbox(queueId: "q"))
        XCTAssertNil(MobilePush.event(userInfo: ["other": "payload"]))
    }

    func testForegroundDeliveryNeverNavigates() {
        let thread = MinusEmailPushPayload(event: .thread("thread-7"))
        XCTAssertEqual(MobilePush.withoutNavigation(thread).event, .mailbox)
        let outbox = MinusEmailPushPayload(event: .outbox(queueId: "q"))
        XCTAssertEqual(MobilePush.withoutNavigation(outbox).event, .outbox(queueId: "q"))
    }

    func testUnknownAndMalformedPayloadsAreDroppedNotGuessed() {
        XCTAssertNil(MobilePush.parse(userInfo: [:]))
        XCTAssertNil(MobilePush.parse(userInfo: ["aps": ["alert": "hi"]]))
        XCTAssertNil(MobilePush.parse(userInfo: ["minus": ["event": "surprise"]]))
        XCTAssertNil(MobilePush.parse(userInfo: ["minus": ["event": "thread"]]))
        XCTAssertNil(MobilePush.parse(userInfo: ["minus": ["event": "thread", "threadId": "  "]]))
    }

    func testDeviceTokenHexIsLowercaseAndLossless() {
        let data = Data([0x00, 0x01, 0xAB, 0xFF])
        XCTAssertEqual(MobilePush.deviceTokenHex(data), "0001abff")
        XCTAssertEqual(MobilePush.deviceTokenHex(Data()), "")
    }

    func testUserInfoRoundTripsEveryEvent() {
        let events: [MinusEmailPushPayload.Event] = [
            .thread("thread-1"),
            .mailbox,
            .outbox(queueId: nil),
            .outbox(queueId: "queue-2"),
        ]
        for event in events {
            let payload = MobilePush.parse(userInfo: MobilePush.userInfo(forEvent: event))
            XCTAssertEqual(payload?.event, event)
        }
    }
}
