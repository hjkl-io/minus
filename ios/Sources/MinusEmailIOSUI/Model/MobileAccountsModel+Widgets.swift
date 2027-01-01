import Foundation

extension MobileAccountsModel {
    /// Leaves the widgets what the accounts now hold. The widgets show the
    /// signed-in accounts, never the sample's.
    func tellWidgets() {
        guard !isSample else { return }
        Task { await widgets.update(sessions) }
    }

    /// The same, finished before `done` is called: for work out of sight,
    /// where the system may stop the app the moment it is told the work
    /// is done.
    func tellWidgets(before done: () -> Void) async {
        if !isSample {
            await widgets.update(sessions)
        }
        done()
    }
}
