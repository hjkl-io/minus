import AuthenticationServices
import MinusEmailCore
import MinusEmailDesign
import MinusEmailIOS
import SwiftUI

/// What is set for the whole app, under the accounts it holds. What belongs
/// to one account (its name, its colour, its signatures, signing out of it)
/// is on that account's own page, a tap on its row away, so nothing here
/// changes with the account that happens to be on screen.
struct SettingsScreen: View {
    @EnvironmentObject private var model: MobileAppModel
    @EnvironmentObject private var accounts: MobileAccountsModel
    @Environment(\.minusEmailPalette) private var palette
    /// Back to the mailboxes: the settings are a page of their panel.
    var onBack: () -> Void = {}
    /// Told as a page opens over the settings and as it closes.
    var pageOpened: (Bool) -> Void = { _ in }

    @State private var confirmSignOut = false
    @AppStorage(Appearance.key) private var appearance = Appearance.system.rawValue
    #if os(macOS)
    @State private var macPresence = MacPresence.current
    #endif

    var body: some View {
        NavigationStack {
            PageForm(rows: .boxed) {
                accountsSection
                readingSection
                lookSection
                #if os(macOS)
                macSection
                #endif
                notificationsSection
                diagnosticsSection
                leavingSection
            }
            .navigationTitle("Settings")
            .macTopBar {
                HStack {
                    MacBarButton(systemImage: "chevron.left", label: "Mailboxes") {
                        onBack()
                    }
                    Text("Settings")
                        .minusEmailType(MinusEmailTypography.headline)
                        .foregroundColor(palette.textPrimary.color)
                    Spacer(minLength: 0)
                }
            }
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigation) {
                    Button {
                        onBack()
                    } label: {
                        Image(systemName: "chevron.left").barSymbol(palette)
                    }
                    .accessibilityLabel("Mailboxes")
                }
            }
            #endif
            .confirmationDialog(
                accounts.accounts.count > 1 ? "Sign out of every account?" : "Sign out of Minus?",
                isPresented: $confirmSignOut,
                titleVisibility: .visible
            ) {
                Button(accounts.accounts.count > 1 ? "Sign out of all" : "Sign out", role: .destructive) {
                    Task { await accounts.signOutAll() }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Mail kept on this \(Platform.deviceName) is removed. Nothing changes in Gmail. An account with a message still waiting to be sent stays signed in.")
            }
        }
        .tint(palette.accent.color)
    }

    // MARK: - Accounts

    @ViewBuilder
    private var accountsSection: some View {
        Section {
            if model.isDemo {
                HStack {
                    Text("Sample inbox")
                    Spacer()
                    Text(model.accountLabel)
                        .foregroundColor(palette.textSecondary.color)
                }
            } else {
                ForEach(accounts.accounts) { account in
                    NavigationLink {
                        AccountSettingsScreen(accountKey: account.id, pageOpened: pageOpened)
                    } label: {
                        AccountSettingsRow(account: account)
                    }
                }
            }
        } header: {
            FormHeading(accounts.accounts.count > 1 ? "Accounts" : "Account")
        } footer: {
            if !model.isDemo {
                Text("Each account has its own name, colour and signatures, and says where its mail is kept.")
            }
        }
    }

    // MARK: - The whole app

    private var readingSection: some View {
        Section {
            Toggle(
                "Newest message first",
                isOn: Binding(
                    get: { model.newestMessageFirst },
                    set: { on in accounts.everyAccount { $0.setNewestMessageFirst(on) } }
                )
            )
            NotedToggle(
                title: "Sender photos",
                note: "Photos come from Gravatar. A scrambled form of the sender's address is sent to it, never the address itself or your mail.",
                isOn: Binding(
                    get: { model.showSenderPhotos },
                    set: { on in accounts.everyAccount { $0.setShowSenderPhotos(on) } }
                )
            )
            NotedToggle(
                title: "Show background image on Inbox zero",
                note: "Clear your inbox and enjoy the view. A new photograph is waiting every week.",
                isOn: Binding(
                    get: { model.showInboxPhoto },
                    set: { on in accounts.everyAccount { $0.setShowInboxPhoto(on) } }
                )
            )
        } header: {
            FormHeading("Reading")
        }
    }

    private var lookSection: some View {
        Section {
            Picker("Theme", selection: $appearance) {
                ForEach(Appearance.allCases, id: \.self) { choice in
                    Text(choice.title).tag(choice.rawValue)
                }
            }
        } header: {
            FormHeading("Look and feel")
        }
    }

    #if os(macOS)
    private var macSection: some View {
        Section {
            Picker("Show Minus in", selection: $macPresence) {
                ForEach(MacPresence.allCases, id: \.self) { presence in
                    Text(presence.title).tag(presence)
                }
            }
            .onChange(of: macPresence) { _, presence in
                MacMenuBar.shared.apply(presence)
            }
            MacHotKeyRow()
        } header: {
            FormHeading("Mac")
        } footer: {
            Text("From the menu bar, a click on the envelope shows the window or puts it away. So do the keys, from any app.")
        }
    }
    #endif

    private var notificationsSection: some View {
        Section {
            Toggle(
                model.hearsOfNewMail
                    ? "Show notifications for mail and calendar events"
                    : "Reminders for snoozed mail",
                isOn: Binding(
                    get: { model.notificationsEnabled },
                    set: { enabled in
                        Task { await model.setNotifications(enabled: enabled) }
                    }
                )
            )
            .disabled(model.isDemo)
            if let status = model.pushStatus {
                Text(status)
                    .minusEmailType(MinusEmailTypography.footnote)
                    .foregroundColor(palette.textSecondary.color)
            }
        } header: {
            FormHeading("Notifications")
        }
    }

    private var diagnosticsSection: some View {
        Section {
            NavigationLink("Latency report") {
                LatencyScreen()
            }
            if let token = model.deviceToken {
                HStack {
                    Text("Device token")
                    Spacer()
                    Text(String(token.prefix(12)) + "…")
                        .foregroundColor(palette.textSecondary.color)
                        .font(.system(.footnote, design: .monospaced))
                }
                // The key alerts are sealed for. Without one this device is
                // told there is mail, and not what it says.
                HStack {
                    Text("Alert key")
                    Spacer()
                    Text(AlertKeychain.privateKey() == nil ? "None" : "On this \(Platform.deviceName)")
                        .foregroundColor(palette.textSecondary.color)
                }
            }
        } header: {
            FormHeading("Diagnostics")
        }
    }

    private var leavingSection: some View {
        Section {
            if model.isDemo {
                LeavingButton(title: "Leave sample inbox") {
                    if accounts.isSample {
                        model.isSettingsPresented = false
                        MobileWorld.shared.leaveSample()
                    } else {
                        Task { await model.leaveDemo() }
                    }
                }
            } else {
                LeavingButton(title: accounts.accounts.count > 1 ? "Sign out of all accounts" : "Sign out") {
                    confirmSignOut = true
                }
            }
        } footer: {
            if !model.isDemo, accounts.accounts.count > 1 {
                Text("To sign out of one account only, open it above.")
            }
        }
    }
}

/// Signing out, the way the system's own settings offer it: a row of its
/// own at the foot of the page, its words in red and in the middle. It
/// only asks; the page confirms before anything is removed.
struct LeavingButton: View {
    @Environment(\.minusEmailPalette) private var palette
    let title: String
    let action: () -> Void

    var body: some View {
        Button(role: .destructive, action: action) {
            Text(title)
                .foregroundColor(palette.danger.color)
                .frame(maxWidth: .infinity, alignment: .center)
                .contentShape(Rectangle())
        }
        #if os(macOS)
        .buttonStyle(.plain)
        #endif
    }
}

/// A row that is a button across the whole width, its words in the middle
/// as a sign-out row's are, in the colour of an ordinary action.
struct WideButton: View {
    @Environment(\.minusEmailPalette) private var palette
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .foregroundColor(palette.accent.color)
                .frame(maxWidth: .infinity, alignment: .center)
                .contentShape(Rectangle())
        }
        #if os(macOS)
        .buttonStyle(.plain)
        #endif
    }
}
