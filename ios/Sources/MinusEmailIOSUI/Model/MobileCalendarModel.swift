import MinusEmailCore
import MinusEmailIOS
import Foundation

/// The calendar tab's state. Events come from the server, which reads them
/// from Google on request; the last answer is kept on the phone so the tab
/// opens with something to show and then refreshes.
@MainActor
public final class MobileCalendarModel: ObservableObject {
    public enum Access: Equatable {
        /// Not asked yet.
        case unknown
        case granted
        /// The account has not let Minus see its calendar.
        case missing
    }

    @Published public var mode: MobileCalendarMode = .day
    /// The day everything is shown around: the day itself, the middle of the
    /// week, the selected day of the month.
    @Published public private(set) var focus: Date
    @Published public private(set) var events: [MobileCalendarEvent] = []
    @Published public private(set) var access: Access = .unknown
    @Published public private(set) var isLoading = false
    /// Why the last refresh failed. What was fetched before stays on screen.
    @Published public private(set) var failure: String?
    @Published public var selectedEvent: MobileCalendarEvent?
    /// The account has let Minus change its calendar, not only read it.
    @Published public private(set) var canWrite = false
    /// The calendars on show; those that can be written to take new events.
    @Published public private(set) var calendars: [EventCalendar] = []
    /// A change is on its way to the server.
    @Published public private(set) var isSaving = false
    /// Why the last change did not happen.
    @Published public var actionError: String?

    private static let snapshotKey = "calendarSnapshot"
    /// Opening the tab again within this long does not ask the server again.
    private static let freshFor: TimeInterval = 60

    /// Told what was read each time the calendar is fetched, not when it is
    /// only shown as the phone kept it.
    public var onFetched: (([MobileCalendarEvent]) -> Void)?

    private let store: LocalStore
    private let makeSource: () -> MobileCalendarSource?
    private var window: DateInterval?
    private var refreshedAt: Date?
    private var didRestore = false
    private var loading: Task<Void, Never>?

    public init(store: LocalStore, makeSource: @escaping () -> MobileCalendarSource?) {
        self.store = store
        self.makeSource = makeSource
        self.focus = Calendar.current.startOfDay(for: Date())
    }

    private var calendar: Calendar { Calendar.current }

    /// True when there is a signed-in account to ask.
    public var isAvailable: Bool {
        makeSource() != nil
    }

    public var isFocusToday: Bool {
        calendar.isDateInToday(focus)
    }

    // MARK: - Showing

    /// The tab came on screen: show what the phone has, then ask again when
    /// that is missing, stale, or for another stretch of time.
    public func appear() async {
        await restore()
        let fresh = refreshedAt.map { Date().timeIntervalSince($0) < Self.freshFor } ?? false
        if !fresh || !isCovered {
            await refresh()
        }
    }

    public func goToToday() {
        show(day: Date())
    }

    public func move(by steps: Int) {
        show(day: MobileCalendar.moved(focus, by: steps, mode: mode, calendar: calendar))
    }

    /// Makes a day the focus, and fetches when it is outside what is held.
    public func show(day: Date) {
        focus = calendar.startOfDay(for: day)
        guard !isCovered else { return }
        Task { await refresh() }
    }

    /// Opens a day on its own, from a week column or a month cell.
    public func open(day: Date) {
        mode = .day
        show(day: day)
    }

    // MARK: - Fetching

    /// Asks the server for the stretch of time around the focus. A second
    /// call while one is running waits for it rather than asking twice,
    /// unless the focus has since moved somewhere it does not cover.
    public func refresh() async {
        if let loading {
            await loading.value
            if isCovered { return }
        }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.fetch()
        }
        loading = task
        await task.value
        loading = nil
    }

    /// Asks again unless it was asked within this long.
    public func refresh(ifOlderThan age: TimeInterval) async {
        if let refreshedAt, Date().timeIntervalSince(refreshedAt) < age {
            return
        }
        await refresh()
    }

    private func fetch() async {
        guard let source = makeSource(),
              let wanted = MobileCalendar.window(around: focus, calendar: calendar)
        else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let response = try await source.calendarEvents(from: wanted.start, to: wanted.end)
            apply(response, window: wanted)
            refreshedAt = Date()
            failure = nil
            onFetched?(events)
            let snapshot = MobileCalendarSnapshot(start: wanted.start, end: wanted.end, response: response)
            if let data = try? JSONEncoder().encode(snapshot) {
                try? await store.setString(String(decoding: data, as: UTF8.self), forKey: Self.snapshotKey)
            }
        } catch {
            failure = events.isEmpty
                ? "The calendar could not be loaded. Check the connection and try again."
                : "Could not refresh. Showing the calendar as it was."
        }
    }

    /// The events from the start of today for `days` days, read afresh
    /// and shown nowhere here: they are for the widgets. Nil when the
    /// calendar cannot be read, or the account has not let Minus see it.
    public func upcoming(days: Int) async -> [MobileCalendarEvent]? {
        let start = calendar.startOfDay(for: Date())
        guard let source = makeSource(),
              let end = calendar.date(byAdding: .day, value: days, to: start),
              let response = try? await source.calendarEvents(from: start, to: end),
              response.hasAccess
        else { return nil }
        return MobileCalendar.events(from: response, calendar: calendar).filter { !$0.declined }
    }

    /// What the phone kept from last time, once per launch.
    private func restore() async {
        guard !didRestore else { return }
        didRestore = true
        guard events.isEmpty,
              let text = try? await store.string(forKey: Self.snapshotKey),
              let data = text.data(using: .utf8),
              let snapshot = try? JSONDecoder().decode(MobileCalendarSnapshot.self, from: data)
        else { return }
        apply(snapshot.response, window: snapshot.window)
    }

    private func apply(_ response: CalendarEvents, window: DateInterval) {
        access = response.hasAccess ? .granted : .missing
        canWrite = response.canWrite
        calendars = response.calendars
        events = MobileCalendar.events(from: response, calendar: calendar)
        self.window = window
    }

    // MARK: - Changing

    /// The calendars a new event can go on, the account's own first.
    public var writableCalendars: [EventCalendar] {
        calendars.filter(\.canEdit)
    }

    /// A new event on the day in focus, for the form to fill in. Nil when
    /// there is no calendar it could go on.
    public func newDraft() -> MobileCalendarDraft? {
        guard let target = writableCalendars.first(where: \.primary) ?? writableCalendars.first else {
            return nil
        }
        return MobileCalendarDraft.new(on: focus, now: Date(), calendarID: target.id, calendar: calendar)
    }

    /// A new event where the timeline was tapped: on that day, starting at
    /// the half hour the tap fell in.
    public func newDraft(on day: Date, tappedMinute: Double) -> MobileCalendarDraft? {
        guard let target = writableCalendars.first(where: \.primary) ?? writableCalendars.first else {
            return nil
        }
        return MobileCalendarDraft.new(
            on: day,
            tappedMinute: tappedMinute,
            calendarID: target.id,
            calendar: calendar
        )
    }

    /// A new event over the stretch of a day that was dragged across.
    public func newDraft(on day: Date, draggedFrom first: Double, to second: Double) -> MobileCalendarDraft? {
        guard let target = writableCalendars.first(where: \.primary) ?? writableCalendars.first else {
            return nil
        }
        return MobileCalendarDraft.new(
            on: day,
            draggedFrom: first,
            to: second,
            calendarID: target.id,
            calendar: calendar
        )
    }

    /// Creates the event, or changes the one the draft is of. True when
    /// Google took it; the calendar is fetched again then.
    public func save(_ draft: MobileCalendarDraft) async -> Bool {
        let input = draft.input(calendar: calendar)
        return await change { source in
            if let id = draft.editingID {
                _ = try await source.updateCalendarEvent(id: id, input: input)
            } else {
                _ = try await source.createCalendarEvent(input)
            }
        }
    }

    /// Deletes an event; with a series' id, every occurrence of it.
    public func delete(id: String) async -> Bool {
        await change { source in
            try await source.deleteCalendarEvent(id: id)
        }
    }

    /// Answers an invitation; with a series' id, for every occurrence.
    public func respond(id: String, with response: CalendarResponse) async -> Bool {
        await change { source in
            _ = try await source.respondToCalendarEvent(id: id, response: response)
        }
    }

    private func change(_ action: (MobileCalendarSource) async throws -> Void) async -> Bool {
        guard let source = makeSource(), !isSaving else { return false }
        isSaving = true
        actionError = nil
        defer { isSaving = false }
        do {
            try await action(source)
        } catch let error as GraphQLClientError {
            if case .graphQL(let messages) = error, let first = messages.first {
                // The server's own words: it says what Google refused.
                actionError = first
            } else {
                actionError = "The calendar could not be changed. Check the connection and try again."
            }
            return false
        } catch let error as GoogleCalendarError {
            // Asked of Google by the phone itself: the same words, made here.
            actionError = error.message
            return false
        } catch {
            actionError = "The calendar could not be changed. Check the connection and try again."
            return false
        }
        await refetch()
        return true
    }

    /// After a change, what was fetched before it no longer counts: wait
    /// out any fetch already running, then fetch again.
    private func refetch() async {
        if let loading {
            await loading.value
        }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.fetch()
        }
        loading = task
        await task.value
        loading = nil
    }

    private var isCovered: Bool {
        guard let window else { return false }
        return MobileCalendar.covers(window, focus: focus, calendar: calendar)
    }

    /// Signed out, or another account: nothing of the old calendar remains.
    public func reset() {
        loading?.cancel()
        loading = nil
        events = []
        calendars = []
        canWrite = false
        isSaving = false
        actionError = nil
        access = .unknown
        failure = nil
        selectedEvent = nil
        window = nil
        refreshedAt = nil
        didRestore = false
        mode = .day
        focus = calendar.startOfDay(for: Date())
    }
}
