import Foundation
import MinusEmailIOS

extension MobileAppModel {
    /// Listens to the account's server for changes, while the app is in
    /// front: Minus Sync, or a server someone runs themselves. An account
    /// the device reads itself has no server to listen to.
    func startFeed() {
        guard feedTask == nil, !isDemo, configuration.setup != .phone,
              let token = configuration.sessionToken,
              let graphQL = configuration.endpoint.graphQLURL,
              let url = ServerFeedWire.socketURL(graphQL: graphQL)
        else { return }
        let feed = ServerFeed(url: url, token: token) { WebSocketFeed(url: $0) }
        feedTask = Task { [weak self] in
            await feed.run(
                onLive: { [weak self] live in await self?.feedBecame(live: live) },
                onChange: { [weak self] in await self?.heardOfChange() }
            )
        }
    }

    func stopFeed() {
        feedTask?.cancel()
        feedTask = nil
        feedRefresh?.cancel()
        feedRefresh = nil
        feedIsLive = false
    }

    private func feedBecame(live: Bool) {
        feedIsLive = live
    }

    /// Reads what changed, a moment after hearing of it: several changes
    /// told at once, as when a few threads are archived together, are read
    /// in one go.
    private func heardOfChange() {
        guard feedRefresh == nil else { return }
        feedRefresh = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled, let self else { return }
            // Cleared first: a change told during the read asks again.
            self.feedRefresh = nil
            if self.phase == .ready {
                await self.refresh()
            }
        }
    }

    /// Whether asking the server again can wait: the feed is heard, and
    /// the list was read not long ago. A connection can go quiet without
    /// saying so, so the feed is never trusted for longer than this.
    var feedKeepsUp: Bool {
        guard feedIsLive, let lastSyncAt else { return false }
        return Date().timeIntervalSince(lastSyncAt) < 300
    }
}
