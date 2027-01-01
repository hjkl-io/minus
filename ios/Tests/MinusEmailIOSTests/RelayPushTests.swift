import MinusEmailCore
import XCTest
@testable import MinusEmailIOS
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class RelayPushTests: XCTestCase {
    /// What was asked of the relay and of Gmail, in order.
    private final class Record: @unchecked Sendable {
        private let lock = NSLock()
        private var kept: [String] = []
        private var bodies: [[String: Any]] = []

        func note(_ line: String, body: [String: Any]? = nil) {
            lock.lock()
            defer { lock.unlock() }
            kept.append(line)
            if let body {
                bodies.append(body)
            }
        }

        var lines: [String] {
            lock.lock()
            defer { lock.unlock() }
            return kept
        }

        var lastBody: [String: Any] {
            lock.lock()
            defer { lock.unlock() }
            return bodies.last ?? [:]
        }
    }

    private func relay(_ record: Record, status: Int = 200, answer: String = #"{"topic":"projects/p/topics/t"}"#) -> RelayPush {
        RelayPush(
            relay: URL(string: "https://relay.example")!,
            idToken: { "id-token" },
            watch: { topic in record.note("watch \(topic)") },
            send: { request in
                let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
                record.note("\(request.httpMethod ?? "") \(request.url?.absoluteString ?? "")", body: body)
                return GoogleHTTPResponse(status: status, body: Data(answer.utf8))
            }
        )
    }

    private let input = RegisterDeviceInput(
        token: "abcd",
        platform: .ios,
        environment: .production,
        bundleId: "email.minus.app",
        relayKey: nil,
        alertKey: nil
    )

    func testRegisteringTellsTheRelayThenAsksGmailToAnnounceToItsTopic() async throws {
        let record = Record()
        let registration = try await relay(record).registerDevice(input)

        XCTAssertEqual(record.lines, [
            "POST https://relay.example/v1/devices",
            "watch projects/p/topics/t",
        ])
        XCTAssertEqual(record.lastBody["idToken"] as? String, "id-token")
        XCTAssertEqual(record.lastBody["deviceToken"] as? String, "abcd")
        XCTAssertEqual(record.lastBody["environment"] as? String, "production")
        XCTAssertEqual(record.lastBody["bundleId"] as? String, "email.minus.app")
        XCTAssertEqual(registration.environment, .production)
    }

    func testARelayThatRefusesIsAnErrorAndGmailIsNotAsked() async {
        let record = Record()
        do {
            _ = try await relay(record, status: 401, answer: #"{"error":"The sign-in could not be confirmed."}"#)
                .registerDevice(input)
            XCTFail("expected an error")
        } catch let error as GoogleAPIError {
            XCTAssertEqual(error.status, 401)
            XCTAssertEqual(error.message, "The sign-in could not be confirmed.")
        } catch {
            XCTFail("unexpected \(error)")
        }
        XCTAssertEqual(record.lines, ["POST https://relay.example/v1/devices"])
    }

    func testUnregisteringAsksTheRelayAndLeavesGmailAlone() async throws {
        let record = Record()
        let removed = try await relay(record, answer: #"{"removed":true}"#).unregisterDevice(token: "abcd")
        XCTAssertTrue(removed)
        XCTAssertEqual(record.lines, ["DELETE https://relay.example/v1/devices"])
        XCTAssertEqual(record.lastBody["deviceToken"] as? String, "abcd")
    }

    // MARK: - A key for a mail server

    func testADeviceAsksTheRelayForAKeyToGiveItsServer() async throws {
        let record = Record()
        let key = try await RelayPush.serverKey(
            relay: URL(string: "https://relay.example")!,
            deviceToken: "abcd",
            environment: .sandbox,
            bundleId: "email.minus.app",
            renewing: "old-key",
            send: { request in
                let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
                record.note("\(request.httpMethod ?? "") \(request.url?.absoluteString ?? "")", body: body)
                return GoogleHTTPResponse(status: 200, body: Data(#"{"key":"new-key"}"#.utf8))
            }
        )
        XCTAssertEqual(key, "new-key")
        XCTAssertEqual(record.lines, ["POST https://relay.example/v1/server-devices"])
        XCTAssertEqual(record.lastBody["deviceToken"] as? String, "abcd")
        XCTAssertEqual(record.lastBody["environment"] as? String, "sandbox")
        XCTAssertEqual(record.lastBody["key"] as? String, "old-key")
    }

    func testARelayThatGivesNoKeyIsAnError() async {
        do {
            _ = try await RelayPush.serverKey(
                relay: URL(string: "https://relay.example")!,
                deviceToken: "abcd",
                environment: .production,
                bundleId: "other.app",
                renewing: nil,
                send: { _ in GoogleHTTPResponse(status: 403, body: Data(#"{"error":"Not served."}"#.utf8)) }
            )
            XCTFail("expected an error")
        } catch let error as GoogleAPIError {
            XCTAssertEqual(error.status, 403)
        } catch {
            XCTFail("unexpected \(error)")
        }
    }
}
