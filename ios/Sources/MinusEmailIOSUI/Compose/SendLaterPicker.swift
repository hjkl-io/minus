import MinusEmailCore
import MinusEmailDesign
import Foundation
import MinusEmailIOS
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct SendLaterPicker: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.minusEmailPalette) private var palette
    var title = "Schedule"
    var fieldLabel = "Send at"
    var confirmLabel = "Schedule"
    var maximumDays = 30
    /// A whole month to choose the day from, in place of one line.
    var showsCalendar = false
    let onPick: (Date) -> Void

    @State private var date = Date().addingTimeInterval(3_600)

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: MinusEmailSpacing.xl) {
                picker
                    .tint(palette.accent.color)
                Spacer()
            }
            .padding(MinusEmailSpacing.xl)
            .sheetBar(title, close: { dismiss() }, trailing: {
                MainButton(title: confirmLabel) {
                    onPick(date)
                    dismiss()
                }
            })
        }
        .tint(palette.accent.color)
        .macSheetSize(
            width: MinusEmailSheetWidth.narrow,
            height: showsCalendar ? MinusEmailSheetHeight.regular : MinusEmailSheetHeight.short
        )
    }

    @ViewBuilder
    private var picker: some View {
        let choice = DatePicker(
            fieldLabel,
            selection: $date,
            in: Date()...Date().addingTimeInterval(60 * 60 * 24 * Double(maximumDays))
        )
        if showsCalendar {
            choice
                .datePickerStyle(.graphical)
                .labelsHidden()
        } else {
            choice.datePickerStyle(.compact)
        }
    }
}
