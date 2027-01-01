import MinusEmailCore
import MinusEmailIOS
import SwiftUI

#if canImport(UIKit)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// What a key asks of the screen that is showing. The model decides which
/// thread a key is about; the screen that owns the sheet, the field or the
/// selection carries it out and clears the request.
enum MobileKeyRequest: Equatable {
    case snooze(String)
    case label([String])
    case reply(String)
    case search
    /// Escape ended a search: the list puts its search field away.
    case endSearch
    case closeThread
    /// The row keys, with a thread open: read on in it, down for a step
    /// above zero and up for one below. The page keys move a page.
    case scrollThread(Int, page: Bool)
    /// Start selecting with this row, or add it to the selection or take it
    /// out.
    case select(String)
    /// A key pressed while rows are selected: it acts on all of them.
    case selection(MailAction)
}

/// The single keys of the keyboard flow, the same on the Mac, the iPad and
/// an iPhone with a keyboard: j and k or the arrows to move, Return to open, e to archive,
/// h to snooze, s to star, u for read or unread, l to label, x to select,
/// r to reply, c for a new message, / to search and Escape to step back.
///
/// Keys typed into a text field go to the field: the model lets a key
/// pass while text is being edited.
struct KeyboardShortcutLayer: View {
    @EnvironmentObject private var model: MobileAppModel

    var body: some View {
        #if os(macOS)
        // The Mac watches the keyboard itself: there a button's key would
        // be taken from a text field being typed in.
        Color.clear
            .frame(width: 0, height: 0)
            .onAppear { MacKeyboard.install(model: model) }
            // All Inboxes brings another account forward without drawing
            // the screen anew: the keys follow the account in front.
            .onChange(of: ObjectIdentifier(model)) { _, _ in MacKeyboard.install(model: model) }
        #else
        Color.clear
            .frame(width: 0, height: 0)
            .onAppear { HardwareKeys.install(model: model) }
            .onChange(of: ObjectIdentifier(model)) { _, _ in HardwareKeys.install(model: model) }
        #endif
    }
}

/// Whether the keyboard is typing into something. A second guard under the
/// system's own: a key that reaches the shortcuts while text is being edited
/// does nothing.
@MainActor
enum KeyboardFocus {
    static var isEditingText: Bool {
        #if canImport(UIKit)
        guard let responder = UIResponder.minusEmailFirstResponder else { return false }
        if responder is UITextField || responder is UITextView {
            return true
        }
        // A message's web view takes text input too, but reading one is not
        // typing.
        return responder is UITextInput && !String(describing: type(of: responder)).hasPrefix("WK")
        #elseif os(macOS)
        // A field being edited is edited through a text view.
        guard let responder = NSApp.keyWindow?.firstResponder else { return false }
        if let text = responder as? NSTextView {
            return text.isEditable
        }
        return false
        #else
        return false
        #endif
    }
}

#if canImport(UIKit)
extension UIResponder {
    private static weak var minusEmailFound: UIResponder?

    /// The responder the keyboard is talking to, found by sending an action
    /// to nobody in particular: the first responder is the one that gets it.
    static var minusEmailFirstResponder: UIResponder? {
        minusEmailFound = nil
        UIApplication.shared.sendAction(#selector(minusEmailCapture), to: nil, from: nil, for: nil)
        return minusEmailFound
    }

    @objc private func minusEmailCapture() {
        UIResponder.minusEmailFound = self
    }
}
#endif

#if os(macOS)
/// The Mac's keys, from one watch on the app's key presses, as the first
/// Mac app had. A key that does something is used up; any other goes on to
/// whatever would have had it.
@MainActor
enum MacKeyboard {
    private static var monitor: Any?
    private static weak var model: MobileAppModel?

    static func install(model: MobileAppModel) {
        self.model = model
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let used = MainActor.assumeIsolated { handle(event) }
            return used ? nil : event
        }
    }

    private static func handle(_ event: NSEvent) -> Bool {
        guard let model, let window = event.window, !window.isSheet, window.attachedSheet == nil else {
            return false
        }
        // Keys with Command, Control or Option belong to the menus.
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags.isDisjoint(with: [.command, .control, .option]) else { return false }

        var key: String
        switch event.keyCode {
        case 36, 76:
            key = "return"
        case 53:
            key = "escape"
        case 125:
            key = "j"
        case 126:
            key = "k"
        case 121:
            key = "pagedown"
        case 116:
            key = "pageup"
        case 49:
            // Space reads on a page, and with Shift back one, as it does
            // in a browser.
            key = flags.contains(.shift) ? "pageup" : "pagedown"
        default:
            key = ""
        }
        // From the search field, the down arrow and Return go to what was
        // found: the field lets go, and the keys are the list's again.
        if model.isSearching, [36, 76, 125].contains(event.keyCode),
           let field = window.firstResponder as? NSTextView, field.isFieldEditor,
           !field.hasMarkedText() {
            window.makeFirstResponder(nil)
            model.keysToResults()
            return true
        }
        switch event.keyCode {
        case 36, 76, 53, 125, 126, 121, 116, 49:
            break
        default:
            guard let characters = event.charactersIgnoringModifiers, characters.count == 1,
                  let character = characters.first
            else { return false }
            // Shift is part of typing "/" on some keyboards, but a capital
            // letter is not one of the keys.
            if flags.contains(.shift), character.isLetter {
                return false
            }
            key = characters.lowercased()
        }
        return model.handleKey(MinusEmailCore.KeyPress(key))
    }
}
#endif

extension MobileAppModel {
    /// The thread a key acts on: the open one, or the row the keys are on.
    private var keyTarget: String? {
        if let open = path.last {
            return open
        }
        guard let cursor = keyCursor, visibleThreads.contains(where: { $0.id == cursor }) else {
            return nil
        }
        return cursor
    }

    /// Carries out a key. False when the key was not for the list or the
    /// open thread, and should go wherever it was going.
    @discardableResult
    func handleKey(_ press: MinusEmailCore.KeyPress) -> Bool {
        guard phase == .ready else { return false }
        if switchTab(for: press) { return true }
        guard tab == .mail else { return false }
        if press.key == "escape", isMailboxMenuPresented {
            isMailboxMenuPresented = false
            return true
        }
        guard !isComposerPresented, !isDraftsPresented, !isSendLaterPresented, !isMailboxMenuPresented,
              !showsQueue else {
            return false
        }
        // Escape closes the reply being typed, so it is not held back by it.
        if press.key == "escape" {
            return stepBack()
        }
        guard !KeyboardFocus.isEditingText else { return false }
        if let page = Self.pageSteps[press.key] {
            // A page at a time is for reading: the list has the row keys.
            guard !path.isEmpty, !isSelectingThreads else { return false }
            keyRequest = .scrollThread(page, page: true)
            return true
        }
        if press.key == "return" {
            guard path.isEmpty, !isSelectingThreads, let id = keyTarget else { return false }
            keyCursor = nil
            path = [id]
            return true
        }
        guard let action = KeyboardMap.action(for: press) else { return false }
        if isSelectingThreads {
            selectionKey(action)
        } else {
            threadKey(action)
        }
        return true
    }

    /// The keys for the main screens, in the order the bar shows them: 1
    /// for mail and 2 for the calendar. They work from either screen, and
    /// not while something is being typed or a sheet is up.
    private static let tabKeys: [String: MobileTab] = ["1": .mail, "2": .calendar]

    private func switchTab(for press: MinusEmailCore.KeyPress) -> Bool {
        guard press.modifiers.isEmpty, let wanted = Self.tabKeys[press.key],
              !isComposerPresented, !isDraftsPresented, !isSendLaterPresented, !isMailboxMenuPresented,
              !showsQueue, !isSelectingThreads, calendar.selectedEvent == nil,
              !KeyboardFocus.isEditingText
        else { return false }
        tab = wanted
        return true
    }

    /// The keys that move a page of an open thread, and which way.
    private static let pageSteps = ["pagedown": 1, "pageup": -1]

    /// False when there was nothing to step back from.
    private func stepBack() -> Bool {
        if isSelectingThreads {
            keyRequest = .selection(.dismiss)
        } else if !path.isEmpty {
            keyRequest = .closeThread
        } else if keyCursor != nil {
            keyCursor = nil
        } else if !query.isEmpty {
            // Last of all, the search: back to the list it was made from.
            query = ""
            keyRequest = .endSearch
        } else {
            return false
        }
        return true
    }

    /// The search field gives the keys to what was found: they are on a
    /// row of it, the first unless they were on one already. A thread left
    /// open from before the search is put away, so that the row keys move
    /// in the list and do not read on in that thread.
    func keysToResults() {
        if !path.isEmpty {
            path = []
        }
        let ids = visibleThreads.map(\.id)
        if let cursor = keyCursor, ids.contains(cursor) {
            return
        }
        keyCursor = ids.first
    }

    /// An arrow pressed while the search field has the keys. With the keys
    /// on a row already, the arrow moves from it; otherwise the down arrow
    /// goes to the first of what was found. False when the arrow is the
    /// field's to keep: up, with no row to move from.
    func arrowFromSearchField(_ step: Int) -> Bool {
        let ids = visibleThreads.map(\.id)
        if let cursor = keyCursor, ids.contains(cursor) {
            moveCursor(by: step)
            return true
        }
        guard step > 0, let first = ids.first else { return false }
        keyCursor = first
        return true
    }

    /// Starts a reply to a thread of the list. An open thread is told at
    /// once; a closed one is opened, and begins the reply when it is there
    /// to reply to.
    func reply(toListed id: String) {
        if path.last == id {
            keyRequest = .reply(id)
        } else {
            replyOnOpen = id
            keyCursor = nil
            path = [id]
        }
    }

    /// The row keys move the row the keys are on. With a thread open they
    /// open the next thread or the one before.
    private func moveCursor(by step: Int) {
        let ids = visibleThreads.map(\.id)
        let from = path.last ?? keyCursor ?? keyOrigin
        guard let next = MobileKeyboard.step(from: from, in: ids, by: step) else { return }
        if path.isEmpty {
            keyCursor = next
        } else if next != path.last {
            path = [next]
        }
    }

    /// In the list the row keys move from row to row. With a thread open
    /// they read on in it, and the thread says when it has come to its end.
    private func stepOrScroll(by step: Int) {
        if path.isEmpty {
            moveCursor(by: step)
        } else {
            keyRequest = .scrollThread(step, page: false)
        }
    }

    /// The open thread is at its end in the direction a row key asked for:
    /// the key goes on to the next thread, or the one before.
    func threadHasNoMore(inDirection step: Int) {
        moveCursor(by: step)
    }

    private func selectionKey(_ action: MailAction) {
        switch action {
        case .nextThread:
            moveCursor(by: 1)
        case .previousThread:
            moveCursor(by: -1)
        case .toggleSelection:
            if let id = keyTarget {
                keyRequest = .select(id)
            }
        case .archive, .toggleRead, .star, .label:
            keyRequest = .selection(action)
        default:
            break
        }
    }

    private func threadKey(_ action: MailAction) {
        switch action {
        case .nextThread:
            stepOrScroll(by: 1)
            return
        case .previousThread:
            stepOrScroll(by: -1)
            return
        case .compose:
            beginCompose()
            return
        case .search:
            // The field belongs to the list, which a thread covers except
            // on the Mac.
            if path.isEmpty || Platform.isMac {
                keyRequest = .search
            }
            return
        default:
            break
        }

        guard let id = keyTarget else { return }
        let listShows = path.isEmpty || Platform.isMac
        if action == .toggleSelection {
            // The list keeps the selection, whichever account a row is of;
            // on the Mac the list is still there beside an open thread.
            if listShows {
                keyRequest = .select(id)
            }
            return
        }
        // A thread of another account, in the combined inbox: that account
        // comes on screen, with the keys where they are, and does it.
        if let other = elsewhere(id) {
            combined?.focus(other)
            other.threadKey(action)
            return
        }
        switch action {
        case .archive:
            guard isInInbox(id) else { return }
            let next = MobileKeyboard.neighbour(of: id, in: visibleThreads.map(\.id))
            if path.isEmpty {
                keyCursor = next
            } else if Platform.isMac, let next {
                // Beside the list the reader carries on with the next one.
                path = [next]
            } else {
                path = []
            }
            Haptics.firm()
            Task { await archive(threadID: id) }
        case .toggleRead:
            if path.isEmpty {
                Task { await triage(.toggleRead, threadIds: [id]) }
            } else {
                Task { await markUnread(threadID: id) }
            }
        case .star:
            Task { await toggleStar(threadID: id) }
        case .snooze:
            keyRequest = .snooze(id)
        case .label:
            if listShows {
                keyRequest = .label([id])
            }
        case .reply:
            reply(toListed: id)
        default:
            break
        }
    }
}
