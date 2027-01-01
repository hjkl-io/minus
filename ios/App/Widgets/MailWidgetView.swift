import SwiftUI
import WidgetKit

/// The mail widget: a count when small, the newest threads when larger.
struct MailWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let snapshot: WidgetSnapshot
    let palette: MinusEmailPalette
    let now: Date

    var body: some View {
        switch family {
        case .systemSmall:
            VStack(alignment: .leading, spacing: MinusEmailSpacing.xxs) {
                WidgetHeading(title: "Inbox", palette: palette)
                MailCount(snapshot: snapshot, palette: palette)
                Spacer(minLength: 0)
                MailLatest(snapshot: snapshot, palette: palette)
            }
        case .systemMedium:
            MailList(snapshot: snapshot, palette: palette, rows: 3)
        default:
            VStack(alignment: .leading, spacing: MinusEmailSpacing.sm) {
                MailList(snapshot: snapshot, palette: palette, rows: 6)
                Spacer(minLength: 0)
                HStack(spacing: MinusEmailSpacing.sm) {
                    WidgetPill(
                        title: "Search", systemImage: "magnifyingglass", filled: false,
                        link: WidgetLink.search, palette: palette
                    )
                    WidgetPill(
                        title: "New message", systemImage: "square.and.pencil", filled: true,
                        link: WidgetLink.compose, palette: palette
                    )
                }
            }
        }
    }
}

/// How much is unread, large; or that nothing is.
struct MailCount: View {
    let snapshot: WidgetSnapshot
    let palette: MinusEmailPalette

    var body: some View {
        if snapshot.unread > 0 {
            Text("\(snapshot.unread)")
                .font(WidgetType.font(MinusEmailTypography.display))
                .minimumScaleFactor(0.6)
                .lineLimit(1)
            Text("unread")
                .font(WidgetType.font(MinusEmailTypography.footnote))
                .foregroundStyle(palette.textSecondary.color)
        } else {
            Image(systemName: "checkmark")
                .font(WidgetType.font(MinusEmailTypography.title))
                .foregroundStyle(palette.textTertiary.color)
                .padding(.top, MinusEmailSpacing.xs)
            Text(snapshot.mail.isEmpty ? "Inbox zero" : "All read")
                .font(WidgetType.font(MinusEmailTypography.callout, weight: .semibold))
        }
    }
}

/// Who wrote last.
struct MailLatest: View {
    let snapshot: WidgetSnapshot
    let palette: MinusEmailPalette

    var body: some View {
        if let newest = snapshot.mail.first {
            Text("Latest: \(newest.sender)")
                .font(WidgetType.font(MinusEmailTypography.keyboardHint, weight: .regular))
                .foregroundStyle(palette.textTertiary.color)
                .lineLimit(1)
        }
    }
}

/// The inbox's newest threads under its name.
struct MailList: View {
    let snapshot: WidgetSnapshot
    let palette: MinusEmailPalette
    let rows: Int

    var body: some View {
        VStack(alignment: .leading, spacing: MinusEmailSpacing.xs) {
            WidgetHeading(
                title: "Inbox",
                trailing: snapshot.unread > 0 ? "\(snapshot.unread) unread" : "All read",
                palette: palette
            )
            if snapshot.mail.isEmpty {
                WidgetQuiet(text: "Inbox zero", palette: palette)
            }
            ForEach(snapshot.mail.prefix(rows)) { mail in
                MailRow(mail: mail, palette: palette)
            }
        }
    }
}

struct MailRow: View {
    let mail: WidgetSnapshot.Mail
    let palette: MinusEmailPalette

    var body: some View {
        HStack(spacing: MinusEmailSpacing.sm) {
            Circle()
                .fill(mail.unread ? palette.accent.color : Color.clear)
                .frame(width: MinusEmailSpacing.sm, height: MinusEmailSpacing.sm)
            VStack(alignment: .leading, spacing: 0) {
                Text(mail.sender)
                    .font(WidgetType.font(MinusEmailTypography.footnote, weight: mail.unread ? .semibold : .regular))
                Text(mail.subject.isEmpty ? "(No subject)" : mail.subject)
                    .font(WidgetType.font(MinusEmailTypography.keyboardHint, weight: .regular))
                    .foregroundStyle(palette.textSecondary.color)
            }
            Spacer(minLength: 0)
            Text(WidgetWords.when(mail.date))
                .font(WidgetType.font(MinusEmailTypography.caption))
                .foregroundStyle(palette.textTertiary.color)
                .layoutPriority(1)
        }
        .lineLimit(1)
    }
}
