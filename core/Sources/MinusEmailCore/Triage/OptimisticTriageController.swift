import Foundation

public struct TriageConfirmation: Sendable, Equatable {
    public let payload: TriagePayload
    public let milliseconds: Double

    public init(payload: TriagePayload, milliseconds: Double) {
        self.payload = payload
        self.milliseconds = milliseconds
    }
}

public protocol TriageSending: Sendable {
    func triage(_ input: TriageInput) async throws -> TriagePayload
}

extension GraphQLClient: TriageSending {
    public func triage(_ input: TriageInput) async throws -> TriagePayload {
        try await execute(TriageMutation.self, variables: .init(input: input)).triage
    }
}

/// Optimistic triage: the local cache changes immediately, the server call
/// confirms in the background, and any failure restores exactly the previous
/// rows. Confirmation latency is measured against the 1s budget.
public actor OptimisticTriageController {
    private let store: LocalStore
    private let sender: TriageSending
    private let recorder: LatencyRecorder?
    private let makeID: @Sendable () -> String

    public init(
        store: LocalStore,
        sender: TriageSending,
        recorder: LatencyRecorder? = nil,
        makeID: @escaping @Sendable () -> String = { UUID().uuidString }
    ) {
        self.store = store
        self.sender = sender
        self.recorder = recorder
        self.makeID = makeID
    }

    @discardableResult
    public func apply(
        _ action: TriageAction,
        threadIds: [String],
        labels: [MailLabel] = [],
        snoozeUntil: Date? = nil
    ) async throws -> TriageConfirmation {
        let rollbacks = try await store.applyTriage(
            action,
            threadIds: threadIds,
            labels: labels,
            snoozeUntil: snoozeUntil
        )

        let input = TriageInput(
            threadIds: threadIds,
            action: action,
            labelIds: labels.isEmpty ? nil : labels.map(\.id),
            snoozeUntil: snoozeUntil.map(GraphQLDateTime.init),
            idempotencyKey: "triage:\(makeID())"
        )

        let clock = ContinuousClock()
        let start = clock.now
        do {
            let payload = try await sender.triage(input)
            let elapsed = clock.now - start
            await recorder?.record(.triageServerConfirm, duration: elapsed)
            return TriageConfirmation(payload: payload, milliseconds: Self.milliseconds(elapsed))
        } catch let serverError {
            do {
                try await store.rollbackTriage(rollbacks)
            } catch let rollbackError {
                throw TriageRollbackFailure(
                    serverError: String(describing: serverError),
                    rollbackError: String(describing: rollbackError)
                )
            }
            throw serverError
        }
    }

    private static func milliseconds(_ duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds) * 1_000
            + Double(components.attoseconds) / 1_000_000_000_000_000
    }
}
