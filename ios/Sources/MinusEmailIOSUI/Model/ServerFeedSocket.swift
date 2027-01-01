import Foundation
import MinusEmailIOS

/// The app's connection to a server's feed: a WebSocket of the system's.
final class WebSocketFeed: FeedSocket, @unchecked Sendable {
    private let task: URLSessionWebSocketTask
    private let keepAlive: Task<Void, Never>

    init(url: URL) {
        let task = URLSession.shared.webSocketTask(with: url, protocols: [ServerFeedWire.subprotocol])
        self.task = task
        task.resume()
        // What stands between the app and the server closes a connection
        // nothing has crossed for a while. A ping crosses it, and one left
        // unanswered shows the connection is gone, which a quiet one would
        // not.
        keepAlive = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 25_000_000_000)
                guard !Task.isCancelled else { return }
                task.sendPing { error in
                    if error != nil {
                        task.cancel(with: .goingAway, reason: nil)
                    }
                }
            }
        }
    }

    func send(_ text: String) async throws {
        try await task.send(.string(text))
    }

    func receive() async throws -> String {
        // The system's wait for a message does not end when the task that
        // waits is cancelled: closing the connection ends it.
        try await withTaskCancellationHandler {
            switch try await task.receive() {
            case .string(let text):
                return text
            case .data(let data):
                return String(decoding: data, as: UTF8.self)
            @unknown default:
                return ""
            }
        } onCancel: {
            task.cancel(with: .goingAway, reason: nil)
        }
    }

    func close() {
        keepAlive.cancel()
        task.cancel(with: .goingAway, reason: nil)
    }
}
