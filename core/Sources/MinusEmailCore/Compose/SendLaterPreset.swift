import Foundation

/// The three send-later choices: +8h, tomorrow 9am, and an
/// exact time from the picker.
public enum SendLaterPreset: Equatable, Sendable {
    case plus8Hours
    case tomorrow9AM
    case exact(Date)

    public var label: String {
        switch self {
        case .plus8Hours: return "+8h"
        case .tomorrow9AM: return "Tomorrow 9:00"
        case .exact: return "Pick a time"
        }
    }

    public func date(from now: Date, calendar: Calendar = .current) -> Date {
        switch self {
        case .plus8Hours:
            return now.addingTimeInterval(8 * 60 * 60)
        case .tomorrow9AM:
            let startOfTomorrow = calendar.date(
                byAdding: .day,
                value: 1,
                to: calendar.startOfDay(for: now)
            ) ?? now.addingTimeInterval(24 * 60 * 60)
            return calendar.date(
                bySettingHour: 9,
                minute: 0,
                second: 0,
                of: startOfTomorrow
            ) ?? startOfTomorrow
        case .exact(let date):
            return date
        }
    }
}
