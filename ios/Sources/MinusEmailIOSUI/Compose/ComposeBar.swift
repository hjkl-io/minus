import MinusEmailDesign
import SwiftUI

/// The bar over a message being written on a touch device: a sheet's own
/// bar (see `SheetBar`), with no title. Closing is on one side
/// and sending on the other, with sending later one step further away
/// under the arrow beside Send.
struct ComposeBar<Later: View>: View {
    @Environment(\.minusEmailPalette) private var palette
    let isSending: Bool
    /// Sending or attaching: Send waits.
    let isBusy: Bool
    /// What Send found missing when it was last pressed.
    let notice: String?
    let onCancel: () -> Void
    let onSend: () -> Void
    /// What the arrow beside Send offers.
    @ViewBuilder var later: Later

    var body: some View {
        HStack(spacing: MinusEmailSpacing.md) {
            SheetCloseButton(action: onCancel)
                .disabled(isSending)
            Spacer(minLength: 0)
            if let notice {
                Text(notice)
                    .minusEmailType(MinusEmailTypography.footnote)
                    .foregroundColor(palette.textSecondary.color)
                    .lineLimit(1)
            }
            send
        }
        .padding(.horizontal, MinusEmailBar.sheetSide)
        .padding(.top, MinusEmailBar.sheetTop)
        .padding(.bottom, MinusEmailBar.bottom)
    }

    private var send: some View {
        HStack(spacing: 0) {
            Button(action: onSend) {
                Text(isSending ? "Sending…" : "Send")
                    .minusEmailType(MinusEmailTypography.callout)
                    .fontWeight(.semibold)
                    .padding(.leading, MinusEmailSpacing.lg)
                    .padding(.trailing, MinusEmailSpacing.xs)
                    .frame(height: MinusEmailControlSize.medium)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Menu {
                later
            } label: {
                Image(systemName: "chevron.down")
                    .minusEmailType(MinusEmailTypography.footnote)
                    .fontWeight(.semibold)
                    .padding(.leading, MinusEmailSpacing.xs)
                    .padding(.trailing, MinusEmailSpacing.md)
                    .frame(height: MinusEmailControlSize.medium)
                    .contentShape(Rectangle())
            }
            .bareMenu()
            .accessibilityLabel("Send later")
        }
        .foregroundColor(palette.onAccent.color)
        .background(Capsule().fill(palette.accent.color))
        // Faded only while it is doing what was asked. With something
        // still to fill in it stays whole, and says what when pressed.
        .opacity(isBusy ? MinusEmailOpacity.disabled : 1)
        .disabled(isBusy)
    }
}
