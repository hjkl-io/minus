import SwiftUI
import WidgetKit

/// The widgets of Minus: mail, the calendar, and the two together, each
/// in three sizes. They show what the app last left them and ask nobody
/// else: a widget has no sign-in of its own.
@main
struct MinusWidgets: WidgetBundle {
    var body: some Widget {
        MailWidget()
        CalendarWidget()
        MailAndCalendarWidget()
    }
}

/// What a widget shows at one moment.
struct MinusEntry: TimelineEntry {
    let date: Date
    /// Nil until the app has run once since the widget was added.
    let snapshot: WidgetSnapshot?
}

struct MinusProvider: TimelineProvider {
    func placeholder(in context: Context) -> MinusEntry {
        MinusEntry(date: Date(), snapshot: .sample(now: Date(), calendar: .current))
    }

    func getSnapshot(in context: Context, completion: @escaping (MinusEntry) -> Void) {
        let now = Date()
        // In the picker where widgets are chosen, invented mail shows what
        // the widget is for.
        let shown = context.isPreview ? WidgetSnapshot.sample(now: now, calendar: .current) : Self.kept()
        completion(MinusEntry(date: now, snapshot: shown))
    }

    /// One entry for now and one for each moment the calendar's part
    /// changes by itself. News comes from the app, which asks for the
    /// widgets to be drawn again when it has some. The system may put
    /// such a request off, so what was left is also read again after a
    /// while, unasked.
    func getTimeline(in context: Context, completion: @escaping (Timeline<MinusEntry>) -> Void) {
        let now = Date()
        let kept = Self.kept()
        let again = now.addingTimeInterval(Self.readAgainAfter)
        let later = (kept?.turningPoints(now: now, calendar: .current) ?? []).filter { $0 < again }
        let entries = ([now] + later.prefix(Self.most)).map { MinusEntry(date: $0, snapshot: kept) }
        completion(Timeline(entries: entries, policy: .after(again)))
    }

    /// Half an hour: the system allows a widget some forty to seventy
    /// redraws a day, and the app's own requests come out of the same.
    private static let readAgainAfter: TimeInterval = 1800
    private static let most = 12

    private static func kept() -> WidgetSnapshot? {
        WidgetSnapshot.decoded(WidgetKeychain.read())
    }
}

private let families: [WidgetFamily] = [.systemSmall, .systemMedium, .systemLarge]

struct MailWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "email.minus.app.widgets.mail", provider: MinusProvider()) { entry in
            WidgetFrame(entry: entry, link: WidgetLink.mail) { snapshot, palette in
                MailWidgetView(snapshot: snapshot, palette: palette, now: entry.date)
            }
        }
        .configurationDisplayName("Mail")
        .description("Unread mail and the newest of your inbox.")
        .supportedFamilies(families)
    }
}

struct CalendarWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "email.minus.app.widgets.calendar", provider: MinusProvider()) { entry in
            WidgetFrame(entry: entry, link: WidgetLink.calendar) { snapshot, palette in
                CalendarWidgetView(snapshot: snapshot, palette: palette, now: entry.date)
            }
        }
        .configurationDisplayName("Calendar")
        .description("What is left of today, and the next day with something on.")
        .supportedFamilies(families)
    }
}

struct MailAndCalendarWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "email.minus.app.widgets.both", provider: MinusProvider()) { entry in
            WidgetFrame(entry: entry, link: WidgetLink.mail) { snapshot, palette in
                BothWidgetView(snapshot: snapshot, palette: palette, now: entry.date)
            }
        }
        .configurationDisplayName("Mail and Calendar")
        .description("Your inbox beside your day.")
        .supportedFamilies(families)
    }
}

/// What every widget has around it: the page, where a tap leads, and
/// what to say while there is nothing to show.
struct WidgetFrame<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    let entry: MinusEntry
    let link: URL?
    @ViewBuilder let content: (WidgetSnapshot, MinusEmailPalette) -> Content

    var body: some View {
        let palette = scheme == .dark ? MinusEmailPalette.dark : MinusEmailPalette.light
        Group {
            if let snapshot = entry.snapshot, snapshot.signedIn {
                content(snapshot, palette)
            } else {
                Text(entry.snapshot == nil ? "Open Minus to fill this in." : "Sign in to Minus to see your mail here.")
                    .font(WidgetType.font(MinusEmailTypography.footnote))
                    .foregroundStyle(palette.textSecondary.color)
            }
        }
        .foregroundStyle(palette.textPrimary.color)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .containerBackground(palette.background.color, for: .widget)
        .widgetURL(link)
    }
}
