import AuthenticationServices
import MinusEmailCore
import MinusEmailDesign
import MinusEmailIOS
import SwiftUI

/// Signing in, for the first account and for each one added. There are
/// three places an account's mail can be kept, and the choice between them
/// is the whole screen: a card each, none chosen until the person picks
/// one, and under them the mail service to sign in with.
struct SignInScreen: View {
    @EnvironmentObject private var model: MobileAppModel
    @EnvironmentObject private var accounts: MobileAccountsModel
    @Environment(\.minusEmailPalette) private var palette
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession

    /// Where the account's mail will be kept.
    private enum Home: String, CaseIterable, Identifiable {
        case device
        case ownServer
        case minusSync

        var id: String { rawValue }
    }

    /// Nil until a card is tapped: a place chosen for someone is a place
    /// they do not know they chose.
    @State private var home: Home?
    @State private var endpoint: String = ""
    @State private var isSigningIn = false
    @State private var showsComparison = false

    private var isAdding: Bool {
        accounts.canCancelAdding
    }

    /// The places this build can offer: without a Google client of its own
    /// it cannot sign in from the device.
    private var homes: [Home] {
        model.canSignInOnPhone && model.googleCallbackScheme != nil
            ? Home.allCases
            : [.ownServer, .minusSync]
    }

    /// Whether there is enough to sign in with: a place, and for a
    /// person's own server its address.
    private var isReady: Bool {
        switch home {
        case .none: return false
        case .ownServer: return !endpoint.trimmingCharacters(in: .whitespaces).isEmpty
        case .device, .minusSync: return true
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: MinusEmailSpacing.xl) {
                heading

                cards

                VStack(alignment: .leading, spacing: MinusEmailSpacing.md) {
                    GoogleButton(
                        place: home.map(place(of:)),
                        isReady: isReady,
                        isBusy: isSigningIn,
                        action: start
                    )
                    if home == nil {
                        Text("Choose a place above to continue")
                            .minusEmailType(MinusEmailTypography.footnote)
                            .foregroundColor(palette.textTertiary.color)
                            .frame(maxWidth: .infinity)
                    }
                    HStack(spacing: MinusEmailSpacing.sm) {
                        SoonMark(name: "Yahoo", image: "YahooLogo", spoken: "Yahoo Mail, coming soon")
                        SoonMark(name: "Outlook", image: "OutlookLogo", spoken: "Outlook and Hotmail, coming soon")
                    }
                    UnverifiedNotice()
                }

                if !isAdding {
                    sample
                }
            }
            .padding(.horizontal, MinusEmailSpacing.xl)
            .padding(.bottom, MinusEmailSpacing.xxl)
            .frame(maxWidth: MinusEmailLayout.readingMaxWidth)
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if isAdding {
                // Another account is being added to the ones here. Its
                // cross is where a sheet's is: the top corner.
                HStack {
                    SheetCloseButton {
                        accounts.cancelAdding()
                    }
                    .buttonStyle(.plain)
                    .disabled(isSigningIn)
                    .keyboardShortcut(.cancelAction)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, MinusEmailSpacing.lg)
                .padding(.vertical, MinusEmailSpacing.md)
                .background(palette.background.color)
            }
        }
        .minusEmailScreenBackground(palette)
        .onAppear(perform: begin)
        .sheet(isPresented: $showsComparison) {
            HomeComparison(device: title(of: .device), showsDevice: homes.contains(.device))
                .macSheetSize(width: MinusEmailSheetWidth.regular, height: MinusEmailSheetHeight.regular)
                .environment(\.minusEmailPalette, palette)
        }
    }

    /// The places, one card each. The chosen one opens to say what it
    /// means, and a person's own server asks for its address there.
    private var cards: some View {
        VStack(spacing: MinusEmailSpacing.sm) {
            ForEach(homes) { place in
                HomeCard(
                    title: title(of: place),
                    points: points(of: place),
                    isChosen: place == home,
                    choose: { home = place }
                ) {
                    if place == .ownServer {
                        TextField("mail.example.com", text: $endpoint)
                            .textFieldStyle(.roundedBorder)
                            .autocorrectionDisabled()
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            .keyboardType(.URL)
                            #endif
                            .accessibilityLabel("Server address")
                    }
                }
            }
        }
        .disabled(isSigningIn)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Where your mail lives")
    }

    // MARK: - The parts

    private var heading: some View {
        VStack(alignment: .leading, spacing: MinusEmailSpacing.sm) {
            Text(isAdding ? "Add an account" : "Minus")
                .minusEmailType(MinusEmailTypography.display)
                .foregroundColor(palette.textPrimary.color)
            Text(
                isAdding
                    ? "First, choose where this account's mail lives."
                    : "Fast, calm mail. First, choose where yours lives."
            )
            .minusEmailType(MinusEmailTypography.body)
            .foregroundColor(palette.textSecondary.color)
            // Before the cards, so it is plainly about them and not about
            // the mail service under them.
            Button {
                showsComparison = true
            } label: {
                Text("Not sure which to pick? Compare all three")
                    .minusEmailType(MinusEmailTypography.body)
                    .foregroundColor(palette.accent.color)
                    .frame(minHeight: MinusEmailControlSize.medium, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.top, isAdding ? MinusEmailSpacing.lg : MinusEmailSpacing.colossal)
    }

    private var sample: some View {
        VStack(alignment: .leading, spacing: MinusEmailSpacing.sm) {
            Divider()
                .padding(.bottom, MinusEmailSpacing.sm)
            Button("Explore the sample inbox") {
                MobileWorld.shared.enterSample()
            }
            .buttonStyle(.bordered)
            .tint(palette.accent.color)
            .disabled(isSigningIn)
            Text("Look around first. The mail is invented and nothing leaves the app.")
                .minusEmailType(MinusEmailTypography.footnote)
                .foregroundColor(palette.textTertiary.color)
        }
    }

    // MARK: - What each place says

    private func title(of home: Home) -> String {
        switch home {
        case .device: return "This \(Platform.deviceName)"
        case .minusSync: return "Minus Sync"
        case .ownServer: return "Your server"
        }
    }

    /// Where the mail will go, as the button to sign in says it.
    private func place(of home: Home) -> String {
        switch home {
        case .device: return "Mail stays on this \(Platform.deviceName)"
        case .ownServer: return "Through your server"
        case .minusSync: return "Through Minus Sync"
        }
    }

    private func points(of home: Home) -> [HomePoint] {
        switch home {
        case .device:
            return [
                HomePoint("lock", "Minus talks straight to Gmail. No server sits in between."),
                HomePoint("bell", "The system decides when to wake the app, so alerts can run late."),
                HomePoint("clock", "Scheduled messages send the next time you open Minus."),
            ]
        case .ownServer:
            return [
                HomePoint("bolt", "Alerts arrive the moment mail does, on every device."),
                HomePoint("clock", "Scheduled messages and snoozes fire on time, even with your devices off."),
                HomePoint("lock", "It encrypts the mail it stores, with a key only you hold."),
                HomePoint("server.rack", "You host it and keep it running. The code is open source."),
            ]
        case .minusSync:
            return [
                HomePoint("bolt", "Everything your own server would do: instant alerts, on-time sends and snoozes."),
                HomePoint("wrench.and.screwdriver", "Nothing to host or update. You sign in."),
                HomePoint("lock", "We encrypt the mail we store and seal each alert so only your device can read it."),
            ]
        }
    }

    // MARK: - Signing in

    private func begin() {
        // The server the account before this one used is filled in, for
        // whoever then chooses their own server.
        if let server = accounts.suggestedServer,
           MobileMailHome.of(setup: .server, endpoint: server) != .minusSync {
            endpoint = server
        }
    }

    private func start() {
        guard let chosen = home, isReady else { return }
        Task {
            isSigningIn = true
            defer { isSigningIn = false }
            switch chosen {
            case .device:
                guard let scheme = model.googleCallbackScheme else { return }
                await model.signInOnPhone { url in
                    try await webAuthenticationSession.authenticate(
                        using: url,
                        callbackURLScheme: scheme
                    )
                }
            case .minusSync:
                await signIn(through: MobileMailHome.minusSyncAddress)
            case .ownServer:
                await signIn(through: endpoint)
            }
        }
    }

    private func signIn(through server: String) async {
        await model.signIn(endpoint: server) { url in
            try await webAuthenticationSession.authenticate(
                using: url,
                callbackURLScheme: SignInHandshake.callbackScheme
            )
        }
    }
}
