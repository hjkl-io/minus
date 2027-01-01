import Foundation

/// The quick choices offered when a thread is snoozed.
public enum SnoozePreset: CaseIterable, Equatable, Sendable {
    case inThreeHours
    case tomorrowMorning
    case nextWeek

    /// The hour a "morning" preset brings the thread back.
    public static let morningHour = 8

    public var label: String {
        switch self {
        case .inThreeHours: return "In 3 hours"
        case .tomorrowMorning: return "Tomorrow morning"
        case .nextWeek: return "Next week"
        }
    }

    /// Always later than `now`. Next week starts on its Monday morning, and
    /// chosen on a Monday it means the Monday after.
    public func date(from now: Date, calendar: Calendar = .current) -> Date {
        switch self {
        case .inThreeHours:
            return now.addingTimeInterval(3 * 60 * 60)
        case .tomorrowMorning:
            let tomorrow = calendar.date(
                byAdding: .day,
                value: 1,
                to: calendar.startOfDay(for: now)
            ) ?? now.addingTimeInterval(24 * 60 * 60)
            return calendar.date(
                bySettingHour: Self.morningHour,
                minute: 0,
                second: 0,
                of: tomorrow
            ) ?? tomorrow
        case .nextWeek:
            return nextMorning(weekday: 2, after: now, calendar: calendar)
        }
    }

    private func nextMorning(weekday: Int, after now: Date, calendar: Calendar) -> Date {
        // From the end of today, so the preset never lands later the same day.
        let endOfToday = calendar.date(
            byAdding: .day,
            value: 1,
            to: calendar.startOfDay(for: now)
        ) ?? now
        let components = DateComponents(hour: Self.morningHour, minute: 0, second: 0, weekday: weekday)
        return calendar.nextDate(
            after: endOfToday.addingTimeInterval(-1),
            matching: components,
            matchingPolicy: .nextTime
        ) ?? now.addingTimeInterval(7 * 24 * 60 * 60)
    }
}
