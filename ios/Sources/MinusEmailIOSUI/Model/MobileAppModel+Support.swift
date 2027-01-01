import AuthenticationServices
import Combine
import MinusEmailCore
import MinusEmailIOS
import Foundation

extension MobileAppModel {
    public func clearError() {
        errorMessage = nil
    }

    func startMailbox() {
        mailbox = MobileServices.makeMailbox(
            configuration: configuration,
            store: store,
            recorder: recorder
        )
        startEvents()
        startDueClock()
        // Anew: the server or the sign-in may be another than before.
        stopFeed()
        startFeed()
        Task { [weak self] in
            await self?.mailbox?.resume()
            await self?.refreshBanner()
        }
    }

    private func startEvents() {
        eventsTask?.cancel()
        guard let mailbox else { return }
        eventsTask = Task { [weak self] in
            let stream = await mailbox.events()
            for await event in stream {
                guard let self else { return }
                if case .sent(let record) = event {
                    self.refreshOpenThreadAfterSending()
                    // The server has the message and its files now.
                    self.discardFiles(MobileAttachments.fileIDs(of: record.draft.attachments))
                }
                await self.refreshQueue()
                await self.refreshBanner()
            }
        }
    }

    /// Follows one send from its retract window through to sent or failed.
    /// The window closing is not the end: the message is still on its way.
    func watchBanner(id: String) {
        bannerTask?.cancel()
        bannerWatchID = id
        bannerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard !Task.isCancelled, let self, let mailbox = self.mailbox else { return }
                guard let next = try? await mailbox.banner(), !Task.isCancelled else { continue }
                guard next.record.id == id, !next.canDismiss else {
                    self.bannerTask = nil
                    self.bannerWatchID = nil
                    self.showBanner(next)
                    return
                }
                self.banner = next.isShown ? next : nil
            }
        }
    }

    func setNote(_ text: String) {
        note = text
        noteTask?.cancel()
        noteTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled else { return }
            self?.note = nil
        }
    }

    /// The sample account this one is, while it is one.
    var sampleAccount: MobileSampleMailbox.Account {
        MobileSampleMailbox.account(for: configuration.currentAccountKey)
    }

    func seedDemoIfNeeded() async {
        guard configuration.demoMode else { return }
        // The sample with two accounts is laid out anew each time it is
        // opened, each account in its own store. The sample on its own is
        // laid out once.
        let together = MobileSampleMailbox.accountKeys.contains(configuration.currentAccountKey)
        guard together ? !didSeedSample : !configuration.demoSeeded else { return }
        do {
            try await MobileSampleMailbox.seed(into: store, account: sampleAccount)
            didSeedSample = true
            if !together {
                configuration.demoSeeded = true
            }
        } catch {
            errorMessage = "Could not prepare the sample inbox."
        }
    }

    func loadViewer(quietly: Bool = false) async {
        guard !isDemo, configuration.isSignedIn else { return }
        do {
            let viewer = try await backend.profile()
            configuration.accountId = viewer.accountId
            configuration.accountEmail = viewer.email
            accountEmail = viewer.email
            senderAddresses = viewer.sendAs
            needsReconnect = viewer.needsReconnect
            if accountName != configuration.accountName {
                accountName = configuration.accountName
            }
            // Asked once it is known who this is; kept for the next start.
            // A server says it with the rest; the phone asks Google itself.
            var picture = viewer.pictureUrl.flatMap { MobileAccountLook.picture(fromUserInfo: ["picture": $0]) }
            if picture == nil {
                picture = await backend.picture()
            }
            if let picture, picture != accountPicture {
                configuration.accountPicture = picture
                accountPicture = picture
            }
        } catch {
            if !quietly {
                errorMessage = friendlyMessage(error)
            }
        }
    }

    func resetState() {
        calendar.reset()
        calendarOnPhone = false
        if mailOnPhone {
            MobileServices.removePhoneOutbox(accountKey: configuration.currentAccountKey)
            PushNotifications.cancelAllReminders()
        }
        mailOnPhone = false
        dueTask?.cancel()
        dueTask = nil
        threads = []
        labels = []
        mailboxView = .inbox
        resetOlder()
        inboxThreadIDs = []
        snoozeTimes = [:]
        isMailboxMenuPresented = false
        isSettingsPresented = false
        showsScheduled = false
        firstLoadTask?.cancel()
        firstLoadTask = nil
        isFirstLoad = false
        accountName = nil
        accountPicture = nil
        tab = .mail
        isSelectingThreads = false
        unreadOnly = false
        searchResults = []
        query = ""
        isSearching = false
        unreadCount = 0
        senderAddresses = []
        needsReconnect = false
        contacts = []
        draftFrom = ""
        draftSignature = ""
        draftQuote = ""
        draftAttachments = []
        uploadProgress = nil
        isAttaching = false
        heldFileIDs = []
        filesTooLarge = []
        filesUnreadable = []
        drafts = []
        didLoadDrafts = false
        draftWrites = nil
        draftsToSend = []
        draftsToDelete = []
        draftsReadAt = nil
        remoteDraftTimer?.cancel()
        remoteDraftTimer = nil
        stopFeed()
        remoteDraftWork = nil
        draftSaveTask?.cancel()
        draftSaveTask = nil
        inlineSaveTask?.cancel()
        inlineSaveTask = nil
        pendingInlineReply = nil
        savedDraftTask?.cancel()
        savedDraftTask = nil
        savedDraftID = nil
        chosenDraftTask?.cancel()
        chosenDraftTask = nil
        chosenDraftID = nil
        isDraftsPresented = false
        // These folders are shared between the accounts: with another
        // account still here they are left for it.
        if configuration.accountKeys.count <= 1 {
            AttachmentFiles.removeAll()
            InlineImages.removeAll()
            OutgoingFiles.removeAll()
        }
        activeThread = nil
        openedThreads = [:]
        renumberedAttachments = [:]
        path = []
        queueItems = []
        banner = nil
        triageUndoTask?.cancel()
        triageUndoTask = nil
        triageUndo = nil
        latencyLines = []
        lastSyncAt = nil
        errorMessage = nil
        note = nil
        eventsTask?.cancel()
        eventsTask = nil
        bannerTask?.cancel()
        bannerTask = nil
        searchTask?.cancel()
        searchTask = nil
        sentRefreshTask?.cancel()
        sentRefreshTask = nil
        threadLoads.values.forEach { $0.cancel() }
        threadLoads = [:]
        threadFailures = [:]
        noteTask?.cancel()
        noteTask = nil
        replyInReplyToID = nil
        mailbox = nil
    }

    func friendlyMessage(_ error: Error) -> String {
        if let clientError = error as? GraphQLClientError {
            switch clientError {
            case .graphQL(let messages):
                return messages.first ?? "The server rejected the request."
            case .decoding:
                return "The server answered in an unexpected shape."
            case .httpStatus(let status):
                return "The server returned HTTP \(status)."
            case .transport:
                return "Cannot reach the server. Check the address and try again."
            }
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost:
                return "No network. Cached mail is still available."
            case .cannotFindHost, .cannotConnectToHost, .timedOut:
                return mailOnPhone
                    ? "Cannot reach Google. Try again in a moment."
                    : "Cannot reach the server. Check the address and try again."
            default:
                break
            }
        }
        if let signIn = error as? GoogleSignInError {
            switch signIn {
            case .refused, .signedOut:
                return "Google sign-in has expired. Sign in with Google again."
            default:
                return "The Google sign-in did not work. Try again."
            }
        }
        if let refused = error as? GoogleAPIError {
            return refused.lacksScope
                ? "Google has not been allowed to do that for this account."
                : "Google said: \(String(refused.message.prefix(160)))"
        }
        if let unbuilt = error as? PhoneMailError {
            return unbuilt.description
        }
        if let mailboxError = error as? MobileMailboxError {
            return mailboxError.description
        }
        if let uploadError = error as? MobileUploadError {
            return uploadError.description
        }
        return "Something went wrong. Try again."
    }
}
