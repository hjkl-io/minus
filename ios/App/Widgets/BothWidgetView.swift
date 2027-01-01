import SwiftUI
import WidgetKit

/// Mail and the calendar in one widget. Larger than small, each half
/// opens its own part of the app.
struct BothWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let snapshot: WidgetSnapshot
    let palette: MinusEmailPalette
    let now: Date

    var body: some View {
        switch family {
        case .systemSmall:
            VStack(alignment: .leading, spacing: MinusEmailSpacing.hairline) {
                Label(
                    snapshot.unread > 0 ? "\(snapshot.unread) unread" : "All read",
                    systemImage: "tray"
                )
                .font(WidgetType.font(MinusEmailTypography.callout, weight: .semibold))
                .lineLimit(1)
                MailLatest(snapshot: snapshot, palette: palette)
                WidgetRule(palette: palette)
                    .padding(.vertical, MinusEmailSpacing.sm)
                NextEvent(snapshot: snapshot, palette: palette, now: now)
                Spacer(minLength: 0)
            }
        case .systemMedium:
            HStack(alignment: .top, spacing: MinusEmailSpacing.md) {
                half(WidgetLink.mail) {
                    MailList(snapshot: snapshot, palette: palette, rows: 3)
                }
                WidgetRule(palette: palette, vertical: true)
                half(WidgetLink.calendar) {
                    Agenda(snapshot: snapshot, palette: palette, now: now, rows: 3)
                }
            }
        default:
            VStack(alignment: .leading, spacing: MinusEmailSpacing.sm) {
                half(WidgetLink.mail) {
                    MailList(snapshot: snapshot, palette: palette, rows: 3)
                }
                WidgetRule(palette: palette)
                half(WidgetLink.calendar) {
                    Agenda(snapshot: snapshot, palette: palette, now: now, rows: 4)
                }
                WidgetPill(
                    title: "New message", systemImage: "square.and.pencil", filled: true,
                    link: WidgetLink.compose, palette: palette
                )
            }
        }
    }

    /// One half of the widget, leading where its part of the app is.
    @ViewBuilder
    private func half<Part: View>(_ link: URL?, @ViewBuilder _ part: () -> Part) -> some View {
        if let link {
            Link(destination: link) {
                part()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        } else {
            part()
        }
    }
}
