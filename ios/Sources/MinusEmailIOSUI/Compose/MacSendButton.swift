#if os(macOS)
import MinusEmailDesign
import SwiftUI

/// Send on the Mac: one button in two parts, with sending later under the
/// arrow, as on a touch device. The app draws it, in the accent colour:
/// the Mac's own button in two parts is grey whatever style it is given.
struct MacSendButton<Later: View>: View {
    @Environment(\.minusEmailPalette) private var palette
    let isSending: Bool
    /// Sending or attaching: Send waits.
    let isBusy: Bool
    let onSend: () -> Void
    /// What the arrow beside Send offers.
    @ViewBuilder var later: Later

    var body: some View {
        HStack(spacing: 0) {
            Button(action: onSend) {
                Text(isSending ? "Sending…" : "Send")
                    .font(MinusEmailTypography.callout.font(weight: .medium))
                    .padding(.leading, MinusEmailSpacing.md)
                    .padding(.trailing, MinusEmailSpacing.sm)
                    .padding(.vertical, MinusEmailSpacing.xxs)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.return, modifiers: .command)
            Rectangle()
                .fill(palette.onAccent.color.opacity(MinusEmailOpacity.fill))
                .frame(width: MinusEmailLine.hairline)
                .padding(.vertical, MinusEmailSpacing.xxs)
            Menu {
                later
            } label: {
                Image(systemName: "chevron.down")
                    .font(MinusEmailTypography.caption.font(weight: .semibold))
                    .padding(.horizontal, MinusEmailSpacing.sm)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .bareMenu()
            .accessibilityLabel("Send later")
        }
        .foregroundColor(palette.onAccent.color)
        .fixedSize()
        .background(
            RoundedRectangle(cornerRadius: MinusEmailRadius.medium, style: .continuous)
                .fill(palette.accent.color)
        )
        // Faded only while it is doing what was asked.
        .opacity(isBusy ? MinusEmailOpacity.disabled : 1)
        .disabled(isBusy)
    }
}
#endif
