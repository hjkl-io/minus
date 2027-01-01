import MinusEmailDesign
import SwiftUI

/// Said before Google's sign-in opens: until Google has reviewed Minus, its
/// page warns that the app is not verified, and how to go on is two taps
/// that the page does not make plain.
struct UnverifiedNotice: View {
    @Environment(\.minusEmailPalette) private var palette

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: MinusEmailSpacing.sm) {
            Image(systemName: "exclamationmark.triangle")
                .foregroundColor(palette.textSecondary.color)
                .accessibilityHidden(true)
            Text(
                "Google has not reviewed Minus yet, so its sign-in page will say “Google hasn’t verified this app”. "
                    + "To go on, tap Advanced, then the link that begins “Go to Minus”."
            )
            .minusEmailType(MinusEmailTypography.footnote)
            .foregroundColor(palette.textSecondary.color)
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}
