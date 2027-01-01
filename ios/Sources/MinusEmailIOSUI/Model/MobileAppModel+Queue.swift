import AuthenticationServices
import Combine
import MinusEmailCore
import MinusEmailIOS
import Foundation

extension MobileAppModel {
    // MARK: - Retract and queue

    public func refreshQueue() async {
        guard let mailbox else { return }
        queueItems = (try? await mailbox.queueItems()) ?? []
    }

    public func refreshBanner() async {
        guard let mailbox else { return }
        guard let next = try? await mailbox.banner() else {
            stopWatchingBanner()
            banner = nil
            return
        }
        showBanner(next)
    }

    /// A send in progress is watched until it settles. A settled one is
    /// shown once: a confirmation for a few seconds, a failure until it is
    /// dismissed. Neither comes back at the next start.
    func showBanner(_ next: RetractBannerState) {
        let id = next.record.id
        guard next.canDismiss else {
            bannerClearTask?.cancel()
            // Still watched while it leaves, for a failure to be shown.
            banner = next.isShown ? next : nil
            if bannerWatchID != id || bannerTask == nil {
                watchBanner(id: id)
            }
            return
        }

        stopWatchingBanner()
        guard next.isShown else {
            // Sent, as it said it was: nothing more to tell.
            configuration.settledBannerID = id
            if banner?.record.id == id {
                banner = nil
            }
            return
        }
        if configuration.settledBannerID == id {
            // Already shown. Leave it alone while its few seconds run.
            if banner?.record.id != id || banner?.canDismiss != true {
                banner = nil
            }
            return
        }
        // A send that was on its way a moment ago and has now failed: felt,
        // since the eye may be elsewhere. Not for a failure found waiting
        // when the app opens.
        if next.tone == .failed, banner?.record.id == id, banner?.tone != .failed {
            Haptics.failed()
        }
        banner = next
        guard let delay = next.autoDismissAfter else { return }
        configuration.settledBannerID = id
        bannerClearTask?.cancel()
        bannerClearTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, let self, self.banner?.record.id == id else { return }
            self.banner = nil
        }
    }

    private func stopWatchingBanner() {
        bannerTask?.cancel()
        bannerTask = nil
        bannerWatchID = nil
    }

    public func retractBanner() async {
        guard let mailbox, let banner else { return }
        // Its files are spoken for while the message is on its way from
        // the outbox back to the drafts.
        let files = MobileAttachments.fileIDs(of: banner.record.draft.attachments)
        heldFileIDs.formUnion(files)
        defer { heldFileIDs.subtract(files) }
        do {
            _ = try await mailbox.retract(banner.record.id)
            setNote("Send cancelled — nothing was delivered.")
            reopenRetracted(banner.record.draft)
            await refreshBanner()
            await refreshQueue()
        } catch {
            errorMessage = "The retract window closed. The message is already sent."
            await refreshBanner()
        }
    }

    /// A send that was taken back returns as a draft, and to the composer
    /// when nothing else is in the way: Undo is usually for changing the
    /// message, not for throwing it away. Its attachments come back with
    /// it; the files are uploaded again at the next send, since the server
    /// keeps an upload for one send only.
    private func reopenRetracted(_ sent: ComposeDraft) {
        let message = MobileAttachments.withoutUploads(sent)
        let saved = SavedDraft(
            id: UUID().uuidString,
            draft: message,
            kind: message.inReplyToMessageId == nil ? .new : .reply,
            threadId: nil,
            messageId: nil,
            isInline: false,
            // Whatever signature it carried is part of its text by now.
            signature: "",
            opening: ComposeDraft(to: []),
            updatedAt: Date()
        )
        guard keepDraft(saved) != nil, !isComposerPresented else { return }
        resume(saved)
    }

    public func dismissBanner() {
        guard let current = banner, current.canDismiss else { return }
        configuration.settledBannerID = current.record.id
        bannerClearTask?.cancel()
        banner = nil
        stopWatchingBanner()
    }

    public func cancel(item: MobileQueueItem) async {
        guard let mailbox else { return }
        do {
            _ = try await mailbox.cancel(item: item)
            setNote("Scheduled send cancelled.")
            await refreshQueue()
            await refreshBanner()
        } catch {
            errorMessage = friendlyMessage(error)
        }
    }

    public func retract(item: MobileQueueItem) async {
        guard let mailbox else { return }
        do {
            _ = try await mailbox.retract(item: item)
            setNote("Send cancelled — nothing was delivered.")
            await refreshQueue()
            await refreshBanner()
        } catch {
            errorMessage = friendlyMessage(error)
        }
    }

    // MARK: - Latency

    public func loadLatency() async {
        guard let mailbox else {
            latencyLines = []
            return
        }
        latencyLines = await mailbox.latencyReport()
    }
}
