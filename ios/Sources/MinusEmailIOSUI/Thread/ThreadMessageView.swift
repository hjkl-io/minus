import MinusEmailCore
import MinusEmailDesign
import MinusEmailIOS
import QuickLook
import SwiftUI

/// Who the thread is with: initials, name and address.
struct PersonHeader: View {
    @Environment(\.minusEmailPalette) private var palette
    let person: Participant
    let account: MailIdentity

    var body: some View {
        HStack(spacing: MinusEmailSpacing.sm) {
            AvatarView(person: person, size: MinusEmailAvatarSize.medium)
            VStack(alignment: .leading, spacing: 0) {
                Text(MobileFormatting.displayName(person, account: account))
                    .font(MinusEmailTypography.callout.font(weight: .semibold))
                    .foregroundColor(palette.textPrimary.color)
                    .lineLimit(1)
                Text(person.email)
                    .font(MinusEmailTypography.footnote.font)
                    .foregroundColor(palette.textSecondary.color)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// A message in a thread. Closed, it is one line of sender, date and preview;
/// open, it shows who it went to and the full body. The line of who it went
/// to opens the header in full: names with addresses, and the exact time.
struct ThreadMessageView: View {
    @Environment(\.minusEmailPalette) private var palette
    let message: MailMessage
    let account: MailIdentity
    let isOpen: Bool
    let onToggle: () -> Void

    @State private var showsDetails = false

    var body: some View {
        VStack(alignment: .leading, spacing: MinusEmailSpacing.md) {
            VStack(alignment: .leading, spacing: MinusEmailSpacing.xxs) {
                Button(action: onToggle) {
                    VStack(alignment: .leading, spacing: MinusEmailSpacing.xxs) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(MobileFormatting.displayName(message.from, account: account))
                                .minusEmailType(MinusEmailTypography.callout)
                                .fontWeight(.semibold)
                                .foregroundColor(palette.textPrimary.color)
                                .lineLimit(1)
                            Spacer(minLength: MinusEmailSpacing.sm)
                            Text(MobileFormatting.listRowDate(message.minusEmailDate))
                                .minusEmailType(MinusEmailTypography.footnote)
                                .foregroundColor(palette.textTertiary.color)
                        }
                        if !isOpen {
                            Text(PreviewText.withoutFiller(message.snippet))
                                .minusEmailType(MinusEmailTypography.footnote)
                                .foregroundColor(palette.textSecondary.color)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(isOpen ? "Collapses this message" : "Expands this message")

                if isOpen {
                    Button {
                        showsDetails.toggle()
                    } label: {
                        HStack(spacing: MinusEmailSpacing.xxs) {
                            Text(showsDetails ? "Show less" : recipientsLine)
                                .minusEmailType(MinusEmailTypography.footnote)
                                .lineLimit(1)
                            Image(systemName: showsDetails ? "chevron.up" : "chevron.down")
                                .symbolSize(MinusEmailIconSize.tiny, weight: .semibold)
                            Spacer(minLength: 0)
                        }
                        .foregroundColor(palette.textSecondary.color)
                        .padding(.vertical, MinusEmailSpacing.hairline)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(
                        showsDetails ? "Hides the addresses and the time" : "Shows the addresses and the time"
                    )

                    if showsDetails {
                        details
                    }
                }
            }

            if isOpen {
                MessageBodyView(message: message)
                if !message.attachments.isEmpty {
                    VStack(alignment: .leading, spacing: MinusEmailSpacing.sm) {
                        ForEach(message.attachments, id: \.id) { attachment in
                            AttachmentChip(attachment: attachment, message: message)
                        }
                    }
                }
            }
        }
        .padding(.vertical, MinusEmailSpacing.lg)
    }

    /// Who it went to, in short. Tapping it shows the header in full.
    private var recipientsLine: String {
        let recipients = MobileFormatting.recipientSummary(message.to + message.cc, account: account)
        return recipients.isEmpty ? "Details" : "to \(recipients)"
    }

    /// From, To and Cc with each person's address, and when it arrived. The
    /// text can be selected, to copy an address.
    private var details: some View {
        VStack(alignment: .leading, spacing: MinusEmailSpacing.xs) {
            ForEach(MobileFormatting.headerLines(of: message), id: \.label) { line in
                detailRow(line.label) {
                    VStack(alignment: .leading, spacing: MinusEmailSpacing.hairline) {
                        ForEach(Array(line.people.enumerated()), id: \.offset) { _, person in
                            personText(person)
                                .font(MinusEmailTypography.footnote.font)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
            detailRow("Date") {
                Text(MobileFormatting.fullDate(message.minusEmailDate))
                    .font(MinusEmailTypography.footnote.font)
                    .foregroundColor(palette.textPrimary.color)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .textSelection(.enabled)
        .padding(.top, MinusEmailSpacing.xxs)
    }

    private func detailRow<Value: View>(_ label: String, @ViewBuilder value: () -> Value) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: MinusEmailSpacing.sm) {
            Text(label)
                .font(MinusEmailTypography.footnote.font)
                .foregroundColor(palette.textTertiary.color)
                .frame(width: MinusEmailControlSize.large, alignment: .leading)
            value()
        }
    }

    /// The name with the address after it, or the address alone.
    private func personText(_ person: MessageHeaderLine.Person) -> Text {
        guard let name = person.name else {
            return Text(person.email).foregroundColor(palette.textPrimary.color)
        }
        let address = Text(" <\(person.email)>").foregroundColor(palette.textSecondary.color)
        return Text("\(Text(name).foregroundColor(palette.textPrimary.color))\(address)")
    }
}

/// A sender's Gravatar photo when they have one and photos are on;
/// their initials otherwise, and while the photo loads.
struct AvatarView: View {
    @EnvironmentObject private var model: MobileAppModel
    @Environment(\.minusEmailPalette) private var palette
    let person: Participant
    let size: CGFloat

    var body: some View {
        Group {
            if model.showSenderPhotos, !model.isDemo,
               let url = MobileFormatting.gravatarURL(for: person.email, size: Int(size * 3)) {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else {
                        initials
                    }
                }
            } else {
                initials
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }

    private var initials: some View {
        Text(MobileFormatting.initials(person))
            .font(.system(size: size * 0.4, weight: .semibold))
            .foregroundColor(.white)
            .frame(width: size, height: size)
            .background(palette.accent.color)
    }
}
