import MinusEmailDesign
import SwiftUI

/// One line of what a place for mail means, with the symbol beside it.
struct HomePoint: Identifiable {
    let symbol: String
    let text: String

    var id: String { text }

    init(_ symbol: String, _ text: String) {
        self.symbol = symbol
        self.text = text
    }
}

/// One place an account's mail can be kept, as a card to choose: its
/// name, and once chosen what it means, point by point. None is chosen
/// until a person taps one, so nobody signs in without having picked.
struct HomeCard<Extra: View>: View {
    @Environment(\.minusEmailPalette) private var palette
    let title: String
    let points: [HomePoint]
    let isChosen: Bool
    let choose: () -> Void
    /// What the chosen card asks for besides: a server's address.
    @ViewBuilder var extra: () -> Extra

    var body: some View {
        VStack(alignment: .leading, spacing: MinusEmailSpacing.md) {
            Button(action: choose) {
                HStack(alignment: .firstTextBaseline, spacing: MinusEmailSpacing.md) {
                    Image(systemName: isChosen ? "largecircle.fill.circle" : "circle")
                        .symbolSize(MinusEmailIconSize.medium)
                        .foregroundColor(isChosen ? palette.accent.color : palette.textTertiary.color)
                        .accessibilityHidden(true)
                    Text(title)
                        .minusEmailType(MinusEmailTypography.body)
                        .fontWeight(.semibold)
                        .foregroundColor(palette.textPrimary.color)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isChosen ? .isSelected : [])

            if isChosen {
                details
                extra()
            }
        }
        .padding(MinusEmailSpacing.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: MinusEmailRadius.xlarge, style: .continuous)
                .fill(palette.surface.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MinusEmailRadius.xlarge, style: .continuous)
                .stroke(
                    isChosen ? palette.accent.color : Color.clear,
                    lineWidth: MinusEmailLine.focus
                )
        )
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: MinusEmailSpacing.sm) {
            ForEach(points) { point in
                HStack(alignment: .firstTextBaseline, spacing: MinusEmailSpacing.md) {
                    Image(systemName: point.symbol)
                        .symbolSize(MinusEmailIconSize.small, weight: .medium)
                        .foregroundColor(palette.accent.color)
                        .frame(width: MinusEmailSpacing.xl)
                        .accessibilityHidden(true)
                    Text(point.text)
                        .minusEmailType(MinusEmailTypography.callout)
                        .foregroundColor(palette.textSecondary.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
