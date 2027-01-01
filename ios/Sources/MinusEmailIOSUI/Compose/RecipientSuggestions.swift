import MinusEmailCore
import MinusEmailDesign
import MinusEmailIOS
import SwiftUI

/// The people an address being typed could be, under the field. Each has
/// a photo or initials, and the part that was typed stands out in the
/// name or the address. One row is highlighted: the one Return takes.
struct RecipientSuggestionList: View {
    @Environment(\.minusEmailPalette) private var palette
    let contacts: [Contact]
    /// What has been typed of the address, to set apart in each row.
    let typed: String
    let highlighted: Int
    let onChoose: (Contact) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: MinusEmailSpacing.hairline) {
                ForEach(Array(contacts.enumerated()), id: \.element.email) { index, contact in
                    Button {
                        onChoose(contact)
                    } label: {
                        row(contact, isHighlighted: index == highlighted)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, MinusEmailSpacing.xxs)
            .padding(.vertical, MinusEmailSpacing.sm)
        }
        // Scrolling the list is not the end of typing the address.
        .scrollDismissesKeyboard(.never)
    }

    private func row(_ contact: Contact, isHighlighted: Bool) -> some View {
        let name = contact.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return HStack(spacing: MinusEmailSpacing.md) {
            AvatarView(
                person: Participant(name: name.isEmpty ? nil : name, email: contact.email),
                size: Self.photoSize
            )
            VStack(alignment: .leading, spacing: 0) {
                if name.isEmpty {
                    marked(contact.email)
                        .minusEmailType(MinusEmailTypography.body)
                        .foregroundColor(palette.textPrimary.color)
                } else {
                    marked(name)
                        .minusEmailType(MinusEmailTypography.body)
                        .foregroundColor(palette.textPrimary.color)
                    marked(contact.email)
                        .minusEmailType(MinusEmailTypography.footnote)
                        .foregroundColor(palette.textSecondary.color)
                }
            }
            .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, MinusEmailSpacing.md)
        .padding(.vertical, MinusEmailSpacing.sm)
        .background(
            RoundedRectangle(cornerRadius: MinusEmailRadius.large)
                .fill(isHighlighted ? palette.surface.color : Color.clear)
        )
        .contentShape(Rectangle())
    }

    /// The text with the typed part of it in a heavier weight.
    private func marked(_ text: String) -> Text {
        guard let range = MobileRecipients.match(of: typed, in: text) else {
            return Text(text)
        }
        return Text(text[..<range.lowerBound])
            + Text(text[range]).fontWeight(.semibold)
            + Text(text[range.upperBound...])
    }

    /// How large a person's photo is in the list.
    private static let photoSize = Platform.isMac ? MinusEmailAvatarSize.medium : MinusEmailAvatarSize.large
}
