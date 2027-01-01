import MinusEmailDesign
import SwiftUI

/// The one way to sign in today, so the screen's one main action. It says
/// under its name where the mail will be kept, and waits, faded, until a
/// place has been chosen.
struct GoogleButton: View {
    @Environment(\.minusEmailPalette) private var palette
    /// Where the mail will go: "Through Minus Sync". Nil before a choice.
    let place: String?
    let isReady: Bool
    let isBusy: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: MinusEmailSpacing.md) {
                ZStack {
                    Circle().fill(palette.onAccent.color)
                    if isBusy {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image("GoogleLogo")
                            .resizable()
                            .scaledToFit()
                            .padding(MinusEmailSpacing.xs)
                    }
                }
                .frame(width: MinusEmailControlSize.small, height: MinusEmailControlSize.small)
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: MinusEmailSpacing.none) {
                    Text(isBusy ? "Waiting for Google…" : "Continue with Google")
                        .minusEmailType(MinusEmailTypography.body)
                        .fontWeight(.semibold)
                    if let place {
                        Text(place)
                            .minusEmailType(MinusEmailTypography.footnote)
                    }
                }
                .foregroundColor(palette.onAccent.color)
            }
            .padding(.horizontal, MinusEmailSpacing.lg)
            .frame(maxWidth: .infinity)
            .frame(minHeight: MinusEmailBar.tallHeight.value)
            .background(
                RoundedRectangle(cornerRadius: MinusEmailRadius.xlarge, style: .continuous)
                    .fill(palette.accent.color)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(isReady && !isBusy ? 1 : MinusEmailOpacity.disabled)
        .disabled(!isReady || isBusy)
        .keyboardShortcut(.defaultAction)
    }
}

/// A mail service that cannot be used yet: its mark, its name and "Soon",
/// small and faded under the button that works.
struct SoonMark: View {
    @Environment(\.minusEmailPalette) private var palette
    let name: String
    let image: String
    /// What a screen reader says: "Yahoo Mail, coming soon".
    let spoken: String

    var body: some View {
        HStack(spacing: MinusEmailSpacing.xs) {
            Image(image)
                .resizable()
                .scaledToFit()
                .frame(width: MinusEmailIconSize.small.value, height: MinusEmailIconSize.small.value)
            Text("\(name) · Soon")
                .minusEmailType(MinusEmailTypography.footnote)
                .foregroundColor(palette.textSecondary.color)
                .lineLimit(1)
        }
        .padding(.vertical, MinusEmailSpacing.sm)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: MinusEmailRadius.large, style: .continuous)
                .fill(palette.surface.color)
        )
        .opacity(MinusEmailOpacity.disabled)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }
}
