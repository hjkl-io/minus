import AuthenticationServices
import Combine
import MinusEmailCore
import MinusEmailIOS
import Foundation

extension MobileAppModel {
    // MARK: - Triage

    public func triage(
        _ intent: MobileTriageIntent,
        threadIds: [String],
        reportErrors: Bool = true
    ) async {
        // In the combined inbox, each account does its own threads.
        let own = await keepingOwn(threadIds) { other, theirs in
            await other.triage(intent, threadIds: theirs, reportErrors: reportErrors)
        }
        await triageOwn(intent, threadIds: own, reportErrors: reportErrors)
    }

    private func triageOwn(
        _ intent: MobileTriageIntent,
        threadIds: [String],
        reportErrors: Bool
    ) async {
        guard let mailbox, !threadIds.isEmpty else { return }
        let ids = Set(threadIds)
        // Where the threads are now, which is where an undo puts them back.
        let undo = MobileTriageUndo(
            intent: intent,
            threadIds: threadIds,
            inInbox: Set(threadIds.filter { openThreadIsInInbox($0) })
        )

        // Optimistic: the rows change now, the cache is re-read after the call.
        threads = MobileTriageProjection.apply(intent, to: threads, threadIds: ids, in: mailboxView)
        searchResults = MobileTriageProjection.apply(intent, to: searchResults, threadIds: ids)
        switch intent {
        case .archive, .trash, .snooze:
            inboxThreadIDs.subtract(ids)
        case .moveToInbox:
            inboxThreadIDs.formUnion(ids)
        case .toggleRead, .toggleStar, .markRead:
            break
        }

        // What a reminder for a snoozed row would say, read before the row
        // leaves the list.
        let snoozeLines = mailOnPhone ? reminderLines(for: threadIds) : [:]

        do {
            _ = try await mailbox.triage(intent, threadIds: threadIds)
            if mailOnPhone {
                updateReminders(after: intent, threadIds: threadIds, lines: snoozeLines)
            }
            // Only once the server has it: an undo sent before that could
            // arrive first. An action with nothing to take back (a thread
            // read on opening, a star) leaves the line of the last one.
            if let undo {
                offerUndo(undo)
            }
        } catch {
            if reportErrors {
                errorMessage = friendlyMessage(error)
            }
        }
        await loadCachedMail()
    }

    /// Shows the line with Undo for a few seconds. A newer archive, trash
    /// or snooze takes the line over.
    private func offerUndo(_ undo: MobileTriageUndo) {
        triageUndoTask?.cancel()
        triageUndo = undo
        triageUndoTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 7_000_000_000)
            guard !Task.isCancelled, let self, self.triageUndo == undo else { return }
            self.triageUndo = nil
        }
    }

    /// Who a snoozed thread is from and what it is about, for the reminder
    /// this phone sets when no server will remind.
    private func reminderLines(for threadIds: [String]) -> [String: (title: String, body: String)] {
        var lines: [String: (title: String, body: String)] = [:]
        for id in threadIds {
            guard let row = threads.first(where: { $0.id == id })
                ?? searchResults.first(where: { $0.id == id })
            else { continue }
            let sender = row.participants.first.map { $0.name ?? $0.email } ?? "Snoozed mail"
            lines[id] = (sender, "Reminder: \(row.subject.isEmpty ? "(No subject)" : row.subject)")
        }
        return lines
    }

    /// A snooze sets a reminder on this phone; anything that moves the
    /// thread takes it back.
    private func updateReminders(
        after intent: MobileTriageIntent,
        threadIds: [String],
        lines: [String: (title: String, body: String)]
    ) {
        switch intent {
        case .snooze(let date):
            guard notificationsEnabled else { return }
            for id in threadIds {
                let line = lines[id] ?? ("Snoozed mail", "A snoozed thread is back in your inbox.")
                PushNotifications.setReminder(
                    threadID: id,
                    accountKey: accountKey,
                    title: line.0,
                    body: line.1,
                    at: date
                )
            }
        case .archive, .trash, .moveToInbox:
            PushNotifications.cancelReminders(threadIDs: threadIds)
        case .markRead, .toggleRead, .toggleStar:
            break
        }
    }

    /// Puts the threads of the last archive, trash or snooze back where
    /// they were.
    public func undoTriage() async {
        guard let mailbox, let undo = triageUndo else { return }
        triageUndoTask?.cancel()
        triageUndo = nil
        do {
            try await mailbox.undo(undo)
            if mailOnPhone {
                PushNotifications.cancelReminders(threadIDs: undo.steps.flatMap(\.threadIds))
            }
            inboxThreadIDs.formUnion(undo.inboxThreadIds)
        } catch {
            errorMessage = friendlyMessage(error)
        }
        await loadCachedMail()
    }

    public func dismissTriageUndo() {
        triageUndoTask?.cancel()
        triageUndo = nil
    }

    public func archive(threadID: String) async {
        await triage(.archive, threadIds: [threadID])
    }

    // MARK: - Spam

    /// The mail service's own label for spam, once the labels are known.
    private var spamLabel: MailLabel? {
        labels.first { $0.kind == .system && $0.name == "SPAM" }
    }

    /// Whether the open thread is in spam, so its menu offers the way out.
    public func isSpam(threadID: String) -> Bool {
        if mailboxView == .spam, !isSearching, threads.contains(where: { $0.id == threadID }) {
            return true
        }
        return thread(for: threadID)?.labels.contains { $0.kind == .system && $0.name == "SPAM" } ?? false
    }

    /// Reports threads as spam, or brings them back from it to the inbox.
    public func setSpam(_ spam: Bool, threadIDs: [String]) async {
        let own = await keepingOwn(threadIDs) { other, theirs in
            await other.setSpam(spam, threadIDs: theirs)
        }
        await setSpamOwn(spam, threadIDs: own)
    }

    private func setSpamOwn(_ spam: Bool, threadIDs: [String]) async {
        guard let mailbox, !threadIDs.isEmpty else { return }
        guard let label = spamLabel else {
            errorMessage = "Spam is not available for this account yet. Pull the list down to refresh and try again."
            return
        }
        let ids = Set(threadIDs)
        // The rows leave the list at once, wherever it is.
        threads.removeAll { ids.contains($0.id) }
        searchResults.removeAll { ids.contains($0.id) }
        inboxThreadIDs.subtract(ids)
        if let open = path.last, ids.contains(open) {
            path = []
        }
        do {
            try await mailbox.setSpam(spam, label: label, threadIds: threadIDs)
            let many = threadIDs.count > 1
            if spam {
                setNote(many ? "\(threadIDs.count) threads reported as spam" : "Reported as spam")
            } else {
                setNote(many ? "\(threadIDs.count) threads moved to the inbox" : "Moved to the inbox")
            }
        } catch {
            errorMessage = friendlyMessage(error)
        }
        await loadCachedMail()
    }

    // MARK: - Unsubscribe

    /// Finds out whether the open thread is a mailing that can be left:
    /// from the headers of its last message, else from a link in it. A
    /// conversation the account has written in is not asked about.
    public func findUnsubscribe(threadID: String) async {
        guard !isDemo, phase == .ready, let thread = self.thread(for: threadID),
              let message = thread.messages.last
        else { return }
        let mine = Set(([accountEmail ?? ""] + aliasEmails).map { $0.lowercased() })
        guard !thread.messages.contains(where: { mine.contains($0.from.email.lowercased()) }),
              !unsubscribeAsked.contains(message.id)
        else { return }
        unsubscribeAsked.insert(message.id)
        let backend = self.backend
        var found: MailUnsubscribe?
        do {
            found = try await backend.unsubscribe(messageID: message.id)
        } catch {
            // Asked again the next time the thread is opened.
            unsubscribeAsked.remove(message.id)
        }
        if let found = found ?? MailUnsubscribe.page(inHTML: message.bodyHtml) {
            unsubscribes[threadID] = found
        }
    }

    /// Leaves the mailing. A sender that only offers a page gets it back
    /// to open; the other ways are done here and said in a note.
    public func unsubscribe(threadID: String) async -> URL? {
        guard let option = unsubscribes[threadID] else { return nil }
        switch option.way {
        case .page(let url):
            return url
        case .oneClick(let url):
            do {
                let (_, response) = try await URLSession.shared.data(for: MailUnsubscribe.oneClickRequest(url))
                guard let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status) else {
                    throw URLError(.badServerResponse)
                }
                unsubscribes[threadID] = nil
                setNote("Unsubscribed")
            } catch {
                errorMessage = "The sender did not accept the request to unsubscribe. Try again later."
            }
        case .mail(let link):
            guard let mailbox else { return nil }
            do {
                _ = try await mailbox.send(MailUnsubscribe.message(link, from: accountEmail))
                unsubscribes[threadID] = nil
                setNote("Asked the sender to unsubscribe you")
                await refreshQueue()
            } catch {
                errorMessage = friendlyMessage(error)
            }
        }
        return nil
    }
}
