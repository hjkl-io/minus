import AuthenticationServices
import MinusEmailCore
import MinusEmailDesign
import MinusEmailIOS
import SwiftUI

/// Days side by side on one timeline of hours: a single day, or the seven
/// days of a week with the focus in the middle. Events that fill a day sit
/// in a short row above; timed events are blocks at their hours, and those
/// that overlap share their day's width.
struct CalendarTimelineView: View {
    @Environment(\.minusEmailPalette) private var palette
    @Environment(\.displayScale) private var displayScale
    let days: [Date]
    let events: [MobileCalendarEvent]
    let onSelect: (MobileCalendarEvent) -> Void
    /// Tapping a day's heading, in a week. Nil for a single day.
    var onOpenDay: ((Date) -> Void)?
    /// A finger held on an empty part of the timeline: the day, and how
    /// many minutes into it the finger was.
    var onCreate: ((Date, Double) -> Void)?
    /// The pointer dragged down or up an empty part of a day:
    /// the day, and the minutes of it the drag began and ended at.
    var onCreateSpan: ((Date, Double, Double) -> Void)?
    /// The time picked for an event being made, marked on the timeline.
    var pending: DateInterval?

    /// The stretch being dragged across with a pointer, until the button is
    /// let go.
    @State private var dragged: DraggedSpan?

    private struct DraggedSpan: Equatable {
        var day: Date
        var from: Double
        var to: Double

        var interval: DateInterval {
            let made = MobileCalendarDraft.new(
                on: day, draggedFrom: from, to: to, calendarID: "", calendar: Calendar.current
            )
            return DateInterval(start: made.start, end: made.end)
        }
    }

    /// The mouse press being timed for a hold, on the Mac, and its timer.
    @State private var holdPress: CGPoint?
    @State private var holdTimer: Task<Void, Never>?

    private let hourHeight: CGFloat = 52
    /// Between two events that touch, so each keeps its own edge.
    private static let gap = MinusEmailSpacing.hairline
    /// The least an event is drawn, however short it is: a line of its title.
    private static let shortest = MinusEmailSpacing.lg
    /// All-day events listed in a week column before "+N" stands in.
    private let weekBannerLimit = 2

    private var isWeek: Bool { days.count > 1 }
    private var gutter: CGFloat { isWeek ? 40 : 52 }
    /// A single day keeps a margin on the right; a week uses every point.
    private var trailing: CGFloat { isWeek ? 0 : MinusEmailSpacing.sm }

    var body: some View {
        let calendar = Calendar.current
        let banners = days.map { MobileCalendar.banners(on: $0, from: events, calendar: calendar) }
        let blocks = days.map { MobileCalendar.blocks(on: $0, from: events, calendar: calendar) }

        VStack(spacing: 0) {
            if isWeek {
                dayHeadings(calendar: calendar)
            }
            if banners.contains(where: { !$0.isEmpty }) {
                bannerRow(banners)
                    .padding(.vertical, MinusEmailSpacing.xs)
            }
            Divider()

            ScrollViewReader { proxy in
                ScrollView {
                    ZStack(alignment: .topLeading) {
                        VStack(spacing: 0) {
                            ForEach(0..<24, id: \.self) { hour in
                                hourRow(hour, calendar: calendar)
                                    .frame(height: hourHeight, alignment: .top)
                                    .id(hour)
                            }
                        }

                        GeometryReader { geometry in
                            let dayWidth = max(0, geometry.size.width - gutter - trailing) / CGFloat(max(days.count, 1))
                            #if canImport(UIKit)
                            if let onCreate {
                                touchStarter(onCreate, dayWidth: dayWidth, blocks: blocks, size: geometry.size)
                            }
                            #else
                            if let onCreate {
                                // Two clicks on an empty time start an event
                                // there, and so does a press held still. A
                                // drag down or up a day marks out the time
                                // of one. Under the events, which keep
                                // their own clicks.
                                let create: (CGPoint) -> Void = { point in
                                    guard let slot = slot(at: point, dayWidth: dayWidth, blocks: blocks) else {
                                        return
                                    }
                                    onCreate(days[slot.day], slot.minute)
                                }
                                Color.clear
                                    .frame(width: geometry.size.width, height: hourHeight * 24)
                                    .contentShape(Rectangle())
                                    .gesture(
                                        SpatialTapGesture(count: 2).onEnded { tap in
                                            holdTimer?.cancel()
                                            create(tap.location)
                                        }
                                    )
                                    .simultaneousGesture(
                                        DragGesture(minimumDistance: 0)
                                            .onChanged { value in
                                                if holdPress != value.startLocation {
                                                    // A press not seen before.
                                                    let point = value.startLocation
                                                    holdPress = point
                                                    holdTimer?.cancel()
                                                    holdTimer = Task { @MainActor in
                                                        try? await Task.sleep(nanoseconds: 450_000_000)
                                                        guard !Task.isCancelled else { return }
                                                        create(point)
                                                    }
                                                }
                                                // Held still, or it is not a hold.
                                                let moved = value.translation
                                                if abs(moved.width) > 6 || abs(moved.height) > 6 {
                                                    holdTimer?.cancel()
                                                }
                                                if onCreateSpan != nil, pending == nil,
                                                   dragged != nil || abs(moved.height) > 8,
                                                   let from = slot(at: value.startLocation, dayWidth: dayWidth, blocks: blocks) {
                                                    let y = min(max(value.location.y, 0), hourHeight * 24)
                                                    dragged = DraggedSpan(
                                                        day: days[from.day],
                                                        from: from.minute,
                                                        to: Double(y / hourHeight) * 60
                                                    )
                                                }
                                            }
                                            .onEnded { _ in
                                                holdTimer?.cancel()
                                                holdPress = nil
                                                if let span = dragged {
                                                    dragged = nil
                                                    onCreateSpan?(span.day, span.from, span.to)
                                                }
                                            }
                                    )
                                    .accessibilityHidden(true)
                            }
                            #endif
                            ForEach(Array(days.enumerated()), id: \.element) { index, day in
                                let left = gutter + CGFloat(index) * dayWidth
                                if isWeek, index > 0 {
                                    Rectangle()
                                        .fill(palette.separator.color)
                                        .frame(width: MinusEmailLine.hairline, height: hourHeight * 24)
                                        .offset(x: left)
                                        .accessibilityHidden(true)
                                }
                                ForEach(blocks[index]) { block in
                                    let width = dayWidth / CGFloat(max(block.columns, 1))
                                    Button {
                                        onSelect(block.event)
                                    } label: {
                                        CalendarEventLabel(
                                            event: block.event,
                                            showsTime: !isWeek,
                                            fills: true,
                                            compact: isWeek
                                        )
                                        .frame(
                                            width: max(width - Self.gap, 0),
                                            height: max(height(of: block) - Self.gap, Self.shortest),
                                            alignment: .topLeading
                                        )
                                    }
                                    .buttonStyle(.plain)
                                    .offset(
                                        x: left + CGFloat(block.column) * width,
                                        y: CGFloat(block.startMinute) / 60 * hourHeight
                                    )
                                }
                                if let pending = pending ?? dragged?.interval,
                                   calendar.isDate(pending.start, inSameDayAs: day) {
                                    // On whole pixels: an edge that
                                    // falls between two is drawn over
                                    // both, and looks thicker than the
                                    // edge across from it.
                                    let x = whole(left)
                                    pendingBlock(pending, calendar: calendar)
                                        .frame(
                                            width: max(whole(left + dayWidth - Self.gap) - x, 0),
                                            alignment: .topLeading
                                        )
                                        .offset(x: x, y: whole(offset(of: pending.start, calendar: calendar)))
                                        .allowsHitTesting(false)
                                        .accessibilityHidden(true)
                                }
                                if calendar.isDateInToday(day) {
                                    TimelineView(.everyMinute) { context in
                                        Rectangle()
                                            .fill(palette.danger.color)
                                            .frame(width: dayWidth, height: MinusEmailLine.focus)
                                            .offset(x: left, y: offset(of: context.date, calendar: calendar))
                                            .accessibilityHidden(true)
                                    }
                                }
                            }
                        }
                    }
                    .frame(height: hourHeight * 24)
                    .padding(.vertical, MinusEmailSpacing.sm)
                    .pullAnchor()
                }
                .onChange(of: days.first, initial: true) { _, _ in
                    proxy.scrollTo(firstHour(blocks.flatMap { $0 }, calendar: calendar), anchor: .top)
                }
            }
        }
    }

    /// A week's days across the top, each a way into that day.
    private func dayHeadings(calendar: Calendar) -> some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: gutter, height: MinusEmailLine.thin)
            ForEach(days, id: \.self) { day in
                let today = calendar.isDateInToday(day)
                Button {
                    onOpenDay?(day)
                } label: {
                    VStack(spacing: MinusEmailSpacing.hairline) {
                        Text(CalendarFormat.weekday(day))
                            .font(MinusEmailTypography.caption.font)
                            .foregroundColor(palette.textTertiary.color)
                        Text(CalendarFormat.dayNumber(day))
                            .font(MinusEmailTypography.callout.font(weight: today ? .bold : .regular))
                            .foregroundColor(today ? palette.onAccent.color : palette.textPrimary.color)
                            .frame(width: MinusEmailMark.day, height: MinusEmailMark.day)
                            .background(Circle().fill(today ? palette.accent.color : Color.clear))
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(CalendarFormat.dayTitle(day))
                .accessibilityHint("Opens the day")
            }
        }
        .padding(.vertical, MinusEmailSpacing.xxs)
    }

    /// The events that fill a day: one short line each. In a week each day
    /// shows its first few and counts the rest.
    @ViewBuilder
    private func bannerRow(_ banners: [[MobileCalendarEvent]]) -> some View {
        if isWeek {
            HStack(alignment: .top, spacing: 0) {
                Color.clear.frame(width: gutter, height: MinusEmailLine.thin)
                ForEach(Array(days.enumerated()), id: \.element) { index, _ in
                    VStack(spacing: MinusEmailSpacing.hairline) {
                        ForEach(banners[index].prefix(weekBannerLimit)) { event in
                            Button {
                                onSelect(event)
                            } label: {
                                CalendarEventLabel(event: event, showsTime: false, compact: true)
                            }
                            .buttonStyle(.plain)
                        }
                        if banners[index].count > weekBannerLimit {
                            Text("+\(banners[index].count - weekBannerLimit)")
                                .font(MinusEmailTypography.caption.font)
                                .foregroundColor(palette.textSecondary.color)
                        }
                    }
                    .padding(.horizontal, MinusEmailSpacing.hairline)
                    .frame(maxWidth: .infinity, alignment: .top)
                }
            }
        } else {
            VStack(spacing: MinusEmailSpacing.xxs) {
                ForEach(banners.first ?? []) { event in
                    Button {
                        onSelect(event)
                    } label: {
                        CalendarEventLabel(event: event, showsTime: false)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, MinusEmailSpacing.lg)
        }
    }

    private func hourRow(_ hour: Int, calendar: Calendar) -> some View {
        HStack(alignment: .top, spacing: 0) {
            Text(CalendarFormat.hour(hour, on: days.first ?? Date(), calendar: calendar))
                .font(MinusEmailTypography.caption.font(weight: .regular))
                .foregroundColor(palette.textTertiary.color)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(width: gutter - MinusEmailSpacing.xs, alignment: .trailing)
                .padding(.trailing, MinusEmailSpacing.xs)
                .offset(y: -MinusEmailSpacing.xs)
            Rectangle()
                .fill(palette.separator.color)
                .frame(height: MinusEmailLine.hairline)
        }
    }

    private func height(of block: MobileCalendarBlock) -> CGFloat {
        CGFloat(block.endMinute - block.startMinute) / 60 * hourHeight
    }

    /// The day and the minute of it at a point of the timeline, or nil for
    /// the column of hours, the margins, and anywhere an event is drawn.
    #if canImport(UIKit)
    /// A finger held on an empty time starts an event there, and a pointer
    /// dragged down or up a day marks out the time of one, as on the Mac.
    /// A tap does nothing here, and a hold on an event is left to the event.
    private func touchStarter(
        _ onCreate: @escaping (Date, Double) -> Void,
        dayWidth: CGFloat,
        blocks: [[MobileCalendarBlock]],
        size: CGSize
    ) -> some View {
        TimelineHold(
            accepts: { point in
                slot(at: point, dayWidth: dayWidth, blocks: blocks) != nil
            },
            onHold: { point in
                guard let slot = slot(at: point, dayWidth: dayWidth, blocks: blocks) else { return }
                Haptics.firm()
                onCreate(days[slot.day], slot.minute)
            },
            onDrag: { start, now in
                guard onCreateSpan != nil, pending == nil,
                      let from = slot(at: start, dayWidth: dayWidth, blocks: blocks)
                else { return }
                let y = min(max(now.y, 0), hourHeight * 24)
                dragged = DraggedSpan(day: days[from.day], from: from.minute, to: Double(y / hourHeight) * 60)
            },
            onDragEnd: {
                guard let span = dragged else { return }
                dragged = nil
                onCreateSpan?(span.day, span.from, span.to)
            }
        )
        .frame(width: size.width, height: hourHeight * 24)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
    #endif

    private func slot(
        at point: CGPoint,
        dayWidth: CGFloat,
        blocks: [[MobileCalendarBlock]]
    ) -> (day: Int, minute: Double)? {
        guard dayWidth > 0, point.x >= gutter, point.y >= 0, point.y <= hourHeight * 24 else {
            return nil
        }
        let index = Int((point.x - gutter) / dayWidth)
        guard days.indices.contains(index), blocks.indices.contains(index) else { return nil }
        let left = gutter + CGFloat(index) * dayWidth
        for block in blocks[index] {
            let width = dayWidth / CGFloat(max(block.columns, 1))
            let x = left + CGFloat(block.column) * width
            let y = CGFloat(block.startMinute) / 60 * hourHeight
            // As tall as it is drawn: a short event still shows 16 points.
            let drawn = max(height(of: block), 16)
            if point.x >= x, point.x < x + width, point.y >= y, point.y < y + drawn {
                return nil
            }
        }
        return (index, Double(point.y / hourHeight) * 60)
    }

    /// The time picked for a new event: an outlined block where the event
    /// will be, with the time it starts.
    private func pendingBlock(_ slot: DateInterval, calendar: Calendar) -> some View {
        let height = whole(max(CGFloat(slot.duration / 3600) * hourHeight - Self.gap, Self.shortest))
        return RoundedRectangle(cornerRadius: MinusEmailRadius.medium, style: .continuous)
            .fill(palette.accent.color.opacity(MinusEmailOpacity.fill))
            .overlay(
                RoundedRectangle(cornerRadius: MinusEmailRadius.medium, style: .continuous)
                    .strokeBorder(palette.accent.color, lineWidth: MinusEmailLine.focus)
            )
            .overlay(alignment: .topLeading) {
                Text(slot.start.formatted(date: .omitted, time: .shortened))
                    .font(MinusEmailTypography.caption.font(weight: .semibold))
                    .foregroundColor(palette.accent.color)
                    .lineLimit(1)
                    .padding(.horizontal, isWeek ? MinusEmailSpacing.hairline : MinusEmailSpacing.xs)
                    .padding(.top, MinusEmailSpacing.hairline)
            }
            .frame(height: height)
            .transition(.opacity)
    }

    /// A length moved to the nearest whole pixel of this screen.
    private func whole(_ length: CGFloat) -> CGFloat {
        let scale = max(displayScale, 1)
        return (length * scale).rounded() / scale
    }

    private func offset(of date: Date, calendar: Calendar) -> CGFloat {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return CGFloat((parts.hour ?? 0) * 60 + (parts.minute ?? 0)) / 60 * hourHeight
    }

    /// Where the timeline opens: an hour before the first event, or before
    /// now when today is on screen, and never later than the working morning.
    private func firstHour(_ blocks: [MobileCalendarBlock], calendar: Calendar) -> Int {
        var hours = blocks.map { $0.startMinute / 60 }
        if days.contains(where: { calendar.isDateInToday($0) }) {
            hours.append(calendar.component(.hour, from: Date()))
        }
        let first = hours.min() ?? 8
        return max(0, min(first - 1, 8))
    }
}
