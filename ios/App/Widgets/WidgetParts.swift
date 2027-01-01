import SwiftUI
import WidgetKit

/// The app's type styles as fonts. A widget is drawn at the system's
/// sizes on every device, so nothing is scaled for the Mac here.
enum WidgetType {
    static func font(_ style: MinusEmailTypeStyle, weight: Font.Weight? = nil) -> Font {
        let own: Font.Weight
        switch style.weight {
        case .regular: own = .regular
        case .medium: own = .medium
        case .semibold: own = .semibold
        }
        return Font.system(size: style.size, weight: weight ?? own)
    }
}

/// How dates are said in a widget.
enum WidgetWords {
    static func time(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    /// "Tomorrow", or the day's name.
    static func day(_ date: Date) -> String {
        Calendar.current.isDateInTomorrow(date) ? "Tomorrow" : date.formatted(.dateTime.weekday(.wide))
    }

    static func dayAndMonth(_ date: Date) -> String {
        date.formatted(.dateTime.day().month(.abbreviated))
    }

    /// When a thread last had mail: the time today, else the day.
    static func when(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return time(date) }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        return date.formatted(.dateTime.weekday(.abbreviated))
    }
}

/// A part's name in the accent colour, and a quiet word beside it.
struct WidgetHeading: View {
    let title: String
    var trailing = ""
    let palette: MinusEmailPalette

    var body: some View {
        HStack(spacing: MinusEmailSpacing.sm) {
            Text(title)
                .font(WidgetType.font(MinusEmailTypography.keyboardHint, weight: .semibold))
                .foregroundStyle(palette.accent.color)
            Spacer(minLength: 0)
            Text(trailing)
                .font(WidgetType.font(MinusEmailTypography.keyboardHint, weight: .regular))
                .foregroundStyle(palette.textTertiary.color)
        }
        .lineLimit(1)
    }
}

/// A line said when there is nothing to list.
struct WidgetQuiet: View {
    let text: String
    let palette: MinusEmailPalette

    var body: some View {
        Text(text)
            .font(WidgetType.font(MinusEmailTypography.footnote))
            .foregroundStyle(palette.textSecondary.color)
            .lineLimit(2)
    }
}

/// A button along the foot of a large widget. It opens the app where the
/// link says.
struct WidgetPill: View {
    let title: String
    let systemImage: String
    let filled: Bool
    let link: URL?
    let palette: MinusEmailPalette

    var body: some View {
        if let link {
            Link(destination: link) {
                Label(title, systemImage: systemImage)
                    .font(WidgetType.font(MinusEmailTypography.footnote, weight: filled ? .semibold : .regular))
                    .foregroundStyle(filled ? palette.onAccent.color : palette.textPrimary.color)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, MinusEmailSpacing.sm)
                    .background(Capsule().fill(filled ? palette.accent.color : palette.surface.color))
            }
        }
    }
}

struct WidgetRule: View {
    let palette: MinusEmailPalette
    var vertical = false

    var body: some View {
        Rectangle()
            .fill(palette.separator.color)
            .frame(width: vertical ? 1 : nil, height: vertical ? nil : 1)
    }
}

extension Color {
    /// A calendar's colour from `#rrggbb`, or nil when it is not one.
    init?(widgetHex text: String?) {
        guard let text, text.hasPrefix("#"), text.count == 7,
              let value = UInt32(text.dropFirst(), radix: 16)
        else { return nil }
        self = MinusEmailRGB(hex: value).color
    }
}
