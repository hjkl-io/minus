import MinusEmailCore
import MinusEmailDesign
import MinusEmailIOS
import QuickLook
import SwiftUI

/// One attachment: a tap downloads it and opens the system preview, which
/// can also share or save it.
struct AttachmentChip: View {
    @EnvironmentObject private var model: MobileAppModel
    @Environment(\.minusEmailPalette) private var palette
    let attachment: MailAttachment
    let message: MailMessage

    @State private var isLoading = false
    @State private var failed = false
    @State private var preview: URL?

    var body: some View {
        Button(action: open) {
            HStack(spacing: MinusEmailSpacing.sm) {
                Image(systemName: "paperclip")
                    .foregroundColor(palette.textSecondary.color)
                VStack(alignment: .leading, spacing: 0) {
                    Text(attachment.filename)
                        .minusEmailType(MinusEmailTypography.footnote)
                        .foregroundColor(palette.textPrimary.color)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(detail)
                        .minusEmailType(MinusEmailTypography.caption)
                        .foregroundColor(failed ? .red : palette.textTertiary.color)
                        .lineLimit(1)
                }
                Spacer(minLength: MinusEmailSpacing.sm)
                if isLoading {
                    ProgressView()
                }
            }
            .padding(.horizontal, MinusEmailSpacing.md)
            .padding(.vertical, MinusEmailSpacing.sm)
            .background(
                RoundedRectangle(cornerRadius: MinusEmailRadius.large, style: .continuous)
                    .fill(palette.surface.color)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isLoading)
        .quickLookPreview($preview)
        .accessibilityLabel("Attachment \(attachment.filename)")
        .accessibilityHint("Opens a preview")
    }

    private var detail: String {
        if failed { return "Could not download. Tap to try again." }
        return MobileFormatting.fileSize(attachment.sizeBytes)
    }

    private func open() {
        isLoading = true
        failed = false
        Task {
            do {
                preview = try await model.attachmentFile(attachment, in: message)
            } catch {
                failed = true
            }
            isLoading = false
        }
    }
}
