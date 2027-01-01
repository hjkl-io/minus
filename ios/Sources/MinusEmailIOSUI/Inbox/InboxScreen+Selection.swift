import Combine
import MinusEmailCore
import MinusEmailDesign
import MinusEmailIOS
import SwiftUI

extension InboxScreen {
    /// A finger sliding over the rows picks every row it passes, as in
    /// Photos: down the circles at once, or anywhere on a row after holding
    /// it. The first row decides whether the slide selects or clears, except
    /// that the hold which began the selection always selects.
    func dragSelect(to y: CGFloat, adding: Bool) {
        guard let picked = selection else { return }
        if selectDrag == nil {
            let first = rowFrames.ids(between: y, and: y).first
            selectDrag = SelectDrag(
                startY: y,
                before: picked,
                adds: adding || (first.map { !picked.contains($0) } ?? true)
            )
        }
        guard let drag = selectDrag else { return }
        let passed = rowFrames.ids(between: drag.startY, and: y)
        selection = drag.adds ? drag.before.union(passed) : drag.before.subtracting(passed)
    }

    /// On the Mac, a click with Command held picks a row or lets it go, and
    /// one with Shift held picks every row from the last one picked to this.
    /// True when the click was one of those.
    func modifierClick(_ id: String) -> Bool {
        #if os(macOS)
        let flags = NSEvent.modifierFlags
        if flags.contains(.shift) {
            let ids = model.visibleThreads.map(\.id)
            let from = [selectAnchor, model.keyCursor, model.path.last]
                .compactMap { $0 }
                .first { ids.contains($0) } ?? id
            guard let first = ids.firstIndex(of: from), let last = ids.firstIndex(of: id) else {
                return false
            }
            selection = (selection ?? []).union(ids[min(first, last)...max(first, last)])
            return true
        }
        if flags.contains(.command) {
            if selection == nil {
                selection = [id]
            } else {
                toggle(id)
            }
            selectAnchor = id
            return true
        }
        #endif
        return false
    }

    func toggle(_ id: String) {
        guard var picked = selection else { return }
        if picked.contains(id) {
            picked.remove(id)
        } else {
            picked.insert(id)
        }
        selection = picked
    }

    /// Labels are an account's own. In the combined inbox the threads to
    /// label must all be of one account; otherwise a note says why not.
    func canLabel(_ ids: [String]) -> Bool {
        guard let first = ids.first else { return false }
        let owner = model.owner(of: first)
        guard ids.contains(where: { model.owner(of: $0) !== owner }) else { return true }
        model.errorMessage = "Labels belong to one account. Select threads of one account to label them together."
        return false
    }

    func act(_ intent: MobileTriageIntent) {
        let ids = Array(selection ?? [])
        selection = nil
        // The mail leaves: felt, as a swipe or the button in a thread is.
        if intent == .archive || intent == .trash {
            Haptics.firm()
        }
        Task { await model.triage(intent, threadIds: ids) }
    }

    func restoreSelected() {
        let ids = Array(selection ?? [])
        selection = nil
        Task { await model.moveToInbox(threadIDs: ids) }
    }
}
