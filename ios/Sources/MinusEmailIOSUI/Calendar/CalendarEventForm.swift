import AuthenticationServices
import MinusEmailCore
import MinusEmailDesign
import MinusEmailIOS
import SwiftUI

/// A form to open: its own identity each time, so a second new event starts
/// from a clean form.
struct CalendarFormRequest: Identifiable {
    let id = UUID()
    let draft: MobileCalendarDraft
}

/// Asks the account to let Minus change its calendar, which is a further
/// permission than reading it. Google's own sign-in grants it.
struct CalendarChangesPrompt: ViewModifier {
    @EnvironmentObject private var model: MobileAppModel
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession
    @Binding var isPresented: Bool

    func body(content: Content) -> some View {
        content.confirmationDialog(
            "Let Minus change your calendar?",
            isPresented: $isPresented,
            titleVisibility: .visible
        ) {
            Button("Continue with Google") {
                Task {
                    await model.grantCalendarAccess { url in
                        try await webAuthenticationSession.authenticate(
                            using: url,
                            callbackURLScheme: model.signInCallbackScheme
                        )
                    }
                }
            }
            Button("Not now", role: .cancel) {}
        } message: {
            Text("Google will ask you to allow creating and changing events. Until then the calendar is read only.")
        }
    }
}

extension View {
    func calendarChangesPrompt(isPresented: Binding<Bool>) -> some View {
        modifier(CalendarChangesPrompt(isPresented: isPresented))
    }
}

/// Writes a new event, or changes an existing one.
///
/// A timed event's start and end are shown on the clock of the event's own
/// time zone, which is named in the form and sent with the event: guests
/// see it in their zone. An all-day event has no clock and no zone.
struct CalendarEventForm: View {
    @Environment(\.minusEmailPalette) private var palette
    @Environment(\.dismiss) var dismiss
    @ObservedObject var calendar: MobileCalendarModel
    @State var draft: MobileCalendarDraft
    /// The accounts a new event can go on. Fewer than two: nothing is asked.
    var accountChoices: [CalendarAccountChoice] = []
    /// The account the form was opened from, and then the one chosen.
    @State var chosenAccount = ""
    /// Called once the event is saved, before the form closes.
    var onSaved: () -> Void = {}
    /// Called with the account's key when the event went on another
    /// account than the one the form was opened from.
    var onSavedElsewhere: (String) -> Void = { _ in }

    @State var elsewhereCalendars: [EventCalendar] = []
    @State var elsewhereBusy = false
    @State var elsewhereError: String?

    @State private var isPickingZone = false
    /// The start was moved by a change of zone, not by the reader.
    @State private var startMovedByZone = false

    private var zone: TimeZone {
        TimeZone(identifier: draft.timeZoneID) ?? TimeZone.current
    }

    private var isSaving: Bool {
        calendar.isSaving || elsewhereBusy
    }

    var problem: String? {
        draft.problem(calendar: Calendar.current)
    }

    var body: some View {
        NavigationStack {
            PageForm {
                Section {
                    TextField("Title", text: $draft.title)
                }

                Section {
                    Toggle("All day", isOn: $draft.allDay)
                    if draft.allDay {
                        DatePicker("Starts", selection: $draft.start, displayedComponents: .date)
                        DatePicker(
                            "Ends",
                            selection: $draft.end,
                            in: draft.start...,
                            displayedComponents: .date
                        )
                    } else {
                        DatePicker("Starts", selection: $draft.start)
                            .environment(\.timeZone, zone)
                        DatePicker("Ends", selection: $draft.end, in: draft.start...)
                            .environment(\.timeZone, zone)
                        Button {
                            isPickingZone = true
                        } label: {
                            LabeledContent(
                                "Time zone",
                                value: MobileCalendarZone.label(draft.timeZoneID, at: draft.start)
                            )
                        }
                        .foregroundColor(palette.textPrimary.color)
                    }
                } footer: {
                    if !draft.allDay {
                        Text("The times are in this time zone. Guests see them in their own.")
                    }
                }

                if !draft.isEditing {
                    Section {
                        Picker("Repeats", selection: $draft.repeats) {
                            ForEach(MobileCalendarRepeat.allCases, id: \.self) { option in
                                Text(option.title).tag(option)
                            }
                        }
                        if draft.repeats != .never {
                            Toggle("Ends on a day", isOn: repeatEnds)
                            if draft.repeatsUntil != nil {
                                DatePicker(
                                    "Last day",
                                    selection: repeatUntil,
                                    in: draft.start...,
                                    displayedComponents: .date
                                )
                            }
                        }
                    }
                }

                Section {
                    accountPicker
                    if !draft.isEditing, writable.count > 1 {
                        Picker("Calendar", selection: $draft.calendarID) {
                            ForEach(writable, id: \.id) { option in
                                Text(option.name).tag(option.id)
                            }
                        }
                    }
                    TextField("Place", text: $draft.location)
                }

                Section {
                    TextField("Email addresses", text: $draft.guests, axis: .vertical)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        #endif
                    if !draft.hasCall {
                        Toggle("Add a Google Meet link", isOn: $draft.addMeet)
                    }
                } header: {
                    Text("Guests")
                } footer: {
                    Text("Separate addresses with commas. Google emails each guest an invitation, and tells them when the event changes.")
                }

                Section("Notes") {
                    TextField("Notes", text: $draft.notes, axis: .vertical)
                        .lineLimit(3...8)
                }

                if let message = problem ?? accountNote ?? elsewhereError ?? calendar.actionError {
                    Section {
                        Text(message)
                            .foregroundColor(palette.danger.color)
                    }
                }
            }
            .sheetBar(
                draft.isEditing ? "Edit event" : "New event",
                isBusy: isSaving,
                close: { dismiss() },
                trailing: { MainButton(title: isSaving ? "Saving…" : "Save", isBusy: isSaving) { save() } }
            )
            .sheet(isPresented: $isPickingZone) {
                CalendarZonePicker(selected: draft.timeZoneID, at: draft.start) { identifier in
                    moveZone(to: identifier)
                }
                .macSheetSize(width: MinusEmailSheetWidth.narrow, height: MinusEmailSheetHeight.regular)
            }
            // Moving the start moves the end with it, so the length is kept.
            .onChange(of: draft.start) { previous, _ in
                if startMovedByZone {
                    startMovedByZone = false
                } else {
                    draft.moveStart(from: previous)
                }
            }
            // An all-day event is whole days on this phone: bring a timed
            // event from another zone home first, keeping what its clock says,
            // so it does not land on the day before or after.
            .onChange(of: draft.allDay) { _, allDay in
                if allDay {
                    moveZone(to: TimeZone.current.identifier)
                }
            }
            .onAppear {
                calendar.actionError = nil
            }
        }
        .tint(palette.accent.color)
        .interactiveDismissDisabled(calendar.isSaving)
    }

    /// Whether the repeat has a last day. Turning it on starts three months
    /// out.
    private var repeatEnds: Binding<Bool> {
        Binding(
            get: { draft.repeatsUntil != nil },
            set: { ends in
                draft.repeatsUntil = ends
                    ? Calendar.current.date(byAdding: .month, value: 3, to: draft.start)
                    : nil
            }
        )
    }

    private var repeatUntil: Binding<Date> {
        Binding(
            get: { draft.repeatsUntil ?? draft.start },
            set: { draft.repeatsUntil = $0 }
        )
    }

    private func moveZone(to identifier: String) {
        let before = draft.start
        draft.move(toZone: identifier)
        // The end moved with it already.
        startMovedByZone = draft.start != before
    }

}

/// Every time zone, by place, with a search.
struct CalendarZonePicker: View {
    @Environment(\.dismiss) private var dismiss
    let selected: String
    /// The moment the offsets are told for: the event's start.
    let at: Date
    let onPick: (String) -> Void

    @State private var search = ""

    private var zones: [String] {
        let all = TimeZone.knownTimeZoneIdentifiers
        let wanted = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !wanted.isEmpty else { return all }
        return all.filter {
            $0.replacingOccurrences(of: "_", with: " ").lowercased().contains(wanted)
        }
    }

    var body: some View {
        NavigationStack {
            List(zones, id: \.self) { identifier in
                Button {
                    onPick(identifier)
                    dismiss()
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: MinusEmailSpacing.hairline) {
                            Text(MobileCalendarZone.label(identifier, at: at))
                            Text(identifier)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if identifier == selected {
                            Image(systemName: "checkmark")
                                .accessibilityLabel("Chosen")
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .searchable(text: $search, prompt: "City or region")
            .navigationTitle("Time zone")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    SheetCloseButton {
                        dismiss()
                    }
                }
            }
        }
    }
}
