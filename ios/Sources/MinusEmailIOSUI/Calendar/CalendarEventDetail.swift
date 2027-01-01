import AuthenticationServices
import MinusEmailCore
import MinusEmailDesign
import MinusEmailIOS
import SwiftUI

/// Everything about one event, and what the reader may do with it: answer
/// an invitation, or change or delete an event that is theirs to change.
struct CalendarEventDetail: View {
    @Environment(\.minusEmailPalette) private var palette
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    let event: MobileCalendarEvent
    @ObservedObject var calendar: MobileCalendarModel

    @State private var formRequest: CalendarFormRequest?
    /// An answer waiting to hear whether it is for this event or all of them.
    @State private var pendingResponse: CalendarResponse?
    @State private var isConfirmingDelete = false
    @State private var isAskingToAllowChanges = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: MinusEmailSpacing.lg) {
                    VStack(alignment: .leading, spacing: MinusEmailSpacing.xs) {
                        Text(event.title)
                            .minusEmailType(MinusEmailTypography.title)
                            .foregroundColor(palette.textPrimary.color)
                        Text(CalendarFormat.when(event))
                            .minusEmailType(MinusEmailTypography.body)
                            .foregroundColor(palette.textSecondary.color)
                        if let zone = CalendarFormat.otherZone(event) {
                            Text(zone)
                                .minusEmailType(MinusEmailTypography.footnote)
                                .foregroundColor(palette.textTertiary.color)
                        }
                        if event.isRepeating {
                            Text("Repeats")
                                .minusEmailType(MinusEmailTypography.footnote)
                                .foregroundColor(palette.textTertiary.color)
                        }
                    }

                    if event.canRespond {
                        row("Going?") {
                            HStack(spacing: MinusEmailSpacing.sm) {
                                answerButton("Yes", .accepted)
                                answerButton("Maybe", .tentative)
                                answerButton("No", .declined)
                            }
                        }
                    }

                    if let link = event.details.meetingUrl.flatMap(URL.init(string:)) {
                        Button {
                            openURL(link)
                        } label: {
                            Label("Join the call", systemImage: "video")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(palette.accent.color)
                    }

                    if let name = event.calendarName {
                        row("Calendar") {
                            HStack(spacing: MinusEmailSpacing.xs) {
                                Circle()
                                    .fill(Color(calendarHex: event.colorHex) ?? palette.accent.color)
                                    .frame(width: MinusEmailMark.dot, height: MinusEmailMark.dot)
                                Text(name)
                            }
                        }
                    }
                    if let location = event.details.location {
                        row("Where") {
                            Text(location)
                        }
                    }
                    if !event.details.attendees.isEmpty {
                        row("Guests") {
                            VStack(alignment: .leading, spacing: MinusEmailSpacing.xxs) {
                                ForEach(event.details.attendees, id: \.email) { guest in
                                    Text(CalendarFormat.guest(guest))
                                }
                            }
                        }
                    }
                    if let notes = CalendarFormat.notes(event.details.notes) {
                        row("Notes") {
                            Text(notes)
                        }
                    }

                    if let problem = calendar.actionError {
                        Text(problem)
                            .minusEmailType(MinusEmailTypography.footnote)
                            .foregroundColor(palette.danger.color)
                    }

                    HStack(spacing: MinusEmailSpacing.sm) {
                        if event.canEdit {
                            Button("Edit") {
                                edit()
                            }
                            .buttonStyle(.bordered)
                            .tint(palette.accent.color)
                            Button("Delete", role: .destructive) {
                                if calendar.canWrite {
                                    isConfirmingDelete = true
                                } else {
                                    isAskingToAllowChanges = true
                                }
                            }
                            .buttonStyle(.bordered)
                        }
                        if let page = event.details.webUrl.flatMap(URL.init(string:)) {
                            Button("Open in Google Calendar") {
                                openURL(page)
                            }
                            .buttonStyle(.bordered)
                            .tint(palette.accent.color)
                        }
                    }
                }
                .padding(MinusEmailSpacing.xl)
                .frame(maxWidth: MinusEmailLayout.readingMaxWidth, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .disabled(calendar.isSaving)
            }
            .minusEmailScreenBackground(palette)
            .sheetBar("Event", closeLabel: "Done", isBusy: calendar.isSaving, close: { dismiss() }, trailing: {
                if calendar.isSaving {
                    ProgressView()
                }
            })
            .sheet(item: $formRequest) { request in
                CalendarEventForm(calendar: calendar, draft: request.draft) {
                    // The event shown here is the old one now.
                    dismiss()
                }
                .macSheetSize()
                .environment(\.minusEmailPalette, palette)
                .bottomSheet()
            }
            .calendarChangesPrompt(isPresented: $isAskingToAllowChanges)
            // A repeating event is answered for one day or for all of them.
            .confirmationDialog(
                "Answer for",
                isPresented: Binding(
                    get: { pendingResponse != nil },
                    set: { if !$0 { pendingResponse = nil } }
                ),
                titleVisibility: .visible
            ) {
                // Taken now: the answer is cleared as the dialog closes.
                if let response = pendingResponse {
                    Button("This event") {
                        send(response, to: event.id)
                    }
                    Button("All events") {
                        send(response, to: event.details.recurringEventId ?? event.id)
                    }
                }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog(
                event.isRepeating ? "Delete this repeating event?" : "Delete this event?",
                isPresented: $isConfirmingDelete,
                titleVisibility: .visible
            ) {
                Button(event.isRepeating ? "Delete this event" : "Delete", role: .destructive) {
                    delete(event.id)
                }
                if event.isRepeating, let series = event.details.recurringEventId {
                    Button("Delete all events", role: .destructive) {
                        delete(series)
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This cannot be undone. Guests are told it was cancelled.")
            }
            .onAppear {
                calendar.actionError = nil
            }
        }
    }

    /// One of the three answers. The one already given is the filled one.
    @ViewBuilder
    private func answerButton(_ title: String, _ response: CalendarResponse) -> some View {
        if event.details.myResponse == response {
            Button(title) {
                answer(response)
            }
            .buttonStyle(.borderedProminent)
            .tint(palette.accent.color)
        } else {
            Button(title) {
                answer(response)
            }
            .buttonStyle(.bordered)
            .tint(palette.accent.color)
        }
    }

    private func answer(_ response: CalendarResponse) {
        guard calendar.canWrite else {
            isAskingToAllowChanges = true
            return
        }
        if event.isRepeating {
            pendingResponse = response
        } else {
            send(response, to: event.id)
        }
    }

    private func send(_ response: CalendarResponse, to id: String) {
        Task {
            if await calendar.respond(id: id, with: response) {
                dismiss()
            }
        }
    }

    private func edit() {
        guard calendar.canWrite else {
            isAskingToAllowChanges = true
            return
        }
        formRequest = CalendarFormRequest(
            draft: MobileCalendarDraft.editing(event, calendar: Calendar.current)
        )
    }

    private func delete(_ id: String) {
        Task {
            if await calendar.delete(id: id) {
                dismiss()
            }
        }
    }

    private func row<Content: View>(
        _ label: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: MinusEmailSpacing.xxs) {
            Text(label)
                .minusEmailType(MinusEmailTypography.caption)
                .foregroundColor(palette.textTertiary.color)
            content()
                .minusEmailType(MinusEmailTypography.body)
                .foregroundColor(palette.textPrimary.color)
        }
    }
}
