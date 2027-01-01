import MinusEmailCore
import MinusEmailDesign
import MinusEmailIOS
import SwiftUI

/// The messages being written and not sent, as rows where the list of mail
/// would be. They are kept on this device and, as text, among Gmail's drafts,
/// so one begun elsewhere is here too. A tap
/// opens one; its bin, a swipe, or on the Mac a right click, deletes it.
struct DraftRows: View {
    @EnvironmentObject private var model: MobileAppModel
    @Environment(\.minusEmailPalette) private var palette
    @State private var confirmDeleteAll = false

    var body: some View {
        ForEach(model.drafts) { draft in
            HStack(alignment: .center, spacing: MinusEmailSpacing.sm) {
                Button {
                    model.openDraft(id: draft.id)
                } label: {
                    DraftRow(row: MobileDraftRow(draft))
                }
                .buttonStyle(.plain)
                Button {
                    model.deleteDraft(id: draft.id)
                } label: {
                    Image(systemName: "trash")
                        .symbolSize(MinusEmailIconSize.medium)
                        .foregroundColor(palette.textSecondary.color)
                        .frame(width: MinusEmailControlSize.medium, height: MinusEmailControlSize.medium)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Delete draft")
            }
            .padding(.horizontal, Platform.listMargin)
            .plainRow(palette)
            #if os(iOS)
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                Button(role: .destructive) {
                    model.deleteDraft(id: draft.id)
                } label: {
                    Label("Delete", systemImage: "trash")
                }
            }
            #endif
            .macContextMenu {
                Button("Open") {
                    model.openDraft(id: draft.id)
                }
                Button("Delete Draft", role: .destructive) {
                    model.deleteDraft(id: draft.id)
                }
            }
        }

        VStack(spacing: MinusEmailSpacing.md) {
            if model.drafts.count > 1 {
                Button("Delete all drafts", role: .destructive) {
                    confirmDeleteAll = true
                }
                .buttonStyle(.plain)
                .minusEmailType(MinusEmailTypography.footnote)
                .foregroundColor(palette.danger.color)
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.vertical, MinusEmailSpacing.lg)
        .plainRow(palette)
        // What was written, sent or deleted somewhere else since.
        .task { model.syncDrafts(force: true) }
        .confirmationDialog(
            "Delete all \(model.drafts.count) drafts?",
            isPresented: $confirmDeleteAll,
            titleVisibility: .visible
        ) {
            Button("Delete all", role: .destructive) {
                model.deleteAllDrafts()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("They cannot be brought back.")
        }
    }
}

extension View {
    /// A row of the list of mail that is not a thread: no separator, the
    /// screen's own background, edge to edge.
    func plainRow(_ palette: MinusEmailPalette) -> some View {
        listRowSeparator(.hidden)
            .listRowBackground(palette.background.color)
            .listRowInsets(EdgeInsets())
    }
}

/// One draft: who it is to and when it was last changed, its subject, and
/// the start of what was typed.
private struct DraftRow: View {
    @Environment(\.minusEmailPalette) private var palette
    let row: MobileDraftRow

    var body: some View {
        MailRowLines(who: row.recipients, subject: row.subject, preview: row.preview) {
            // Tapping this one opens its thread, not the composer.
            if row.isInline {
                StatePill(text: "In thread", isFailure: false)
            }
            if row.hasAttachments {
                Image(systemName: "paperclip")
                    .symbolSize(MinusEmailIconSize.tiny, weight: .medium)
                    .foregroundColor(palette.textTertiary.color)
                    .accessibilityLabel("Has attachments")
            }
            RowTime(text: row.dateLabel())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, MinusEmailSpacing.sm)
        .contentShape(Rectangle())
    }
}
