import MinusEmailDesign
import SwiftUI

/// What puts a sheet away without doing anything: a cross at the sheet's
/// top corner, the same on every sheet, in a round as high as the sheet's
/// main button and solid as it is. The Mac, which lines a sheet's
/// buttons up along its foot, shows the word there instead.
///
/// A dialog the system draws keeps the system's own Cancel.
struct SheetCloseButton: View {
    @Environment(\.minusEmailPalette) private var palette
    /// The word on the Mac, and what the cross is called aloud.
    var label = "Cancel"
    let action: () -> Void

    var body: some View {
        #if os(macOS)
        Button(label, action: action)
            .keyboardShortcut(.cancelAction)
        #else
        Button(action: action) {
            Image(systemName: "xmark")
                .barSymbol(palette)
                .frame(width: MinusEmailControlSize.medium, height: MinusEmailControlSize.medium)
                .background(Circle().fill(palette.surface.color))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        #endif
    }
}
