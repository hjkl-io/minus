import Foundation

extension MobileAccountsModel {
    /// Leaves the widgets what the accounts now hold. The widgets show the
    /// signed-in accounts, never the sample's.
    func tellWidgets() {
        guard !isSample else { return }
        // From here on the widgets are also told whenever an account's
        // mail changes, so that they follow the inbox while the app is open.
        widgets.follow(sessions) { [weak self] in self?.tellWidgets() }
        Task { await widgets.update(sessions) }
    }

    /// What a notification received out of sight asks for: every
    /// account's new mail, and the widgets told of it, all finished before
    /// `done` is called. The system may stop the app the moment it is
    /// told the work is done.
    func fetchNews(before done: () -> Void) async {
        await accountsStarted()
        for model in sessions.values where model.phase == .ready {
            await model.refreshAnnouncingNewMail()
        }
        if !isSample {
            await widgets.update(sessions)
        }
        done()
    }

    /// Waits for every account to finish starting, or for `limit` to
    /// pass. A notification can start the app, and the accounts are then
    /// not yet ready to be asked for mail.
    private func accountsStarted(within limit: TimeInterval = 10) async {
        let end = Date().addingTimeInterval(limit)
        while sessions.values.contains(where: { $0.phase == .launching }), Date() < end {
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
    }
}
