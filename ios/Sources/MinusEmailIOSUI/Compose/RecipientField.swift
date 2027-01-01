import MinusEmailCore
import MinusEmailDesign
import MinusEmailIOS
import SwiftUI

/// The address fields of a message being written.
enum ComposeAddressField: Hashable {
    case to
    case cc
    case bcc
}

/// An address field: the people entered as chips, and after them the text
/// being typed. Its name is its placeholder, there until someone is
/// entered. A chip tapped turns back into text, to be corrected or
/// deleted.
struct RecipientField: View {
    @Environment(\.minusEmailPalette) private var palette
    let label: String
    @Binding var text: String
    let field: ComposeAddressField
    var focus: FocusState<ComposeAddressField?>.Binding
    let contacts: [Contact]
    let isEnabled: Bool
    /// An arrow key, up or down, while suggestions are offered. True when
    /// it moved among them.
    let onArrow: (Int) -> Bool
    /// Return, from a keyboard with keys. True when it took a suggestion.
    let onReturn: () -> Bool

    /// A character that cannot be seen, kept before what is typed. A text
    /// field says nothing of a backspace pressed while it is empty; with
    /// this in it the backspace deletes something, and so is heard.
    private static let mark = "\u{200B}"

    private var chips: [String] {
        RecipientChips.entered(in: text)
    }

    private var typed: Binding<String> {
        Binding(
            get: { Self.mark + RecipientChips.typing(in: text) },
            set: { new in
                let wasEmpty = RecipientChips.typing(in: text).isEmpty
                if !new.hasPrefix(Self.mark), wasEmpty, new.isEmpty {
                    text = RecipientChips.removingLast(from: text)
                    return
                }
                let plain = new.replacingOccurrences(of: Self.mark, with: "")
                text = RecipientChips.field(text, typed: plain)
            }
        )
    }

    var body: some View {
        FlowLayout(spacing: MinusEmailSpacing.xs, tailMinimum: Self.typingMinimum) {
            ForEach(Array(chips.enumerated()), id: \.offset) { index, address in
                chip(address, at: index)
            }
            typingField
        }
        .disabled(!isEnabled)
        .onAppear { text = RecipientChips.settled(text) }
        .onChange(of: focus.wrappedValue) { _, now in
            if now != field {
                text = RecipientChips.settled(text)
            }
        }
    }

    private var typingField: some View {
        TextField("", text: typed)
            .minusEmailType(MinusEmailTypography.body)
            .textFieldStyle(.plain)
            .autocorrectionDisabled()
            #if os(iOS)
            .keyboardType(.emailAddress)
            .textInputAutocapitalization(.never)
            #endif
            .focused(focus, equals: field)
            .onKeyPress(.downArrow) { onArrow(1) ? .handled : .ignored }
            .onKeyPress(.upArrow) { onArrow(-1) ? .handled : .ignored }
            .onKeyPress(.return) { onReturn() ? .handled : .ignored }
            .onSubmit { text = RecipientChips.settled(text) }
            .accessibilityLabel(label)
            .background(alignment: .leading) {
                if chips.isEmpty, RecipientChips.typing(in: text).isEmpty {
                    Text(label)
                        .minusEmailType(MinusEmailTypography.body)
                        .foregroundColor(palette.textTertiary.color)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }

    private func chip(_ address: String, at index: Int) -> some View {
        Button {
            text = RecipientChips.editing(at: index, in: text)
            focus.wrappedValue = field
        } label: {
            HStack(spacing: MinusEmailSpacing.xs) {
                AvatarView(
                    person: Participant(name: name(of: address), email: address),
                    size: Self.photoSize
                )
                Text(RecipientChips.label(for: address, among: contacts))
                    .minusEmailType(MinusEmailTypography.callout)
                    .foregroundColor(palette.textPrimary.color)
                    .lineLimit(1)
            }
            .padding(.leading, MinusEmailSpacing.xxs)
            .padding(.trailing, MinusEmailSpacing.md)
            .padding(.vertical, MinusEmailSpacing.xxs)
            .background(Capsule().fill(palette.surface.color))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(address)
        .accessibilityHint("Turns it back into text to change or delete")
    }

    /// The name the address is known by, for the initials in its chip.
    private func name(of address: String) -> String? {
        let label = RecipientChips.label(for: address, among: contacts)
        return label == address ? nil : label
    }

    /// How large the photo in a chip is: the height of its line of text.
    private static let photoSize = MinusEmailAvatarSize.small
    /// The least room the text being typed is given beside the chips.
    private static let typingMinimum: CGFloat = 96
}
