import MinusEmailCore
import MinusEmailDesign
import Foundation
import MinusEmailIOS
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct ReplyComposerScreen: View {
    @EnvironmentObject private var model: MobileAppModel
    @EnvironmentObject private var accounts: MobileAccountsModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.minusEmailPalette) private var palette

    private typealias AddressField = ComposeAddressField

    @State private var isPickingTime = false
    /// Cc and Bcc share one row until one of them is wanted.
    @State private var showsCcAndBcc = false
    /// Set by a tap on the shared row, so the Cc field it opens is typed in.
    @State private var focusCcWhenShown = false
    @State private var isPickingPhotos = false
    @State private var isPickingFiles = false
    /// What the photo picker handed over, until it has been taken in.
    @State private var pickedPhotos: [PhotosPickerItem] = []
    /// Where the arrows have moved the highlight among the suggestions.
    @State private var highlighted = 0
    @FocusState private var focusedField: AddressField?
    /// What Send found missing when it was last pressed too early.
    @State private var noticed: MobileReply.Missing?

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 0) {
                #if os(iOS)
                ComposeBar(
                    isSending: model.isSending,
                    isBusy: isBusy,
                    notice: shownNotice,
                    onCancel: { dismiss() },
                    onSend: sendNow
                ) {
                    sendLaterButton
                }
                #endif
                if model.senderAddresses.count > 1 || !otherSenders.isEmpty {
                    fromRow
                    Divider()
                }
                addressField("To", text: $model.draftTo, field: .to)
                Divider()
                // Suggestions take the place of the form under the field
                // being typed in, so the form is never taller for them.
                if suggestingField == .to {
                    suggestionList(for: .to)
                } else {
                    belowTo
                }
            }
            .background(palette.background.color)
            .onAppear {
                if !model.draftCc.isEmpty || !model.draftBcc.isEmpty {
                    showsCcAndBcc = true
                }
            }
            #if os(iOS)
            // The bar is the app's own, drawn above the fields.
            .toolbar(.hidden, for: .navigationBar)
            #endif
            #if os(macOS)
            // A sheet on the Mac has no bar for these: they sit under the
            // message, where a Mac's buttons go.
            .safeAreaInset(edge: .bottom, spacing: 0) {
                HStack(spacing: MinusEmailSpacing.md) {
                    Button("Cancel") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .disabled(model.isSending)
                    Spacer(minLength: 0)
                    if let shownNotice {
                        Text(shownNotice)
                            .minusEmailType(MinusEmailTypography.footnote)
                            .foregroundColor(palette.textSecondary.color)
                    }
                    MacSendButton(isSending: model.isSending, isBusy: isBusy, onSend: sendNow) {
                        sendLaterButton
                    }
                }
                .padding(MinusEmailSpacing.lg)
                .background(palette.background.color)
            }
            #endif
            .confirmationDialog("Send later", isPresented: $model.isSendLaterPresented) {
                Button("+8 hours") { schedule(.plus8Hours) }
                Button("Tomorrow 9:00") { schedule(.tomorrow9AM) }
                Button("Pick a time…") { isPickingTime = true }
                Button("Cancel", role: .cancel) {}
            }
            .sheet(isPresented: $isPickingTime) {
                SendLaterPicker { date in
                    schedule(.exact(date))
                }
            }
            // Photos go out in a form any mail reader opens: a HEIC photo
            // is handed over as a JPEG.
            .photosPicker(
                isPresented: $isPickingPhotos,
                selection: $pickedPhotos,
                matching: .images,
                preferredItemEncoding: .compatible
            )
            .onChange(of: pickedPhotos) { _, items in
                guard !items.isEmpty else { return }
                pickedPhotos = []
                attach(items)
            }
            .fileImporter(
                isPresented: $isPickingFiles,
                allowedContentTypes: [.item],
                allowsMultipleSelection: true
            ) { result in
                if case .success(let urls) = result {
                    Task { await model.attachFiles(urls) }
                }
            }
        }
        .tint(palette.accent.color)
    }

    /// Takes the picked photos in one at a time, so only one is in memory.
    private func attach(_ items: [PhotosPickerItem]) {
        Task {
            model.beginAttaching()
            for item in items {
                let type = item.supportedContentTypes.first
                let data = try? await item.loadTransferable(type: Data.self)
                await model.attachPhoto(
                    data,
                    contentType: type?.preferredMIMEType,
                    fileExtension: type?.preferredFilenameExtension
                )
            }
            model.finishAttaching()
        }
    }

    private var isBusy: Bool {
        model.isSending || model.isAttaching
    }

    /// What Send said was missing, for as long as it still is.
    private var shownNotice: String? {
        noticed.flatMap { $0 == model.draftMissing ? $0.notice : nil }
    }

    private var sendLaterButton: some View {
        Button {
            model.isSendLaterPresented = true
        } label: {
            Label("Send later…", systemImage: "clock")
        }
    }

    private func sendNow() {
        if let missing = model.draftMissing {
            noticed = missing
            if missing != .message {
                focusedField = .to
            }
            return
        }
        noticed = nil
        Task {
            await model.sendDraft()
            if !model.isComposerPresented { dismiss() }
        }
    }

    private func schedule(_ preset: SendLaterPreset) {
        let date = preset.date(from: Date())
        Task {
            await model.scheduleDraft(at: date)
            if !model.isComposerPresented { dismiss() }
        }
    }

    /// The other accounts' addresses, while the message can still go out
    /// from one of them.
    private var otherSenders: [MobileAccountsModel.Sender] {
        model.canChangeDraftAccount ? accounts.otherSenders : []
    }

    /// Shown only when there is more than one address to send from: the
    /// account's own, and for a new message the other accounts' too.
    private var fromRow: some View {
        Menu {
            ForEach(model.senderAddresses, id: \.email) { address in
                Button {
                    model.setDraftFrom(address.email)
                } label: {
                    if let name = address.name {
                        Text("\(name) <\(address.email)>")
                    } else {
                        Text(address.email)
                    }
                }
            }
            let others = otherSenders
            if !others.isEmpty {
                Divider()
                ForEach(others) { sender in
                    Button {
                        accounts.write(from: sender)
                    } label: {
                        if let name = sender.name {
                            Text("\(name) <\(sender.email)>")
                        } else {
                            Text(sender.email)
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: MinusEmailSpacing.xs) {
                Text(model.draftFromLabel)
                    .minusEmailType(MinusEmailTypography.body)
                    // Quieter than the people written to: it is a
                    // setting of the message, and has no label to say so.
                    .foregroundColor(palette.textSecondary.color)
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .minusEmailType(MinusEmailTypography.caption)
                    .foregroundColor(palette.textTertiary.color)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .bareMenu()
        .disabled(model.isSending)
        .padding(.horizontal, MinusEmailBar.sheetSide)
        .padding(.vertical, MinusEmailSpacing.md)
    }

    /// Cc and Bcc have rows of their own once asked for, or when the message
    /// opens with someone in either.
    private var ccAndBccAreShown: Bool {
        showsCcAndBcc || !model.draftCc.isEmpty || !model.draftBcc.isEmpty
    }

    @ViewBuilder private var belowTo: some View {
        if ccAndBccAreShown {
            addressField("Cc", text: $model.draftCc, field: .cc)
            Divider()
            if suggestingField == .cc {
                suggestionList(for: .cc)
            } else {
                addressField("Bcc", text: $model.draftBcc, field: .bcc)
                Divider()
                if suggestingField == .bcc {
                    suggestionList(for: .bcc)
                } else {
                    subjectAndBody
                }
            }
        } else {
            subjectAndBody
        }
    }

    @ViewBuilder private var subjectAndBody: some View {
        HStack(alignment: .center, spacing: 0) {
            field("Subject", text: $model.draftSubject)
            attachMenu
        }
        Divider()
        if showsAttachmentArea {
            attachmentArea
            Divider()
        }
        RichEditor(
            text: $model.draftBody,
            html: $model.draftBodyHTML,
            signature: model.draftSignatureText,
            signatureHTML: model.draftSignatureHTML,
            isEnabled: !model.isSending
        )
            .background(palette.background.color)
            .frame(minHeight: bodyMinHeight)
            .padding(.horizontal, MinusEmailSpacing.md)
            .padding(.vertical, MinusEmailSpacing.sm)
            .disabled(model.isSending)
    }

    // MARK: - Attachments

    /// Offers the photo library and the file browser. Both run outside the
    /// app and hand over only what is picked.
    private var attachMenu: some View {
        Menu {
            Button {
                isPickingPhotos = true
            } label: {
                Label("Photo Library", systemImage: "photo.on.rectangle")
            }
            Button {
                isPickingFiles = true
            } label: {
                Label("Choose Files", systemImage: "folder")
            }
        } label: {
            Image(systemName: "paperclip")
                .symbolSize(MinusEmailIconSize.medium)
                .foregroundColor(palette.textSecondary.color)
                .frame(width: MinusEmailControlSize.large, height: MinusEmailControlSize.large)
                .contentShape(Rectangle())
        }
        .bareMenu()
        .disabled(model.isSending || model.isAttaching)
        .padding(.trailing, MinusEmailSpacing.sm)
        .accessibilityLabel("Attach")
    }

    /// The attachments, what is being done with them, and what went wrong
    /// with the message: shown only while there is something to show.
    private var showsAttachmentArea: Bool {
        !model.draftAttachments.isEmpty || model.attachmentStatus != nil || model.errorMessage != nil
    }

    /// The body gives up the height the attachment area takes, so the form
    /// is no taller with attachments than without and still fits above the
    /// keyboard.
    private var bodyMinHeight: CGFloat {
        var taken: CGFloat = 0
        if !model.draftAttachments.isEmpty { taken += 60 }
        if model.attachmentStatus != nil { taken += 24 }
        if model.errorMessage != nil { taken += 40 }
        return max(100, MinusEmailLayout.composeMinHeight - taken)
    }

    private var attachmentArea: some View {
        VStack(alignment: .leading, spacing: MinusEmailSpacing.xs) {
            if !model.draftAttachments.isEmpty {
                // One row that scrolls sideways: a fifth file makes the
                // form no taller than the first.
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: MinusEmailSpacing.sm) {
                        ForEach(model.draftAttachments) { attachment in
                            DraftAttachmentChip(
                                attachment: attachment,
                                canRemove: !model.isSending
                            ) {
                                model.removeDraftAttachment(id: attachment.id)
                            }
                        }
                    }
                    .padding(.horizontal, MinusEmailBar.sheetSide)
                }
            }
            if let status = model.attachmentStatus {
                HStack(spacing: MinusEmailSpacing.sm) {
                    ProgressView()
                    Text(status)
                        .minusEmailType(MinusEmailTypography.footnote)
                        .foregroundColor(palette.textSecondary.color)
                }
                .padding(.horizontal, MinusEmailBar.sheetSide)
            }
            if let error = model.errorMessage {
                Text(error)
                    .minusEmailType(MinusEmailTypography.footnote)
                    .foregroundColor(palette.danger.color)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, MinusEmailBar.sheetSide)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, MinusEmailSpacing.sm)
    }

    /// Asks for the Cc and Bcc fields, from the end of the To line: most
    /// messages use neither.
    private var ccBccButton: some View {
        Button {
            focusCcWhenShown = true
            showsCcAndBcc = true
        } label: {
            Text("Cc Bcc")
                .minusEmailType(MinusEmailTypography.callout)
                .foregroundColor(palette.textTertiary.color)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(model.isSending)
        .accessibilityHint("Shows the Cc and Bcc fields")
    }

    // MARK: - Recipients

    private func typed(in field: AddressField) -> String {
        switch field {
        case .to: return model.draftTo
        case .cc: return model.draftCc
        case .bcc: return model.draftBcc
        }
    }

    /// The people the address being typed could be, for the field in use.
    private var suggestions: [Contact] {
        guard let field = focusedField, !model.isSending else { return [] }
        return MobileRecipients.suggestions(for: typed(in: field), among: model.contacts)
    }

    /// The field whose suggestions are on show.
    private var suggestingField: AddressField? {
        suggestions.isEmpty ? nil : focusedField
    }

    /// Puts the address in the field and leaves the cursor there for the next.
    private func choose(_ contact: Contact, for field: AddressField) {
        switch field {
        case .to: model.draftTo = MobileRecipients.applying(contact, to: model.draftTo)
        case .cc: model.draftCc = MobileRecipients.applying(contact, to: model.draftCc)
        case .bcc: model.draftBcc = MobileRecipients.applying(contact, to: model.draftBcc)
        }
        highlighted = 0
        focusedField = field
    }

    private func suggestionList(for field: AddressField) -> some View {
        RecipientSuggestionList(
            contacts: suggestions,
            typed: MobileRecipients.typing(in: typed(in: field)),
            highlighted: highlightedSuggestion
        ) { contact in
            choose(contact, for: field)
        }
    }

    /// The suggestion Return would take: the first, until the arrows move
    /// it. Kept inside the list as the list grows shorter.
    private var highlightedSuggestion: Int {
        min(max(highlighted, 0), max(suggestions.count - 1, 0))
    }

    /// The arrows move through the suggestions. False when there are none,
    /// and the key is the field's.
    private func moveHighlight(by step: Int) -> Bool {
        guard !suggestions.isEmpty else { return false }
        highlighted = min(max(highlightedSuggestion + step, 0), suggestions.count - 1)
        return true
    }

    /// Return takes the suggestion the highlight is on. False when there
    /// are none.
    private func takeHighlighted(for field: AddressField) -> Bool {
        let offered = suggestions
        guard offered.indices.contains(highlightedSuggestion) else { return false }
        choose(offered[highlightedSuggestion], for: field)
        return true
    }

    private func addressField(
        _ label: String,
        text: Binding<String>,
        field: AddressField
    ) -> some View {
        HStack(alignment: .top, spacing: MinusEmailSpacing.sm) {
            RecipientField(
                label: label,
                text: text,
                field: field,
                focus: $focusedField,
                contacts: model.contacts,
                isEnabled: !model.isSending,
                onArrow: moveHighlight,
                onReturn: { takeHighlighted(for: field) }
            )
            // The field does not exist yet when Cc Bcc is tapped.
            .onAppear {
                if field == .cc, focusCcWhenShown {
                    focusCcWhenShown = false
                    focusedField = .cc
                }
            }
            if field == .to, !ccAndBccAreShown {
                ccBccButton
            }
        }
        .padding(.horizontal, MinusEmailBar.sheetSide)
        .padding(.vertical, MinusEmailSpacing.md)
    }

    private func field(_ label: String, text: Binding<String>) -> some View {
        TextField(label, text: text)
            .minusEmailType(MinusEmailTypography.body)
            .textFieldStyle(.plain)
            .autocorrectionDisabled()
            .disabled(model.isSending)
            .padding(.horizontal, MinusEmailBar.sheetSide)
            .padding(.vertical, MinusEmailSpacing.md)
    }
}
