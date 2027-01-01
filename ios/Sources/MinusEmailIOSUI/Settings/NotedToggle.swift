import MinusEmailDesign
import SwiftUI

/// A switch with a line under it saying what it does, as one row: no line
/// of the list comes between the switch and its note.
struct NotedToggle: View {
    @Environment(\.minusEmailPalette) private var palette
    let title: String
    let note: String
    @Binding var isOn: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: MinusEmailSpacing.xs) {
            Toggle(title, isOn: $isOn)
            Text(note)
                .minusEmailType(MinusEmailTypography.caption)
                .foregroundColor(palette.textSecondary.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, MinusEmailSpacing.xxs)
    }
}
