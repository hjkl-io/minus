import MinusEmailCore
import MinusEmailDesign
import MinusEmailIOS
import SwiftUI

extension InboxScreen {
    /// The menu on a row of the Mac's list. What a single key also does
    /// says so at the end of its line, so the menu teaches the keys.
    @ViewBuilder
    func rowMenu(for thread: ThreadSummary, inInbox: Bool) -> some View {
        Button("Reply") {
            model.reply(toListed: thread.id)
        }
        .keyHint("r")
        Divider()
        if inInbox {
            Button("Archive") {
                leave(thread.id, inInbox: true)
            }
            .keyHint("e")
        } else {
            Button("Move to Inbox") {
                leave(thread.id, inInbox: false)
            }
        }
        if !inTrash {
            Button("Snooze…") {
                snoozeThreadID = thread.id
            }
            .keyHint("h")
        }
        Button(thread.unread ? "Mark as Read" : "Mark as Unread") {
            Task { await model.triage(.toggleRead, threadIds: [thread.id]) }
        }
        .keyHint("u")
        Button(thread.starred ? "Unstar" : "Star") {
            Task { await model.toggleStar(threadID: thread.id) }
        }
        .keyHint("s")
        if !inTrash, canLabel([thread.id]) {
            Button("Label…") {
                labelTargets = [thread.id]
            }
            .keyHint("l")
        }
        Divider()
        Button("Select") {
            selection = [thread.id]
        }
        .keyHint("x")
        Divider()
        if model.mailboxView == .spam {
            Button("Not Spam") {
                Task { await model.setSpam(false, threadIDs: [thread.id]) }
            }
        } else {
            Button("Report Spam") {
                Task { await model.setSpam(true, threadIDs: [thread.id]) }
            }
        }
        if !inTrash {
            Button("Move to Trash", role: .destructive) {
                Task { await model.trash(threadID: thread.id) }
            }
        }
    }
}

extension View {
    /// Shows a single key at the end of a menu's line: the key that does
    /// the same from the list. The menu is not in the menu bar, so the key
    /// is only shown by it; the list's own keys do the work.
    func keyHint(_ key: Character) -> some View {
        keyboardShortcut(KeyEquivalent(key), modifiers: [])
    }
}
