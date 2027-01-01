import Foundation

/// Asks every so often for what has changed, while the app is in front.
///
/// A server tells of a change as it happens, when it can be heard. An
/// account the device reads itself has no server, and learns of a change
/// from a silent notification, which the system delivers when it sees fit:
/// a window left open could show an archived thread for as long as none
/// came. Asking costs one small request.
@MainActor
final class ForegroundWatch {
    private var task: Task<Void, Never>?

    /// Starts asking, unless it already is.
    func start(_ ask: @escaping @MainActor () async -> Void) {
        guard task == nil else { return }
        task = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: Self.interval)
                guard !Task.isCancelled else { return }
                await ask()
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    /// Half a minute: soon enough that two devices side by side agree, and
    /// far under what Gmail allows an account that asks Gmail itself.
    private static let interval: UInt64 = 30_000_000_000
}
