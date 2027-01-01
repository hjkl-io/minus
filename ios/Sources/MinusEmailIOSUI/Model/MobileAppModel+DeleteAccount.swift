import MinusEmailCore
import MinusEmailIOS
import SwiftUI

extension MobileAppModel {
    /// Erases the account everywhere Minus keeps it, and signs out.
    ///
    /// A server erases its copy of the mail and gives its permission back
    /// to Google. What this device was permitted is given back from here.
    /// Nothing in Gmail changes. When the server cannot be reached nothing
    /// is removed, so that the account is never half gone.
    public func deleteAccount() async {
        errorMessage = nil
        if isDemo {
            await signOut()
            return
        }
        guard await nothingIsUnsent() else {
            errorMessage = "You have unsent messages. Cancel them or let them send before deleting the account."
            return
        }
        // First, while the account can still say who it is.
        await unregisterDevice()
        do {
            try await backend.deleteAccount()
        } catch {
            errorMessage = "Could not delete the account. \(friendlyMessage(error))"
            return
        }
        if let grant = configuration.googleGrant {
            // The token is dropped from this device whatever Google
            // answers, so a failure here does not stop the rest.
            _ = try? await MobileServices.googleSend(GoogleOAuth.revokeRequest(refreshToken: grant.refreshToken))
        }
        await signOut()
    }

    /// What deleting does, for the question asked before it.
    public var deletingExplained: String {
        let kept = configuration.setup == .phone && !isDemo
            ? "Its mail kept on this \(Platform.deviceName) is erased"
            : "Its mail is erased from the server and from this \(Platform.deviceName)"
        return "\(kept), and Minus gives up its permission to reach the Google account. "
            + "Nothing changes in Gmail, and the other accounts stay."
    }

    private func nothingIsUnsent() async -> Bool {
        let unsent: Set<OutboxRecord.State> = [.pendingRetract, .releasing, .scheduled, .failed]
        guard let records = try? await store.outbox() else { return true }
        return !records.contains { unsent.contains($0.state) }
    }
}
