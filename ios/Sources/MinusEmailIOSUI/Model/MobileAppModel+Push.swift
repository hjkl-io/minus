import AuthenticationServices
import Combine
import MinusEmailCore
import MinusEmailIOS
import Foundation

extension MobileAppModel {
    public func setShowSenderPhotos(_ enabled: Bool) {
        showSenderPhotos = enabled
        configuration.showSenderPhotos = enabled
    }

    public func setShowInboxPhoto(_ enabled: Bool) {
        showInboxPhoto = enabled
        configuration.showInboxPhoto = enabled
    }

    /// Names the account on this device; an empty name is its address again.
    public func setAccountName(_ name: String) {
        guard !isDemo else { return }
        configuration.accountName = name
        accountName = configuration.accountName
    }

    public func setAccountColor(_ color: MobileAccountColor) {
        configuration.accountColor = color
        accountColor = color
    }

    /// Everything that counts as "me": the account and its aliases.
    public var identity: MailIdentity {
        MailIdentity(account: accountEmail ?? configuration.accountEmail, aliases: aliasEmails)
    }

    public var aliasEmails: [String] {
        senderAddresses.map(\.email)
    }

    /// Sends the message being written from another address and changes the
    /// signature to that address's own. A signature the writer has altered
    /// is theirs and stays as it is.
    public func setDraftFrom(_ email: String) {
        draftFrom = email
        let next = signature(for: email)
        guard let body = MobileSignature.swapping(
            draftSignature,
            for: next,
            in: draftBody,
            quoted: draftQuote
        ) else { return }
        // The formatting around the signature stays where the new
        // signature takes the old one's place line for line.
        var formatted: String?
        if let html = draftBodyHTML, !draftSignature.isEmpty, !next.isEmpty {
            let swapped = RichText.replacing(
                RichText.document(plain: draftSignature),
                with: RichText.document(plain: next, signature: next, signatureHTML: signatureHTML(of: email)),
                in: RichText.document(html: html)
            )
            if let swapped, swapped.plainText == body {
                formatted = swapped.html
            }
        }
        draftBodyHTML = formatted
        draftBody = body
        draftSignature = next
    }

    /// A new message on its way from one account's composer to another's.
    struct DraftHandover {
        let to: String
        let cc: String
        let bcc: String
        let subject: String
        let body: String
        let html: String?
        let signature: String
    }

    /// A message being written can go out from another account instead
    /// while it is a new one, not an answer to mail in this account, and
    /// has no files, which are kept with the account they were added in.
    public var canChangeDraftAccount: Bool {
        draftKind == .new && draftAttachments.isEmpty && !isSending && !isDemo
    }

    /// Gives up the message being written, for another account to take:
    /// the composer closes and nothing is kept here as a draft.
    func handOverDraft() -> DraftHandover? {
        guard canChangeDraftAccount, isComposerPresented else { return nil }
        let handed = DraftHandover(
            to: draftTo,
            cc: draftCc,
            bcc: draftBcc,
            subject: draftSubject,
            body: draftBody,
            html: draftBodyHTML,
            signature: draftSignature
        )
        draftSaveTask?.cancel()
        removeDraft(id: draftID)
        draftWasSent = true
        isComposerPresented = false
        return handed
    }

    /// Opens the composer on a message another account began, to send from
    /// `email`. The signature becomes that address's own, unless the
    /// writer changed it.
    func takeDraft(_ handed: DraftHandover, from email: String) {
        guard phase == .ready, !isDemo else { return }
        present(ComposeDraft(to: [], sendAndArchive: false), kind: .new)
        draftTo = handed.to
        draftCc = handed.cc
        draftBcc = handed.bcc
        draftSubject = handed.subject
        draftSignature = handed.signature
        draftBodyHTML = handed.html
        draftBody = handed.body
        setDraftFrom(email)
    }

    /// The signature new messages get from `from`; empty means the default
    /// address. Empty when that address signs with nothing.
    func signature(for from: String) -> String {
        MobileSignature.text(from: from, addresses: senderAddresses, own: ownSignatures)
    }

    /// What an address's signature box holds: what was written in it, or
    /// the standard signature while it has not been touched.
    public func signatureBox(of email: String) -> String {
        MobileSignature.box(of: email, in: ownSignatures)
    }

    /// The signature one of the account's addresses signs with: what its
    /// box holds, or Gmail's when the box is empty. Empty when it has none.
    public func signature(of email: String) -> String {
        MobileSignature.text(from: email, addresses: senderAddresses, own: ownSignatures)
    }

    /// Whether an address's signature box has been changed.
    public func hasOwnSignature(_ email: String) -> Bool {
        ownSignatures[email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()] != nil
    }

    /// Writes an address's signature box on this device; nil puts the
    /// standard signature back in it.
    public func setSignature(_ text: String?, html: String? = nil, for email: String) {
        guard !isDemo else { return }
        ownSignatures = MobileSignature.setting(text, for: email, in: ownSignatures)
        configuration.signatures = ownSignatures
        let address = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let kept = MobileSignature.formatting(html, of: signatureBox(of: address))
        if ownSignatureHTML[address] != kept {
            ownSignatureHTML[address] = kept
            configuration.signatureHTML = ownSignatureHTML
        }
    }

    /// What an address's signature box shows: its formatting when it has
    /// some, and the standard signature as the link it is.
    public func signatureBoxHTML(of email: String) -> String? {
        let box = signatureBox(of: email)
        if let html = signatureHTML(of: email) {
            return html
        }
        return box == MobileSignature.standard ? RichText.standardSignature.html : nil
    }

    /// Where this account's mail is kept, for the settings and the list of
    /// accounts to say.
    public var mailHome: MobileMailHome {
        MobileMailHome.of(setup: mailOnPhone ? .phone : .server, endpoint: endpointText)
    }

    /// What the From row shows: the chosen address, else the default one.
    public var draftFromLabel: String {
        if !draftFrom.isEmpty { return draftFrom }
        return senderAddresses.first(where: \.isDefault)?.email
            ?? accountEmail
            ?? ""
    }

    /// The icon shows unread inbox mail while notifications are on, and is
    /// cleared when they are off or the account signs out.
    func updateBadge() {
        if isManaged {
            onUnreadChange?()
        } else {
            PushNotifications.setBadge(badgeCount)
        }
    }

    public func setNewestMessageFirst(_ enabled: Bool) {
        newestMessageFirst = enabled
        configuration.newestMessageFirst = enabled
    }

    /// The opened thread goes back to unread and the reader returns to the
    /// list. Opening a thread marks it read, so this is always "unread".
    public func markUnread(threadID: String) async {
        guard let mailbox else { return }
        path = []
        do {
            _ = try await mailbox.markUnread(threadIds: [threadID])
        } catch {
            errorMessage = friendlyMessage(error)
        }
        await loadCachedMail()
    }

    /// Turns new-mail notifications on or off for this phone. Turning them
    /// on asks iOS for permission the first time.
    public func setNotifications(enabled: Bool) async {
        if mailOnPhone, !hearsOfNewMail {
            // Nothing can tell this phone about new mail without a server
            // or the relay; what it can do itself is remind of a snooze.
            notificationsEnabled = enabled
            configuration.notificationsEnabled = enabled
            updateBadge()
            if enabled {
                PushNotifications.requestAuthorization()
                pushStatus = "On for snoozed mail coming back. New mail shows when you open the app."
            } else {
                PushNotifications.cancelAllReminders()
                pushStatus = nil
            }
            onNotificationsChange?(enabled)
            return
        }
        notificationsEnabled = enabled
        configuration.notificationsEnabled = enabled
        updateBadge()
        if enabled {
            pushStatus = "Waiting for iOS…"
            PushNotifications.requestAuthorization()
        } else {
            await unregisterDevice()
            if mailOnPhone {
                PushNotifications.cancelAllReminders()
            }
            pushStatus = nil
        }
        onNotificationsChange?(enabled)
    }

    /// Whether something can tell this device about new mail: a server,
    /// or for an account the device reads itself, the relay.
    public var hearsOfNewMail: Bool {
        !isDemo && (!mailOnPhone || MobileServices.relayURL != nil)
    }

    /// A silent push woke the app. An account a server keeps is refreshed
    /// and no more, since the server's own alert says what is new. An
    /// account the device reads itself has only this moment to find out:
    /// it fetches, and what is new and unread in the inbox is announced
    /// from here.
    func refreshAnnouncingNewMail() async {
        guard phase == .ready, let mailbox else { return }
        let saysItself = mailOnPhone || configuration.pushViaRelay
        guard saysItself, notificationsEnabled, !isDemo, configuration.lastSyncAt != nil else {
            await refresh()
            return
        }
        let before = Set(((try? await mailbox.threads(in: .inbox))?.threads ?? []).map(\.id))
        await refresh()
        let inbox = (try? await mailbox.threads(in: .inbox))?.threads ?? []
        let fresh = inbox.filter { $0.unread && !before.contains($0.id) }
        // A handful at most: more than that is a first look, not news.
        for thread in fresh.prefix(4) {
            PushNotifications.announce(
                threadID: thread.id,
                accountKey: accountKey,
                title: MobileFormatting.senderLine(thread.participants),
                subtitle: thread.subject,
                body: PreviewText.withoutFiller(thread.snippet)
            )
        }
    }

    /// iOS can replace the device token, so an enabled phone asks again at
    /// every start. This shows no prompt once the user has answered it.
    func resumeNotifications() {
        guard notificationsEnabled, !isDemo else { return }
        PushNotifications.requestAuthorization()
    }

    func registerDevice(_ token: String) async {
        guard notificationsEnabled, phase == .ready,
              let sender = backend.push
        else { return }
        // A server someone runs themselves reaches this device through the
        // relay, with a key the device asks for and hands over. A server
        // that has its own way ignores the key.
        var relayKey: String?
        if !mailOnPhone, let relay = MobileServices.relayURL, let bundle = Bundle.main.bundleIdentifier {
            relayKey = try? await RelayPush.serverKey(
                relay: relay,
                deviceToken: token,
                environment: MobilePush.environment,
                bundleId: bundle,
                renewing: configuration.relayKey,
                send: MobileServices.googleSend
            )
            if let relayKey {
                configuration.relayKey = relayKey
            }
        }
        do {
            let registration = try await sender.registerDevice(
                RegisterDeviceInput(
                    token: token,
                    platform: .ios,
                    environment: MobilePush.environment,
                    bundleId: Bundle.main.bundleIdentifier,
                    relayKey: relayKey,
                    // With this a server that goes through the relay
                    // seals each alert for this device. Without it the
                    // device is only told there is news.
                    alertKey: mailOnPhone ? nil : AlertKeychain.publicKey()
                )
            )
            configuration.pushViaRelay = !mailOnPhone && registration.viaRelay
            // The switch being on says it; a line is only for trouble.
            pushStatus = nil
        } catch {
            pushStatus = "Could not register this \(Platform.deviceName) for notifications. \(friendlyMessage(error))"
        }
    }

    func unregisterDevice() async {
        guard let token = configuration.pendingDeviceToken,
              let sender = backend.push
        else { return }
        _ = try? await sender.unregisterDevice(token: token)
    }

    func deliverPendingPush() {
        guard let payload = pendingPush else { return }
        pendingPush = nil
        handlePush(payload)
    }

    public func handlePush(_ payload: MinusEmailPushPayload) {
        guard phase == .ready, let mailbox else {
            // Tapped while the app was starting; open it once mail is loaded.
            pendingPush = payload
            return
        }
        Task { [weak self] in
            guard let self else { return }
            if case .outbox = payload.event {
                await self.refreshQueue()
                await self.refreshBanner()
                return
            }
            var opening = false
            if case .thread(let threadId) = payload.event {
                // Straight to the thread. It loads there, behind a spinner,
                // and does not wait for the list or depend on the screen.
                opening = true
                self.tab = .mail
                self.path = [threadId]
                Task { await self.open(threadID: threadId) }
            }
            do {
                _ = try await mailbox.applyPush(payload, receivedAt: Date())
                await self.loadCachedMail()
                await self.refreshQueue()
                if case .thread(let threadId) = payload.event,
                   let opened = try? await mailbox.openThread(id: threadId) {
                    // The push refreshed the phone's copy of the thread.
                    self.update(thread: opened.thread)
                }
            } catch {
                // A thread being opened reports its own failure on its screen.
                if !opening {
                    self.errorMessage = self.friendlyMessage(error)
                }
            }
        }
    }
}
