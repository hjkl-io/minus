import AuthenticationServices
import MinusEmailCore
import MinusEmailDesign
import MinusEmailIOS
import SwiftUI

/// A month as whole weeks, a mark under each day that has events, and the
/// selected day's events listed below.
struct CalendarMonthView: View {
    @Environment(\.minusEmailPalette) private var palette
    let focus: Date
    let events: [MobileCalendarEvent]
    let onSelectDay: (Date) -> Void
    let onSelectEvent: (MobileCalendarEvent) -> Void

    var body: some View {
        let calendar = Calendar.current
        let weeks = MobileCalendar.monthGrid(containing: focus, calendar: calendar)
        let selected = MobileCalendar.events(on: focus, from: events, calendar: calendar)

        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(weeks.first ?? [], id: \.self) { day in
                    Text(CalendarFormat.weekday(day))
                        .font(MinusEmailTypography.caption.font)
                        .foregroundColor(palette.textTertiary.color)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.top, MinusEmailSpacing.xs)
            .accessibilityHidden(true)

            VStack(spacing: 0) {
                ForEach(weeks, id: \.self) { week in
                    HStack(spacing: 0) {
                        ForEach(week, id: \.self) { day in
                            dayCell(day, calendar: calendar)
                        }
                    }
                }
            }
            .padding(.vertical, MinusEmailSpacing.xs)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: MinusEmailSpacing.xs) {
                    Text(CalendarFormat.dayTitle(focus))
                        .minusEmailType(MinusEmailTypography.footnote)
                        .foregroundColor(palette.textSecondary.color)
                        .padding(.bottom, MinusEmailSpacing.xxs)
                    if selected.isEmpty {
                        Text("Nothing on this day.")
                            .minusEmailType(MinusEmailTypography.body)
                            .foregroundColor(palette.textTertiary.color)
                    }
                    ForEach(selected) { event in
                        Button {
                            onSelectEvent(event)
                        } label: {
                            CalendarEventLabel(
                                event: event,
                                showsTime: !MobileCalendar.banners(on: focus, from: [event], calendar: calendar)
                                    .contains(event)
                            )
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, MinusEmailSpacing.lg)
                .padding(.vertical, MinusEmailSpacing.md)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func dayCell(_ day: Date, calendar: Calendar) -> some View {
        let today = calendar.isDateInToday(day)
        let isSelected = calendar.isDate(day, inSameDayAs: focus)
        let inMonth = calendar.isDate(day, equalTo: focus, toGranularity: .month)
        let dayEvents = MobileCalendar.events(on: day, from: events, calendar: calendar)
        let marks = Array(dayEvents.prefix(3))

        return Button {
            onSelectDay(day)
        } label: {
            VStack(spacing: MinusEmailSpacing.xxs) {
                Text(CalendarFormat.dayNumber(day))
                    .font(MinusEmailTypography.callout.font(weight: today ? .bold : .regular))
                    .foregroundColor(
                        today
                            ? palette.onAccent.color
                            : inMonth ? palette.textPrimary.color : palette.textTertiary.color
                    )
                    .frame(width: MinusEmailMark.day, height: MinusEmailMark.day)
                    .background(Circle().fill(today ? palette.accent.color : Color.clear))
                    .overlay(
                        Circle().strokeBorder(
                            isSelected && !today ? palette.accent.color : Color.clear,
                            lineWidth: MinusEmailLine.focus
                        )
                    )
                HStack(spacing: MinusEmailSpacing.hairline) {
                    ForEach(marks) { event in
                        Circle()
                            .fill(Color(calendarHex: event.colorHex) ?? palette.accent.color)
                            .frame(width: MinusEmailMark.smallDot, height: MinusEmailMark.smallDot)
                    }
                }
                .frame(height: MinusEmailMark.smallDot)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, MinusEmailSpacing.xxs)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(CalendarFormat.dayTitle(day))
        .accessibilityValue(dayEvents.isEmpty ? "No events" : "\(dayEvents.count) events")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Shared pieces

/// An event as a coloured block: its title, and its time when asked.
struct CalendarEventLabel: View {
    @Environment(\.minusEmailPalette) private var palette
    let event: MobileCalendarEvent
    let showsTime: Bool
    /// True on a timeline, where the block is as tall as the event is long.
    /// Elsewhere the label is only as tall as its text.
    var fills = false
    /// Smaller type and tighter edges, for a week's narrow columns.
    var compact = false

    var body: some View {
        let tint = Color(calendarHex: event.colorHex) ?? palette.accent.color
        VStack(alignment: .leading, spacing: MinusEmailSpacing.hairline) {
            Text(event.title)
                .font(compact ? MinusEmailTypography.caption.font : MinusEmailTypography.footnote.font(weight: .semibold))
                .foregroundColor(palette.textPrimary.color)
                .strikethrough(event.declined)
                .lineLimit(fills ? (compact ? 4 : 2) : 1)
                .multilineTextAlignment(.leading)
            if showsTime {
                Text(CalendarFormat.timeRange(event))
                    .minusEmailType(MinusEmailTypography.caption)
                    .foregroundColor(palette.textSecondary.color)
                    .lineLimit(1)
            }
        }
        .padding(.leading, compact ? MinusEmailSpacing.xxs : MinusEmailSpacing.sm)
        .padding(.trailing, compact ? MinusEmailSpacing.hairline : MinusEmailSpacing.xs)
        .padding(.vertical, compact ? MinusEmailSpacing.hairline : MinusEmailSpacing.xxs)
        .frame(maxWidth: .infinity, maxHeight: fills ? .infinity : nil, alignment: .topLeading)
        .background(tint.opacity(event.declined ? MinusEmailOpacity.tint : MinusEmailOpacity.fill))
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(tint)
                .frame(width: compact ? MinusEmailLine.focus : MinusEmailMark.edge)
        }
        .clipShape(
            RoundedRectangle(
                cornerRadius: compact ? MinusEmailRadius.small : MinusEmailRadius.medium,
                style: .continuous
            )
        )
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
