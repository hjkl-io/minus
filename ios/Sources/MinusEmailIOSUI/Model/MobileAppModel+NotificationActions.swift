import AuthenticationServices
import Combine
import MinusEmailCore
import MinusEmailIOS
import Foundation

extension MobileAppModel {
    /// Archive, from under a notification. The app may have been started
    /// for this alone.
    func archiveFromNotification(threadID: String) async {
        guard phase == .ready else { return }
        await triage(.archive, threadIds: [threadID], reportErrors: false)
    }

    /// A reply typed under a notification: to the sender of the thread's
    /// last message, with the signature and the quoted mail, as a reply
    /// written under the thread is.
    func replyFromNotification(threadID: String, text: String) async {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard phase == .ready, let mailbox, !typed.isEmpty else { return }
        var found = thread(for: threadID)
        if found == nil {
            found = try? await mailbox.openThread(id: threadID).thread
        }
        guard let thread = found else {
            PushNotifications.tell(
                title: "Reply not sent",
                body: "The conversation could not be loaded. Your reply: \(typed)"
            )
            return
        }
        var draft = MobileReply.draft(
            for: thread,
            accountEmail: accountEmail ?? configuration.accountEmail,
            aliases: aliasEmails
        )
        draft.bodyText = MobileSignature.body(
            typed: typed,
            signature: signature(for: draft.from ?? ""),
            quoted: draft.bodyText
        )
        do {
            _ = try await mailbox.send(draft)
            // The message waits out its few seconds for Undo before it
            // leaves, and the app is only awake for as long as this takes.
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            await refreshQueue()
        } catch {
            PushNotifications.tell(
                title: "Reply not sent",
                body: "\(friendlyMessage(error)) Your reply: \(typed)"
            )
        }
    }

    /// Why notifications could not be turned on, for the settings screen.
    func showPushFailure(_ message: String) {
        pushStatus = message
    }

    /// Follows the setting when another account's screen changed it.
    func adoptNotifications(enabled: Bool) async {
        guard notificationsEnabled != enabled else { return }
        notificationsEnabled = enabled
        updateBadge()
        guard hearsOfNewMail, phase == .ready else { return }
        if enabled {
            if let token = configuration.pendingDeviceToken {
                await registerDevice(token)
            }
        } else {
            await unregisterDevice()
            pushStatus = nil
        }
    }

    /// The server this account is signed in through, for a sign-in to
    /// another account to begin from; nil when it has none.
    public var serverAddress: String? {
        !isDemo && !mailOnPhone && phase == .ready ? configuration.endpointText : nil
    }

    func handleDeviceToken(_ hex: String) {
        deviceToken = hex
        configuration.pendingDeviceToken = hex
        Task { [weak self] in
            await self?.registerDevice(hex)
        }
    }

    func configurePush() {
        // With several accounts the callbacks belong to whatever holds them.
        guard !isManaged, !didConfigurePush else { return }
        didConfigurePush = true
        PushNotifications.configure(
            onToken: { [weak self] hex in
                Task { @MainActor in self?.handleDeviceToken(hex) }
            },
            onNotification: { [weak self] payload in
                Task { @MainActor in self?.handlePush(payload) }
            },
            onFailure: { [weak self] message in
                Task { @MainActor in self?.pushStatus = message }
            },
            onBackground: { [weak self] done in
                Task { @MainActor in
                    await self?.refresh()
                    done()
                }
            }
        )
    }
}
