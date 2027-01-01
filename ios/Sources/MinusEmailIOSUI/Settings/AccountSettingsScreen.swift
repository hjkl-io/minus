import AuthenticationServices
import MinusEmailCore
import MinusEmailDesign
import MinusEmailIOS
import SwiftUI

/// One account in the settings' list: its badge, what it is called, its
/// address and where its mail is kept.
struct AccountSettingsRow: View {
    @Environment(\.minusEmailPalette) private var palette
    let account: MobileAccountsModel.Account

    var body: some View {
        HStack(spacing: MinusEmailSpacing.md) {
            AccountBadge(account, size: MinusEmailAvatarSize.medium)
            VStack(alignment: .leading, spacing: MinusEmailSpacing.hairline) {
                Text(account.title)
                    .foregroundColor(palette.textPrimary.color)
                    .lineLimit(1)
                Text(detail)
                    .minusEmailType(MinusEmailTypography.caption)
                    .foregroundColor(account.needsReconnect ? palette.danger.color : palette.textSecondary.color)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var detail: String {
        if account.needsReconnect {
            return "Sign in again"
        }
        let home = account.home.title(device: Platform.deviceName)
        return account.title == account.label ? home : "\(account.label) · \(home)"
    }
}

// MARK: - One account

/// One account's own settings, whichever account is on screen behind them.
struct AccountSettingsScreen: View {
    @EnvironmentObject private var accounts: MobileAccountsModel
    @Environment(\.dismiss) private var dismiss
    let accountKey: String
    /// Told as the page comes and goes, so whatever holds the settings
    /// knows a page is open over them.
    var pageOpened: (Bool) -> Void = { _ in }

    var body: some View {
        Group {
            if let account = accounts.model(for: accountKey) {
                AccountSettingsForm(account: account)
            } else {
                Color.clear
            }
        }
        .onAppear { pageOpened(true) }
        .onDisappear { pageOpened(false) }
        // Signed out: there is no page to be on.
        .onChange(of: accounts.accounts.map(\.id)) { _, keys in
            if !keys.contains(accountKey) {
                dismiss()
            }
        }
    }
}

private struct AccountSettingsForm: View {
    @ObservedObject var account: MobileAppModel
    @Environment(\.minusEmailPalette) private var palette
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var endpoint = ""

    /// The addresses the account can send from. Gmail's list always has the
    /// account's own; until it has been read, that one stands in for it.
    private var addresses: [SendAsAddress] {
        if !account.senderAddresses.isEmpty {
            return account.senderAddresses
        }
        guard let email = account.accountEmail else { return [] }
        return [SendAsAddress(email: email, name: nil, isDefault: true, signature: nil)]
    }

    private var home: MobileMailHome {
        account.mailHome
    }

    private var isOwnServer: Bool {
        if case .server = home {
            return true
        }
        return false
    }

    var body: some View {
        PageForm(rows: .boxed) {
            if account.needsReconnect {
                Section {
                    ReconnectNotice()
                        .environmentObject(account)
                }
            }
            Section {
                HStack {
                    Text("Address")
                    Spacer()
                    Text(account.accountLabel)
                        .foregroundColor(palette.textSecondary.color)
                        .lineLimit(1)
                }
                HStack {
                    Text("Name")
                    TextField("Work, Home…", text: $name)
                        .textFieldStyle(.plain)
                        .multilineTextAlignment(.trailing)
                        .autocorrectionDisabled()
                        .onChange(of: name) { _, typed in
                            account.setAccountName(typed)
                        }
                }
                HStack(spacing: MinusEmailSpacing.sm) {
                    Text("Colour")
                    Spacer(minLength: MinusEmailSpacing.sm)
                    ForEach(MobileAccountColor.allCases, id: \.self) { color in
                        let chosen = color == account.accountColor
                        Button {
                            account.setAccountColor(color)
                        } label: {
                            Circle()
                                .fill(color.color)
                                .frame(width: MinusEmailSpacing.xl, height: MinusEmailSpacing.xl)
                                .padding(MinusEmailFocus.ringOffset)
                                .overlay(
                                    Circle().stroke(chosen ? color.color : Color.clear, lineWidth: MinusEmailFocus.ringWidth)
                                )
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(color.title)
                        .accessibilityAddTraits(chosen ? .isSelected : [])
                    }
                }
                if let lastSync = account.lastSyncAt {
                    HStack {
                        Text("Last sync")
                        Spacer()
                        Text(MobileFormatting.readerDate(lastSync))
                            .foregroundColor(palette.textSecondary.color)
                    }
                }
            } footer: {
                Text("The name and colour are how this account is shown here: among the accounts, and down the edge of its mail when every inbox is one list.")
            }

            Section {
                HStack {
                    Text("Signed in")
                    Spacer()
                    Text(home.title(device: Platform.deviceName))
                        .foregroundColor(palette.textSecondary.color)
                        .lineLimit(1)
                }
                if isOwnServer {
                    TextField("mail.example.com", text: $endpoint)
                        .textFieldStyle(.plain)
                        .autocorrectionDisabled()
                    Button("Save server address") {
                        Task { await account.saveEndpoint(endpoint) }
                    }
                }
            } header: {
                FormHeading("Where the mail is kept")
            } footer: {
                Text(home.explanation(device: Platform.deviceName))
            }

            Section {
                ForEach(addresses, id: \.email) { address in
                    NavigationLink {
                        SignatureEditor(account: account, address: address)
                    } label: {
                        AddressRow(
                            address: address,
                            signature: account.signature(of: address.email),
                            isOwn: account.hasOwnSignature(address.email)
                        )
                    }
                }
            } header: {
                FormHeading(addresses.count > 1 ? "Addresses and signatures" : "Signature")
            } footer: {
                Text("Gmail decides which addresses this account can send from. Tap one to change its signature.")
            }

            // From before the server asked Google for the calendar itself.
            // There is no way in any more, only the way back.
            if account.calendarOnPhone, !account.mailOnPhone {
                Section {
                    Button("Ask through the server again") {
                        Task { await account.stopCalendarOnPhone() }
                    }
                } header: {
                    FormHeading("Calendar")
                } footer: {
                    Text("This \(Platform.deviceName) asks Google for this account's calendar itself.")
                }
            }

            LeavingSection(account: account)
        }
        .navigationTitle(account.accountTitle)
        // The Mac's window has no bar to carry the way back.
        .macTopBar {
            HStack {
                MacBarButton(systemImage: "chevron.left", label: "Settings") {
                    dismiss()
                }
                Text(account.accountTitle)
                    .minusEmailType(MinusEmailTypography.headline)
                    .foregroundColor(palette.textPrimary.color)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
        }
        .onAppear {
            name = account.accountName ?? ""
            endpoint = account.endpointText
        }
    }
}

/// One address the account sends from: the address, the name it sends
/// under, and how it signs.
private struct AddressRow: View {
    @Environment(\.minusEmailPalette) private var palette
    let address: SendAsAddress
    let signature: String
    let isOwn: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: MinusEmailSpacing.hairline) {
            HStack(spacing: MinusEmailSpacing.sm) {
                Text(address.email)
                    .foregroundColor(palette.textPrimary.color)
                    .lineLimit(1)
                if address.isDefault {
                    StatePill(text: "Default", isFailure: false)
                }
            }
            if let name = address.name, !name.isEmpty {
                Text("Sends as \(name)")
                    .minusEmailType(MinusEmailTypography.caption)
                    .foregroundColor(palette.textSecondary.color)
                    .lineLimit(1)
            }
            Text(summary)
                .minusEmailType(MinusEmailTypography.caption)
                .foregroundColor(palette.textSecondary.color)
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }

    private var summary: String {
        let line = signature.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return line.isEmpty ? "No signature" : "Signature: " + line
    }
}

/// The box one address's signature is written in. It starts with the
/// standard signature and is kept on this device; emptied, the address
/// signs with the one set in Gmail.
private struct SignatureEditor: View {
    @ObservedObject var account: MobileAppModel
    let address: SendAsAddress
    @Environment(\.minusEmailPalette) private var palette
    @Environment(\.dismiss) private var dismiss

    @State private var text = ""
    /// The same signature with its formatting, as HTML.
    @State private var html: String?
    @State private var didLoad = false

    /// The address's signature in Gmail, which an empty box hands over to.
    private var gmail: String {
        MobileSignature.cleaned(address.signature ?? "")
    }

    private var isEmpty: Bool {
        account.signatureBox(of: address.email).isEmpty
    }

    /// Keeps what the box holds, when it is not what is kept already.
    /// Opening the page is not writing a signature.
    private func save() {
        guard didLoad else { return }
        let box = account.signatureBox(of: address.email)
        let typed = MobileSignature.cleaned(text)
        let sameWords = typed == box
        let sameFormat = MobileSignature.formatting(html, of: typed)
            == MobileSignature.formatting(account.signatureBoxHTML(of: address.email), of: box)
        guard !(sameWords && sameFormat) else { return }
        account.setSignature(text, html: html, for: address.email)
    }

    private var footer: String {
        if !isEmpty {
            return "Messages from this address end with this. Clear the box to use your Gmail signature instead."
        }
        return gmail.isEmpty
            ? "The box is empty and this address has no signature in Gmail, so its messages go out unsigned."
            : "The box is empty, so messages from this address end with its Gmail signature:\n\n\(gmail)"
    }

    var body: some View {
        PageForm(rows: .boxed) {
            Section {
                RichEditor(text: $text, html: $html)
                    .frame(minHeight: MinusEmailLayout.signatureMinHeight)
                    .onChange(of: text) { _, _ in save() }
                    .onChange(of: html) { _, _ in save() }
            } header: {
                FormHeading(address.email)
            } footer: {
                Text(footer)
            }
            Section {
                if !isEmpty {
                    WideButton(title: "Clear the signature") {
                        account.setSignature("", for: address.email)
                        html = nil
                        text = ""
                    }
                }
                if account.signatureBox(of: address.email) != MobileSignature.standard {
                    WideButton(title: "Use default Minus Signature") {
                        account.setSignature(nil, for: address.email)
                        html = RichText.standardSignature.html
                        text = MobileSignature.standard
                    }
                }
            }
        }
        .navigationTitle("Signature")
        .macTopBar {
            HStack {
                MacBarButton(systemImage: "chevron.left", label: "Back") {
                    dismiss()
                }
                Text("Signature")
                    .minusEmailType(MinusEmailTypography.headline)
                    .foregroundColor(palette.textPrimary.color)
                Spacer(minLength: 0)
            }
        }
        .onAppear {
            guard !didLoad else { return }
            html = account.signatureBoxHTML(of: address.email)
            text = account.signatureBox(of: address.email)
            didLoad = true
        }
    }
}
