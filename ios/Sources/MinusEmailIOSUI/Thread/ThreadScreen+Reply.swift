import MinusEmailCore
import MinusEmailDesign
import MinusEmailIOS
import QuickLook
import SwiftUI

extension ThreadScreen {
    /// Reply all when that would reach someone a plain reply would not.
    private var defaultMode: ReplyMode {
        guard let thread else { return .reply }
        let all = MobileReply.replyAllDraft(
            for: thread,
            accountEmail: model.accountEmail,
            aliases: model.aliasEmails
        )
        return all.cc.isEmpty ? .reply : .replyAll
    }

    var mode: ReplyMode {
        chosenMode ?? defaultMode
    }

    /// Reply and reply all are written under the thread. A forward needs
    /// recipients, so it opens the full composer.
    /// The thread is there to be read: where its last part starts is
    /// settled once, and a reply asked for from the list is begun.
    func threadArrived() {
        guard let thread else { return }
        if tailStartID == nil {
            tailStartID = MobileThreadOutline.tailStart(of: thread.messages)
        }
        guard model.replyOnOpen == threadID else { return }
        model.replyOnOpen = nil
        // After this pass, when the reply box can be drawn and take the keys.
        DispatchQueue.main.async {
            begin(mode)
        }
    }

    func begin(_ mode: ReplyMode) {
        switch mode {
        case .reply, .replyAll:
            // A reply already moved to the composer and left there is
            // carried on with in the composer.
            if model.resumeReply(threadID: threadID, all: mode == .replyAll) {
                isReplyingInline = false
                return
            }
            model.prepareInlineReply(threadID: threadID, all: mode == .replyAll)
            withAnimation(.easeOut(duration: MinusEmailMotion.quick)) { isReplyingInline = true }
            inlineFocused = true
        case .forward:
            isReplyingInline = false
            model.beginForward(threadID: threadID)
        }
    }

    private func sendInline() {
        let text = inlineText
        let html = inlineHTML
        Task {
            if await model.sendInlineReply(text, html: html) {
                inlineHTML = nil
                inlineText = ""
                inlineFocused = false
                isReplyingInline = false
            }
        }
    }

    /// "Matheus & Daniela": the people the reply goes to, by first name.
    private var inlineRecipients: String {
        var known: [String: Participant] = [:]
        for message in thread?.messages ?? [] {
            for person in [message.from] + message.to + message.cc {
                known[person.email.lowercased()] = person
            }
        }
        let people = (model.draftTo + "," + model.draftCc)
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .map { known[$0.lowercased()] ?? Participant(name: nil, email: $0) }
        return MobileFormatting.recipientSummary(people, account: nil)
    }

    var inlineComposer: some View {
        VStack(alignment: .leading, spacing: MinusEmailSpacing.sm) {
            HStack(spacing: MinusEmailSpacing.sm) {
                modeMenu
                Text("To: \(inlineRecipients)")
                    .minusEmailType(MinusEmailTypography.callout)
                    .fontWeight(.semibold)
                    .foregroundColor(palette.textPrimary.color)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Button {
                    model.expandInlineReply(inlineText, html: inlineHTML)
                    inlineHTML = nil
                    inlineText = ""
                    isReplyingInline = false
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .foregroundColor(palette.textPrimary.color)
                        .frame(width: MinusEmailControlSize.medium, height: MinusEmailControlSize.medium)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open the full composer")
            }

            // No buttons of its own: the menu over a selection and the keys
            // format a reply as they do a message.
            RichEditor(
                text: $inlineText,
                html: $inlineHTML,
                placeholder: "Write a reply",
                // Taller on the Mac, where there is the room for it.
                heights: Platform.isMac ? 140...400 : 40...200,
                isEnabled: !model.isSending,
                focus: $inlineFocused
            )
            // The field does not exist yet when the pill is tapped.
            .onAppear { inlineFocused = true }

            if let error = model.errorMessage {
                Text(error)
                    .minusEmailType(MinusEmailTypography.footnote)
                    .foregroundColor(.red)
            }

            HStack {
                Button {
                    inlineFocused = false
                    isReplyingInline = false
                } label: {
                    Image(systemName: "xmark")
                        .foregroundColor(palette.textSecondary.color)
                        .frame(width: MinusEmailControlSize.medium, height: MinusEmailControlSize.medium)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(inlineText.isEmpty ? "Close reply" : "Hide reply")
                Spacer()
                Button(action: sendInline) {
                    Image(systemName: "arrow.up")
                        .symbolSize(MinusEmailIconSize.medium, weight: .semibold)
                        .foregroundColor(palette.onAccent.color)
                        .frame(width: MinusEmailControlSize.medium, height: MinusEmailControlSize.medium)
                        .background(Circle().fill(palette.accent.color))
                }
                .buttonStyle(.plain)
                .opacity(canSendInline ? 1 : MinusEmailOpacity.disabled)
                .disabled(!canSendInline)
                .accessibilityLabel("Send")
            }
        }
        .padding(.leading, MinusEmailSpacing.xs)
        .padding(.trailing, MinusEmailSpacing.md)
        .padding(.vertical, MinusEmailSpacing.sm)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: MinusEmailRadius.xxlarge, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: MinusEmailRadius.xxlarge, style: .continuous)
                .strokeBorder(palette.separator.color, lineWidth: MinusEmailLine.hairline)
        )
        .shadow(MinusEmailShadow.floating)
    }

    private var canSendInline: Bool {
        !model.isSending
            && !inlineText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var modeMenu: some View {
        Menu {
            ForEach(ReplyMode.allCases, id: \.self) { option in
                Button {
                    chosenMode = option
                    begin(option)
                } label: {
                    Label(option.rawValue, systemImage: option.systemImage)
                }
            }
        } label: {
            HStack(spacing: MinusEmailSpacing.xxs) {
                Image(systemName: mode.systemImage)
                Image(systemName: "chevron.down")
                    .symbolSize(MinusEmailIconSize.tiny, weight: .semibold)
            }
            .foregroundColor(palette.textPrimary.color)
            .padding(.leading, MinusEmailSpacing.lg)
            .padding(.trailing, MinusEmailSpacing.sm)
            .frame(height: MinusEmailBar.actionHeight.value)
            .contentShape(Rectangle())
        }
        .bareMenu()
        .accessibilityLabel("Choose reply, reply all or forward")
    }

    var replyPill: some View {
        HStack(spacing: 0) {
            modeMenu

            Button {
                begin(mode)
            } label: {
                Text(inlineText.isEmpty ? mode.rawValue : inlineText)
                    .lineLimit(1)
                    .minusEmailType(MinusEmailTypography.body)
                    .foregroundColor(palette.textSecondary.color)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: MinusEmailBar.actionHeight.value)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .floatingBar(palette)
        .disabled(thread == nil)
    }
}
