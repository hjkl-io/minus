import Foundation

/// The push calls an app makes. Keeping them behind a protocol lets
/// tests inject a fake and keeps the GraphQL shapes in the shared core.
public protocol PushSending: Sendable {
    func registerDevice(_ input: RegisterDeviceInput) async throws -> DeviceRegistration
    func unregisterDevice(token: String) async throws -> Bool
    func pushDeliveryStats(windowSeconds: Int) async throws -> PushDeliveryStats
}

extension GraphQLClient: PushSending {
    public func registerDevice(_ input: RegisterDeviceInput) async throws -> DeviceRegistration {
        try await execute(RegisterDeviceMutation.self, variables: .init(input: input))
            .registerDevice
    }

    public func unregisterDevice(token: String) async throws -> Bool {
        try await execute(UnregisterDeviceMutation.self, variables: .init(token: token))
            .unregisterDevice
    }

    public func pushDeliveryStats(windowSeconds: Int) async throws -> PushDeliveryStats {
        try await execute(PushDeliveryStatsQuery.self, variables: .init(windowSeconds: windowSeconds))
            .pushDeliveryStats
    }
}
