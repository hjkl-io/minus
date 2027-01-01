import MinusEmailDesign
import MinusEmailIOS
import SwiftUI

/// The app's entry point on the iPhone, the iPad and the Mac. It is a plain
/// SwiftUI `App` so the package (not an Xcode project) stays the source of
/// truth.
public struct MinusEmailIOSApp: App {
    @StateObject private var accounts = MobileAccountsModel.shared
    @StateObject private var world = MobileWorld.shared

    #if canImport(UIKit)
    @UIApplicationDelegateAdaptor(RemoteNotificationDelegate.self) private var remoteNotifications
    #elseif os(macOS)
    @NSApplicationDelegateAdaptor(RemoteNotificationDelegate.self) private var remoteNotifications
    #endif

    public init() {}

    public var body: some Scene {
        WindowGroup(id: "main") {
            // The accounts signed in, or the sample's in their place.
            AccountsWindow(accounts: world.accounts)
                .id(world.sample == nil ? "accounts" : "sample")
                #if os(macOS)
                // A link opens in the window there is, not in a second one.
                .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
                #endif
        }
        #if os(macOS)
        // The Mac's window has no bar of its own: each screen draws one.
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 380, height: 760)
        #endif
        // For a keyboard: the Mac's menu bar, and an iPad with one attached.
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Message") {
                    let model = world.accounts.current
                    if model.phase == .ready {
                        model.beginCompose()
                    }
                }
                .keyboardShortcut("n")
            }
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") {
                    let model = world.accounts.current
                    if model.phase == .ready {
                        model.showSettings()
                    }
                }
                .keyboardShortcut(",", modifiers: .command)
            }
            CommandMenu("Mailbox") {
                Button("Get New Mail") {
                    let model = world.accounts.current
                    if model.phase == .ready {
                        Task { await model.refresh() }
                    }
                }
                .keyboardShortcut("r")
                if accounts.accounts.count > 1 {
                    Divider()
                    Button("All Inboxes") {
                        accounts.showAllInboxes()
                    }
                    .keyboardShortcut("0", modifiers: .command)
                    // Command and a number, in the order the accounts were
                    // added.
                    ForEach(Array(accounts.accounts.prefix(9).enumerated()), id: \.element.id) { index, account in
                        Button(account.label) {
                            accounts.show(account.id)
                        }
                        .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
                    }
                }
            }
        }
    }
}

/// The window for one set of accounts. One account is on screen at a
/// time, and its screens are built afresh when another takes its place.
private struct AccountsWindow: View {
    @ObservedObject var accounts: MobileAccountsModel

    var body: some View {
        MinusEmailRootView()
            .environmentObject(accounts.current)
            .environmentObject(accounts)
            .id(accounts.screenID)
    }
}
