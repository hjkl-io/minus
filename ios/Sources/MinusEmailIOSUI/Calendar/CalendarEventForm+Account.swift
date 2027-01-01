import MinusEmailCore
import MinusEmailIOS
import SwiftUI

/// An account a new event can be put on.
struct CalendarAccountChoice: Identifiable {
    /// The account's key.
    let id: String
    let title: String
    let calendar: MobileCalendarModel
}

extension CalendarEventForm {
    /// The calendar of the account the event is going on: the one the
    /// form was opened from until another is chosen.
    var target: MobileCalendarModel {
        accountChoices.first { $0.id == chosenAccount }?.calendar ?? calendar
    }

    var isElsewhere: Bool {
        target !== calendar
    }

    /// The calendars of the chosen account that take new events.
    var writable: [EventCalendar] {
        isElsewhere ? elsewhereCalendars : calendar.writableCalendars
    }

    /// Shown in place of the calendars when the chosen account has none.
    var accountNote: String? {
        guard isElsewhere, !elsewhereBusy, elsewhereCalendars.isEmpty else { return nil }
        return "This account has no calendar that Minus can add an event to."
    }

    /// Which account the event goes on: asked only for a new event, and
    /// only with more than one account signed in.
    @ViewBuilder
    var accountPicker: some View {
        if !draft.isEditing, accountChoices.count > 1 {
            Picker("Account", selection: Binding(get: { chosenAccount }, set: choose)) {
                ForEach(accountChoices) { choice in
                    Text(choice.title).tag(choice.id)
                }
            }
        }
    }

    /// Another account's calendars are read when it is chosen: they are
    /// not known until its calendar has been opened once.
    private func choose(_ id: String) {
        chosenAccount = id
        elsewhereError = nil
        let model = target
        guard isElsewhere else {
            draft.calendarID = Self.first(of: calendar.writableCalendars) ?? draft.calendarID
            return
        }
        elsewhereCalendars = model.writableCalendars
        elsewhereBusy = true
        Task {
            await model.appear()
            guard chosenAccount == id else { return }
            elsewhereCalendars = model.writableCalendars
            draft.calendarID = Self.first(of: elsewhereCalendars) ?? ""
            elsewhereBusy = false
        }
    }

    /// The account's own calendar, or failing that the first it has.
    private static func first(of calendars: [EventCalendar]) -> String? {
        (calendars.first(where: \.primary) ?? calendars.first)?.id
    }

    func save() {
        // The form says what is wrong, under its fields.
        guard problem == nil, accountNote == nil, !elsewhereBusy else { return }
        let model = target
        let other = isElsewhere ? chosenAccount : nil
        Task {
            elsewhereBusy = other != nil
            let saved = await model.save(draft)
            elsewhereBusy = false
            guard saved else {
                elsewhereError = other == nil ? nil : model.actionError
                return
            }
            if let other {
                model.show(day: draft.start)
                onSavedElsewhere(other)
            }
            onSaved()
            dismiss()
        }
    }
}
