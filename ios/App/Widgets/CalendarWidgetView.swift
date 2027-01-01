import SwiftUI
import WidgetKit

/// The calendar widget: what is left of today, and when today has
/// nothing left, the next day that has something on.
struct CalendarWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let snapshot: WidgetSnapshot
    let palette: MinusEmailPalette
    let now: Date

    var body: some View {
        switch family {
        case .systemSmall:
            VStack(alignment: .leading, spacing: MinusEmailSpacing.hairline) {
                DateBlock(now: now, palette: palette)
                Spacer(minLength: 0)
                NextEvent(snapshot: snapshot, palette: palette, now: now)
            }
        case .systemMedium:
            HStack(alignment: .top, spacing: MinusEmailSpacing.md) {
                VStack(alignment: .leading, spacing: MinusEmailSpacing.hairline) {
                    DateBlock(now: now, palette: palette)
                    Spacer(minLength: 0)
                }
                WidgetRule(palette: palette, vertical: true)
                Agenda(snapshot: snapshot, palette: palette, now: now, rows: 3)
            }
        default:
            Agenda(snapshot: snapshot, palette: palette, now: now, rows: 7)
        }
    }
}

/// Today's name and number.
struct DateBlock: View {
    let now: Date
    let palette: MinusEmailPalette

    var body: some View {
        Text(now.formatted(.dateTime.weekday(.wide)))
            .font(WidgetType.font(MinusEmailTypography.keyboardHint, weight: .semibold))
            .foregroundStyle(palette.accent.color)
            .lineLimit(1)
        Text(now.formatted(.dateTime.day()))
            .font(WidgetType.font(MinusEmailTypography.display))
            .lineLimit(1)
    }
}

/// The one event that matters next, for the small widgets: today's next,
/// or the first of the next day with something on.
struct NextEvent: View {
    let snapshot: WidgetSnapshot
    let palette: MinusEmailPalette
    let now: Date

    var body: some View {
        let today = snapshot.today(now: now, calendar: .current)
        let coming = snapshot.comingDays(now: now, calendar: .current, count: 1).first
        if !snapshot.hasCalendar {
            WidgetQuiet(text: "Open Minus to load your calendar.", palette: palette)
        } else if let next = today.first {
            line(next.allDay ? "All day" : "Next · \(WidgetWords.time(next.start))", title: next.title)
            if today.count > 1 {
                small("\(today.count - 1) more today")
            }
        } else {
            small(snapshot.hadEarlier(now: now, calendar: .current) ? "No more events today" : "No events today")
            if let day = coming, let first = day.events.first {
                let at = first.allDay ? "" : " · \(WidgetWords.time(first.start))"
                line(WidgetWords.day(day.date) + at, title: first.title)
            }
        }
    }

    @ViewBuilder
    private func line(_ when: String, title: String) -> some View {
        small(when)
        Text(title)
            .font(WidgetType.font(MinusEmailTypography.footnote, weight: .semibold))
            .lineLimit(1)
    }

    private func small(_ text: String) -> some View {
        Text(text)
            .font(WidgetType.font(MinusEmailTypography.keyboardHint, weight: .regular))
            .foregroundStyle(palette.textSecondary.color)
            .lineLimit(1)
    }
}

/// Today, then the days after it that have something on, in as many rows
/// as the widget has room for.
struct Agenda: View {
    let snapshot: WidgetSnapshot
    let palette: MinusEmailPalette
    let now: Date
    /// How many lines of events there is room for. A day's name takes
    /// about one more.
    let rows: Int

    var body: some View {
        let today = snapshot.today(now: now, calendar: .current)
        VStack(alignment: .leading, spacing: MinusEmailSpacing.xs) {
            WidgetHeading(title: "Today", trailing: WidgetWords.dayAndMonth(now), palette: palette)
            if !snapshot.hasCalendar {
                WidgetQuiet(text: "Open Minus to load your calendar.", palette: palette)
            } else if today.isEmpty {
                WidgetQuiet(
                    text: snapshot.hadEarlier(now: now, calendar: .current) ? "No more events today" : "No events today",
                    palette: palette
                )
            }
            ForEach(today.prefix(rows)) { event in
                EventRow(event: event, palette: palette)
            }
            ForEach(later(after: min(today.count, rows) + (today.isEmpty ? 1 : 0)), id: \.date) { day in
                WidgetHeading(title: WidgetWords.day(day.date), trailing: WidgetWords.dayAndMonth(day.date), palette: palette)
                    .padding(.top, MinusEmailSpacing.xxs)
                ForEach(day.events) { event in
                    EventRow(event: event, palette: palette)
                }
            }
            Spacer(minLength: 0)
        }
    }

    /// The coming days that fit in the rows today left, each cut to what
    /// fits. A day needs a line for its name and one for an event.
    private func later(after used: Int) -> [WidgetSnapshot.Day] {
        var left = rows - used
        var fitting: [WidgetSnapshot.Day] = []
        for day in snapshot.comingDays(now: now, calendar: .current, count: 2) where left >= 2 {
            let events = Array(day.events.prefix(left - 1))
            fitting.append(WidgetSnapshot.Day(date: day.date, isToday: false, events: events))
            left -= events.count + 1
        }
        return fitting
    }
}

struct EventRow: View {
    let event: WidgetSnapshot.Event
    let palette: MinusEmailPalette

    var body: some View {
        HStack(spacing: MinusEmailSpacing.sm) {
            RoundedRectangle(cornerRadius: MinusEmailSpacing.hairline)
                .fill(Color(widgetHex: event.colorHex) ?? palette.accent.color)
                .frame(width: MinusEmailSpacing.sm, height: MinusEmailSpacing.sm)
            Text(event.allDay ? "All day" : WidgetWords.time(event.start))
                .font(WidgetType.font(MinusEmailTypography.keyboardHint, weight: .regular))
                .foregroundStyle(palette.textSecondary.color)
                .monospacedDigit()
            Text(event.title.isEmpty ? "(No title)" : event.title)
                .font(WidgetType.font(MinusEmailTypography.footnote, weight: .semibold))
            Spacer(minLength: 0)
        }
        .lineLimit(1)
    }
}
