import MinusEmailDesign
import SwiftUI

/// A sheet's one main action: Save, Schedule. A solid pill in the accent,
/// as Send is in the composer. It is faded only while busy, never because
/// something is still to be filled in. The Mac shows its own default
/// button, which Return presses.
struct MainButton: View {
    @Environment(\.minusEmailPalette) private var palette
    let title: String
    var isBusy = false
    let action: () -> Void

    var body: some View {
        #if os(macOS)
        Button(title, action: action)
            .keyboardShortcut(.defaultAction)
            .disabled(isBusy)
        #else
        Button(action: action) {
            Text(title)
                .minusEmailType(MinusEmailTypography.callout)
                .fontWeight(.semibold)
                .foregroundColor(palette.onAccent.color)
                .padding(.horizontal, MinusEmailSpacing.lg)
                .frame(height: MinusEmailControlSize.medium)
                .background(Capsule().fill(palette.accent.color))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .opacity(isBusy ? MinusEmailOpacity.disabled : 1)
        .disabled(isBusy)
        #endif
    }
}
