import AuthenticationServices
import MinusEmailCore
import MinusEmailDesign
import MinusEmailIOS
import SwiftUI

/// The calendar tab: today by default, with the week around a day and its
/// month one switch away. Read only; the events are the account's Google
/// Calendar, fetched through the server.
struct CalendarScreen: View {
    @EnvironmentObject private var model: MobileAppModel

    var body: some View {
        CalendarContent(calendar: model.calendar)
    }
}

private struct CalendarContent: View {
    @EnvironmentObject private var model: MobileAppModel
    @EnvironmentObject private var accounts: MobileAccountsModel
    @ObservedObject var calendar: MobileCalendarModel
    @Environment(\.minusEmailPalette) private var palette
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession

    @State private var isGranting = false
    /// The form for a new event, when one is being written.
    @State private var formRequest: CalendarFormRequest?
    /// The time picked on the timeline for a new event, drawn there from
    /// the moment it is picked until the form for it is put away.
    @State private var pendingSlot: DateInterval?
    @State private var isAskingToAllowChanges = false
    @State private var notice: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if showsCalendar {
                    periodBar
                    if let failure = calendar.failure, !calendar.events.isEmpty {
                        QuietNote(text: failure, isError: false)
                    }
                }
                content
                    // A swipe across steps like the arrows do; up and down
                    // still scrolls the hours.
                    .contentShape(Rectangle())
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 20)
                            .onEnded { drag in
                                guard showsCalendar,
                                      let step = MobileCalendarSwipe.step(
                                          dx: Double(drag.translation.width),
                                          dy: Double(drag.translation.height)
                                      )
                                else { return }
                                self.step(by: step)
                            }
                    )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .minusEmailScreenBackground(palette)
            .navigationTitle("Calendar")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                if showsCalendar {
                    PlainToolbarItem(placement: .navigation) {
                        todayButton
                    }
                    ToolbarItem(placement: .principal) {
                        Picker("View", selection: $calendar.mode) {
                            ForEach(MobileCalendarMode.allCases, id: \.self) { mode in
                                Text(mode.rawValue).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(maxWidth: MinusEmailSwitchWidth.widest.value)
                        .accessibilityLabel("Day, week or month")
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            addEvent()
                        } label: {
                            Image(systemName: "plus").barSymbol(palette, isMain: true)
                        }
                        .accessibilityLabel("New event")
                    }
                }
            }
            // Pulling down refreshes, in any of the three views.
            .pullToRefresh {
                await calendar.refresh()
            }
            .macTopBar {
                if showsCalendar {
                    ZStack {
                        HStack {
                            todayButton
                            Spacer(minLength: 0)
                            MacBarButton(systemImage: "arrow.clockwise", label: "Refresh") {
                                Task { await calendar.refresh() }
                            }
                            MacBarButton(systemImage: "plus", label: "New event", isMain: true) {
                                addEvent()
                            }
                        }
                        modeSwitch
                    }
                }
            }
            .sheet(item: $calendar.selectedEvent) { event in
                CalendarEventDetail(event: event, calendar: calendar)
                    .macSheetSize(width: MinusEmailSheetWidth.regular, height: MinusEmailSheetHeight.regular)
                    .environment(\.minusEmailPalette, palette)
            }
            .writingSheet(item: $formRequest) { request in
                eventForm(request.draft)
                    .macSheetSize()
                    .environment(\.minusEmailPalette, palette)
            }
            .onChange(of: formRequest == nil) { _, closed in
                if closed {
                    pendingSlot = nil
                }
            }
            .calendarChangesPrompt(isPresented: $isAskingToAllowChanges)
            .alert(
                "Calendar",
                isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })
            ) {
                Button("OK") { notice = nil }
            } message: {
                Text(notice ?? "")
            }
            .task {
                await calendar.appear()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    Task { await calendar.appear() }
                }
            }
        }
    }

    /// A step to the next period or the one before, by a swipe or an
    /// arrow, felt as a light tap.
    private func step(by count: Int) {
        calendar.move(by: count)
        Haptics.light()
    }

    /// A new event once the account has allowed changes: on the day in
    /// focus, or where a finger was held on the timeline (a day, and the
    /// minute of it under the finger).
    private func addEvent(on day: Date? = nil, tappedMinute: Double = 0, draggedTo: Double? = nil) {
        guard calendar.canWrite else {
            isAskingToAllowChanges = true
            return
        }
        let made: MobileCalendarDraft?
        if let day, let draggedTo {
            made = calendar.newDraft(on: day, draggedFrom: tappedMinute, to: draggedTo)
        } else if let day {
            made = calendar.newDraft(on: day, tappedMinute: tappedMinute)
        } else {
            made = calendar.newDraft()
        }
        guard let draft = made else {
            notice = "None of the calendars on show can take a new event."
            return
        }
        guard day != nil, !draft.allDay, draft.end > draft.start else {
            formRequest = CalendarFormRequest(draft: draft)
            return
        }
        // The time is marked on the timeline first, and the form follows a
        // moment later, so it is seen which time was picked.
        guard pendingSlot == nil else { return }
        pendingSlot = DateInterval(start: draft.start, end: draft.end)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 300_000_000)
            formRequest = CalendarFormRequest(draft: draft)
        }
    }

    /// False while there is no calendar to show a period of.
    private var showsCalendar: Bool {
        calendar.isAvailable && calendar.access != .missing
    }

    @ViewBuilder
    private var content: some View {
        if !calendar.isAvailable {
            message(
                title: "No calendar here",
                text: "The sample inbox has no calendar. Sign in with Google to see yours."
            )
        } else if calendar.access == .missing {
            accessPrompt
        } else if calendar.events.isEmpty, calendar.access == .unknown {
            if let failure = calendar.failure {
                VStack(spacing: MinusEmailSpacing.lg) {
                    message(title: "Calendar", text: failure)
                    Button("Try again") {
                        Task { await calendar.refresh() }
                    }
                    .buttonStyle(.bordered)
                    .tint(palette.accent.color)
                }
            } else {
                ProgressView()
                    .tint(palette.accent.color)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            switch calendar.mode {
            case .day:
                CalendarTimelineView(
                    days: [calendar.focus],
                    events: calendar.events,
                    onSelect: { event in calendar.selectedEvent = event },
                    onCreate: { day, minute in addEvent(on: day, tappedMinute: minute) },
                    onCreateSpan: { day, from, to in addEvent(on: day, tappedMinute: from, draggedTo: to) },
                    pending: pendingSlot
                )
            case .week:
                CalendarTimelineView(
                    days: MobileCalendar.week(around: calendar.focus, calendar: Calendar.current),
                    events: calendar.events,
                    onSelect: { event in calendar.selectedEvent = event },
                    onOpenDay: { day in calendar.open(day: day) },
                    onCreate: { day, minute in addEvent(on: day, tappedMinute: minute) },
                    onCreateSpan: { day, from, to in addEvent(on: day, tappedMinute: from, draggedTo: to) },
                    pending: pendingSlot
                )
            case .month:
                CalendarMonthView(
                    focus: calendar.focus,
                    events: calendar.events,
                    onSelectDay: { day in calendar.show(day: day) },
                    onSelectEvent: { event in calendar.selectedEvent = event }
                )
            }
        }
    }

    /// The period on screen, with a step back and a step on.
    private var periodBar: some View {
        HStack(spacing: MinusEmailSpacing.sm) {
            Button {
                step(by: -1)
            } label: {
                Image(systemName: "chevron.left")
                    .frame(width: MinusEmailControlSize.medium, height: MinusEmailControlSize.medium)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Earlier")

            Text(CalendarFormat.period(calendar.mode, focus: calendar.focus))
                .minusEmailType(MinusEmailTypography.callout)
                .fontWeight(.semibold)
                .foregroundColor(palette.textPrimary.color)
                .lineLimit(1)
                .frame(maxWidth: .infinity)

            Button {
                step(by: 1)
            } label: {
                Image(systemName: "chevron.right")
                    .frame(width: MinusEmailControlSize.medium, height: MinusEmailControlSize.medium)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Later")
        }
        .buttonStyle(.plain)
        .foregroundColor(palette.textSecondary.color)
        .padding(.horizontal, MinusEmailSpacing.sm)
        .padding(.vertical, MinusEmailSpacing.xxs)
    }

    private var accessPrompt: some View {
        VStack(spacing: MinusEmailSpacing.lg) {
            message(
                title: "See your calendar here",
                text: "Minus can show your Google Calendar. Google will ask you to allow it, and your mail stays as it is."
            )
            Button {
                Task {
                    isGranting = true
                    await model.grantCalendarAccess { url in
                        try await webAuthenticationSession.authenticate(
                            using: url,
                            callbackURLScheme: model.signInCallbackScheme
                        )
                    }
                    isGranting = false
                }
            } label: {
                Text(isGranting ? "Waiting for Google…" : "Give calendar access")
            }
            .buttonStyle(.borderedProminent)
            .tint(palette.accent.color)
            .disabled(isGranting)
        }
    }

    private func message(title: String, text: String) -> some View {
        VStack(spacing: MinusEmailSpacing.sm) {
            Text(title)
                .minusEmailType(MinusEmailTypography.headline)
                .foregroundColor(palette.textPrimary.color)
            Text(text)
                .minusEmailType(MinusEmailTypography.body)
                .foregroundColor(palette.textSecondary.color)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, MinusEmailSpacing.xxxl)
        .padding(.top, MinusEmailSpacing.colossal)
        .frame(maxWidth: .infinity)
    }

    /// Day, week or month, in the app's own bar on the Mac and the iPad.
    private var modeSwitch: some View {
        GlassSwitch(
            selection: $calendar.mode,
            choices: MobileCalendarMode.allCases.map { (value: $0, title: $0.rawValue) }
        )
        .frame(maxWidth: MinusEmailSwitchWidth.widest.value)
        .accessibilityLabel("Day, week or month")
    }

    /// Back to today: words alone on every device, in the accent until
    /// today is what is shown.
    private var todayButton: some View {
        Button("Today") {
            calendar.goToToday()
        }
        .buttonStyle(.plain)
        .minusEmailType(MinusEmailTypography.callout)
        .foregroundColor(calendar.isFocusToday ? palette.textTertiary.color : palette.accent.color)
        .disabled(calendar.isFocusToday)
    }

    private func eventForm(_ draft: MobileCalendarDraft) -> CalendarEventForm {
        CalendarEventForm(
            calendar: calendar,
            draft: draft,
            accountChoices: accountChoices,
            chosenAccount: model.accountKey,
            onSavedElsewhere: { accounts.show($0) }
        )
    }

    /// The signed-in accounts whose calendars a new event could go on.
    private var accountChoices: [CalendarAccountChoice] {
        accounts.accounts.compactMap { account in
            guard let other = accounts.model(for: account.id), other.calendar.isAvailable else { return nil }
            return CalendarAccountChoice(id: account.id, title: account.title, calendar: other.calendar)
        }
    }
}
