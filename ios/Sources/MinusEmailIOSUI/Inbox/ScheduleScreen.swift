import MinusEmailDesign
import MinusEmailIOS
import SwiftUI

/// The messages set to go out later, or still inside the time a send can
/// be taken back, as rows where the list of mail would be: the other side
/// of Later.
struct QueueRows: View {
    @EnvironmentObject private var model: MobileAppModel
    @Environment(\.minusEmailPalette) private var palette

    var body: some View {
        ForEach(model.queueItems) { item in
            QueueRow(item: item)
                .padding(.horizontal, Platform.listMargin)
                .plainRow(palette)
        }
    }
}

struct QueueRow: View {
    @EnvironmentObject private var model: MobileAppModel
    @Environment(\.minusEmailPalette) private var palette
    let item: MobileQueueItem

    var body: some View {
        HStack(alignment: .center, spacing: MinusEmailSpacing.md) {
            // The same lines as a snoozed thread: who it is to, when it
            // leaves, its subject, and anything that went wrong.
            MailRowLines(
                who: item.recipients.isEmpty ? "No recipients" : item.recipients,
                subject: item.subject,
                preview: item.failureNote ?? "",
                previewIsWarning: true
            ) {
                if item.state != .scheduled {
                    StatePill(text: item.state.label, isFailure: item.state == .failed)
                }
                if let date = item.dateLabel() {
                    RowTime(text: date, isAhead: item.state != .failed)
                }
            }
            if item.canRetract {
                Button("Undo") {
                    Task { await model.retract(item: item) }
                }
                .buttonStyle(.bordered)
                .tint(palette.accent.color)
            } else if item.canCancel {
                Button("Cancel") {
                    Task { await model.cancel(item: item) }
                }
                .buttonStyle(.bordered)
                .tint(palette.textSecondary.color)
            }
        }
        .padding(.vertical, MinusEmailSpacing.sm)
    }
}
