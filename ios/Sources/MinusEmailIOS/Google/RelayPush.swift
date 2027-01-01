import MinusEmailCore
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// News of new mail for an account the device reads itself.
///
/// Only the app's publisher can send notifications to it, so one small
/// service, the relay, does that for everyone (the minus-push-relay
/// repository). The device proves its address to the relay with Google's
/// signed statement of it, which gives no access to mail, and asks Gmail
/// to announce changes where the relay hears them. The relay then tells
/// the device "there is news", and the device fetches the mail itself.
public struct RelayPush: PushSending {
    let relay: URL
    /// Google's statement of who is signed in.
    let idToken: @Sendable () async throws -> String
    /// Asks Gmail to announce the mailbox's changes to a topic.
    let watch: @Sendable (String) async throws -> Void
    let send: GoogleHTTPSend

    public init(
        relay: URL,
        idToken: @escaping @Sendable () async throws -> String,
        watch: @escaping @Sendable (String) async throws -> Void,
        send: @escaping GoogleHTTPSend
    ) {
        self.relay = relay
        self.idToken = idToken
        self.watch = watch
        self.send = send
    }

    private var devices: URL {
        relay.appendingPathComponent("v1").appendingPathComponent("devices")
    }

    private func request(_ method: String, _ fields: [String: Any]) -> URLRequest {
        var request = URLRequest(url: devices)
        request.httpMethod = method
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = GoogleJSON.data(fields)
        return request
    }

    /// Registers with the relay, then has Gmail announce to the topic the
    /// relay names. Gmail keeps announcing for a week, so this is done
    /// again whenever the app starts.
    public func registerDevice(_ input: RegisterDeviceInput) async throws -> DeviceRegistration {
        let environment = input.environment ?? .production
        let response = try await send(request("POST", [
            "idToken": try await idToken(),
            "deviceToken": input.token,
            "environment": environment == .sandbox ? "sandbox" : "production",
            "bundleId": input.bundleId ?? "",
        ]))
        guard response.status == 200,
              let topic = GoogleJSON.text(GoogleJSON.object(response.body), "topic"), !topic.isEmpty
        else {
            throw GoogleAPIError(
                status: response.status,
                message: GoogleJSON.text(GoogleJSON.object(response.body), "error")
                    ?? "The notification service did not accept this device."
            )
        }
        try await watch(topic)
        let now = GraphQLDateTime(Date())
        return DeviceRegistration(
            id: input.token,
            platform: input.platform,
            environment: environment,
            topic: input.bundleId ?? "",
            viaRelay: true,
            createdAt: now,
            lastSeenAt: now
        )
    }

    /// Gmail is not told to stop: the same account may be announced for a
    /// server too, and the relay drops news for a device it does not know.
    public func unregisterDevice(token: String) async throws -> Bool {
        let response = try await send(request("DELETE", [
            "idToken": try await idToken(),
            "deviceToken": token,
        ]))
        return response.status == 200
    }

    /// A key for the account's mail server, for a server that has no way
    /// of its own to reach this device. With it the server may ask the
    /// relay to tell this one device there is news, and nothing else.
    /// `renewing` is the key the device already has, which is kept alive.
    public static func serverKey(
        relay: URL,
        deviceToken: String,
        environment: PushEnvironment,
        bundleId: String,
        renewing: String?,
        send: GoogleHTTPSend
    ) async throws -> String {
        var fields: [String: Any] = [
            "deviceToken": deviceToken,
            "environment": environment == .sandbox ? "sandbox" : "production",
            "bundleId": bundleId,
        ]
        if let renewing, !renewing.isEmpty {
            fields["key"] = renewing
        }
        var request = URLRequest(
            url: relay.appendingPathComponent("v1").appendingPathComponent("server-devices")
        )
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = GoogleJSON.data(fields)
        let response = try await send(request)
        guard response.status == 200,
              let key = GoogleJSON.text(GoogleJSON.object(response.body), "key"), !key.isEmpty
        else {
            throw GoogleAPIError(
                status: response.status,
                message: GoogleJSON.text(GoogleJSON.object(response.body), "error")
                    ?? "The notification service gave this device no key."
            )
        }
        return key
    }

    public func pushDeliveryStats(windowSeconds: Int) async throws -> PushDeliveryStats {
        throw GoogleAPIError(status: 0, message: "The relay keeps no record of deliveries.")
    }
}
