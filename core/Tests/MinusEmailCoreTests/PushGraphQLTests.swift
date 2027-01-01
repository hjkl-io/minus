import XCTest
@testable import MinusEmailCore

final class PushGraphQLTests: XCTestCase {
    func testRegisterDeviceEncodesTheMacRegistration() async throws {
        let transport = RecordingTransport(response: """
        {"data":{"registerDevice":{
          "id":"device-1","platform":"MACOS","environment":"SANDBOX",
          "topic":"email.minus.app",
          "viaRelay":false,"createdAt":"2026-11-17T16:00:00.000Z","lastSeenAt":"2026-11-17T16:00:01.000Z"
        }}}
        """)
        let client = GraphQLClient(transport: transport)
        let input = RegisterDeviceInput(
            token: "000aabff",
            platform: .macos,
            environment: .sandbox,
            bundleId: "email.minus.app",
            relayKey: nil,
            alertKey: nil
        )

        let device = try await client.registerDevice(input)
        XCTAssertEqual(device.id, "device-1")
        XCTAssertEqual(device.platform, .macos)
        XCTAssertEqual(device.environment, .sandbox)
        XCTAssertEqual(device.topic, "email.minus.app")

        let requests = await transport.requests
        let request = try XCTUnwrap(requests.first)
        XCTAssertEqual(request.operationName, "RegisterDevice")
        XCTAssertTrue(request.query.contains("registerDevice(input: $input)"))
        let body = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: request.variables) as? [String: Any]
        )
        let encoded = try XCTUnwrap(body["input"] as? [String: Any])
        XCTAssertEqual(encoded["token"] as? String, "000aabff")
        XCTAssertEqual(encoded["platform"] as? String, "MACOS")
        XCTAssertEqual(encoded["environment"] as? String, "SANDBOX")
        XCTAssertEqual(encoded["bundleId"] as? String, "email.minus.app")
    }

    func testUnregisterDeviceDecodesTheBoolean() async throws {
        let client = GraphQLClient(transport: StubTransport(response: """
        {"data":{"unregisterDevice":true}}
        """))
        let removed = try await client.unregisterDevice(token: "000aabff")
        XCTAssertTrue(removed)
    }

    func testPushDeliveryStatsDecodesTheServerSlice() async throws {
        let client = GraphQLClient(transport: StubTransport(response: """
        {"data":{"pushDeliveryStats":{
          "windowSeconds":3600,"total":5,"accepted":4,"failed":1,"unregistered":0,
          "p50Milliseconds":300.5,"p95Milliseconds":900.0,
          "lastSentAt":"2026-11-17T16:00:01.000Z"
        }}}
        """))
        let stats = try await client.pushDeliveryStats(windowSeconds: 3_600)
        XCTAssertEqual(stats.windowSeconds, 3_600)
        XCTAssertEqual(stats.total, 5)
        XCTAssertEqual(stats.accepted, 4)
        XCTAssertEqual(stats.failed, 1)
        XCTAssertEqual(stats.p50Milliseconds, 300.5)
        XCTAssertEqual(stats.p95Milliseconds, 900.0)
        XCTAssertNotNil(stats.lastSentAt?.date)
    }
}
