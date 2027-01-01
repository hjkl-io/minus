import MinusEmailDesign
import SwiftUI

/// The three places an account's mail can live, compared in a table: a
/// question on each row, a place in each column.
struct HomeComparison: View {
    @Environment(\.minusEmailPalette) private var palette
    @Environment(\.dismiss) private var dismiss
    /// What the device's own column is called: "This iPhone".
    let device: String
    /// False in a build that cannot sign in from the device.
    let showsDevice: Bool

    /// What one place answers to a question.
    private enum Answer {
        case yes
        case words(String)
        /// The answer the other places better.
        case lesser(String)

        var spoken: String {
            switch self {
            case .yes: return "Yes"
            case .words(let text), .lesser(let text): return text
            }
        }
    }

    private struct Line: Identifiable {
        let question: String
        let device: Answer
        let server: Answer
        let sync: Answer
        var id: String { question }
    }

    private let lines = [
        Line(question: "Instant alerts", device: .lesser("Can run late"), server: .yes, sync: .yes),
        Line(question: "Sends and snoozes on time", device: .lesser("When opened"), server: .yes, sync: .yes),
        Line(
            question: "Mail stored on",
            device: .words("This device"),
            server: .words("Your server"),
            sync: .words("Our server")
        ),
        Line(question: "Kept running by", device: .words("Nobody"), server: .words("You"), sync: .words("Us")),
        Line(
            question: "To start",
            device: .words("Sign in"),
            server: .words("Host, then sign in"),
            sync: .words("Sign in")
        ),
    ]

    private var columns: [String] {
        (showsDevice ? [device] : []) + ["Your server", "Minus Sync"]
    }

    private func answers(of line: Line) -> [Answer] {
        (showsDevice ? [line.device] : []) + [line.server, line.sync]
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: MinusEmailSpacing.sm) {
                    headings
                    table
                    Text("You choose per account, and you can sign out and choose again whenever you like.")
                        .minusEmailType(MinusEmailTypography.footnote)
                        .foregroundColor(palette.textTertiary.color)
                        .padding(.top, MinusEmailSpacing.sm)
                }
                .padding(MinusEmailSpacing.xl)
            }
            .minusEmailScreenBackground(palette)
            .sheetTitle("Compare") { dismiss() }
        }
        .tint(palette.accent.color)
    }

    /// The places' names, over the columns they head.
    private var headings: some View {
        HStack(alignment: .bottom, spacing: MinusEmailSpacing.xs) {
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: MinusEmailSpacing.none)
            ForEach(columns, id: \.self) { name in
                Text(name)
                    .minusEmailType(MinusEmailTypography.caption)
                    .fontWeight(.semibold)
                    .foregroundColor(palette.textPrimary.color)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal, MinusEmailSpacing.md)
        .accessibilityHidden(true)
    }

    private var table: some View {
        VStack(spacing: MinusEmailSpacing.none) {
            ForEach(Array(lines.enumerated()), id: \.element.id) { index, line in
                if index > 0 {
                    Rectangle()
                        .fill(palette.separator.color)
                        .frame(height: MinusEmailLine.hairline)
                }
                row(line)
            }
        }
        .padding(.horizontal, MinusEmailSpacing.md)
        .background(
            RoundedRectangle(cornerRadius: MinusEmailRadius.xlarge, style: .continuous)
                .fill(palette.surface.color)
        )
    }

    /// One question and what each place answers. The columns share the
    /// width equally, so the answers sit under their headings.
    private func row(_ line: Line) -> some View {
        let given = answers(of: line)
        return HStack(alignment: .center, spacing: MinusEmailSpacing.xs) {
            Text(line.question)
                .minusEmailType(MinusEmailTypography.footnote)
                .foregroundColor(palette.textPrimary.color)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            ForEach(Array(given.enumerated()), id: \.offset) { _, answer in
                cell(answer)
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(.vertical, MinusEmailSpacing.md)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken(line, given))
    }

    @ViewBuilder
    private func cell(_ answer: Answer) -> some View {
        switch answer {
        case .yes:
            Image(systemName: "checkmark")
                .symbolSize(MinusEmailIconSize.small, weight: .semibold)
                .foregroundColor(palette.textPrimary.color)
        case .words(let text):
            words(text, in: palette.textSecondary.color)
        case .lesser(let text):
            words(text, in: palette.textTertiary.color)
        }
    }

    private func words(_ text: String, in color: Color) -> some View {
        Text(text)
            .minusEmailType(MinusEmailTypography.footnote)
            .foregroundColor(color)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// The row read out whole: "Instant alerts. This iPhone: Can run late.
    /// Your server: Yes."
    private func spoken(_ line: Line, _ given: [Answer]) -> String {
        let parts = zip(columns, given).map { "\($0): \($1.spoken)." }
        return ([line.question + "."] + parts).joined(separator: " ")
    }
}
