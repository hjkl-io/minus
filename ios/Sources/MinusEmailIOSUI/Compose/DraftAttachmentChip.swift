import MinusEmailCore
import MinusEmailDesign
import Foundation
import MinusEmailIOS
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// One attachment of the message being written, in the look of the reader's
/// attachment chip, with a button that takes it off the message.
struct DraftAttachmentChip: View {
    @Environment(\.minusEmailPalette) private var palette
    let attachment: ComposeAttachment
    let canRemove: Bool
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: MinusEmailSpacing.sm) {
            Image(systemName: "paperclip")
                .foregroundColor(palette.textSecondary.color)
            VStack(alignment: .leading, spacing: 0) {
                Text(attachment.filename)
                    .minusEmailType(MinusEmailTypography.footnote)
                    .foregroundColor(palette.textPrimary.color)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(MobileFormatting.fileSize(attachment.sizeBytes))
                    .minusEmailType(MinusEmailTypography.caption)
                    .foregroundColor(palette.textTertiary.color)
                    .lineLimit(1)
            }
            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundColor(palette.textTertiary.color)
                    .frame(width: MinusEmailControlSize.small, height: MinusEmailControlSize.small)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canRemove)
            .accessibilityLabel("Remove \(attachment.filename)")
        }
        .padding(.leading, MinusEmailSpacing.md)
        .padding(.trailing, MinusEmailSpacing.xs)
        .padding(.vertical, MinusEmailSpacing.sm)
        .frame(maxWidth: MinusEmailMaxWidth.chip, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: MinusEmailRadius.large, style: .continuous)
                .fill(palette.surface.color)
        )
    }
}
